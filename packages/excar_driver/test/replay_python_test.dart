// Golden tests: the real 2026-10-17 captures replayed into the Dart driver
// must decode to exactly what the Python workbench client decoded from them
// (test/fixtures/python-expected.json, made by tool/make_python_expected.py,
// and the Python full dump).
import 'package:excar_driver/excar_driver.dart';
import 'package:excar_protocol/excar_protocol.dart';
import 'package:test/test.dart';

import 'helpers.dart';

void main() {
  late Map<String, dynamic> py;
  setUpAll(() => py = pythonExpected());

  test('identity, board, scales and pointers equal the Python client',
      () async {
    final link = ReplayLink([capture('readmem'), capture('live')]);
    final c = ExcarController(link, await tableStore(), config: fastConfig);
    final info = await c.connect();

    final board = py['board'] as Map<String, dynamic>;
    expect(info.board.toJson(), board);
    expect(info.board.description, 'CM7 FreeMASTER');
    expect(info.board.cmdBuffSize, 43);

    expect(info.identity.toJson(), py['identity']);
    expect(info.identity.fwId, 3);
    expect(info.identity.fwVer, 1);
    expect(info.table, 'TFW-P0301');

    expect(info.scales, py['scales']);
    expect(info.scales['VoltageScale'], 100);
    expect(info.scales['CurrentScale'], 10);
    expect(info.scales['RpmScale'], 1);
    expect(info.scales['TorqueScale'], 10);

    final ptr = {
      for (final e in (py['pointers'] as Map<String, dynamic>).entries)
        e.key: int.parse((e.value as String).substring(2), radix: 16)
    };
    expect(info.pointers, ptr);
    expect(info.readMode, ReadMode.readMemEx);
    expect(link.unanswered, isEmpty);
    // GETINFO is answered from readmem.hex's clean reply first.
    expect(c.stats.checksumErrors, 0);
  });

  test(
      'live values: six snapshots equal the Python client (incl. retried flips)',
      () async {
    final link = ReplayLink([capture('readmem'), capture('live')]);
    final c = ExcarController(link, await tableStore(), config: fastConfig);
    await c.connect();
    final snaps = (py['live_snapshots'] as List).cast<Map<String, dynamic>>();
    expect(snaps, hasLength(6));
    for (var i = 0; i < snaps.length; i++) {
      final raw = await c.readRaw(kPythonTelemetryVars);
      final values = {
        for (final n in kPythonTelemetryVars)
          n: c.table![n].scaled(raw[n]!, c.scales)
      };
      for (final e in snaps[i].entries) {
        final want = e.value as Map<String, dynamic>;
        expect(raw[e.key], want['raw'], reason: 'snapshot $i ${e.key} raw');
        expect(values[e.key], want['value'], reason: 'snapshot $i ${e.key}');
        expect(c.table![e.key].unit, want['unit'], reason: e.key);
      }
    }
    // Spot values from the owner's notes: parked, DC 50.5 V, KSI 50.2 V, 0 A.
    expect((snaps[2]['DCVoltage'] as Map)['value'], 50.5);
    expect((snaps[0]['KSIVoltage'] as Map)['value'], 50.2);
    // The capture's corrupted replies (F1 bit flip, VehSpeedKmh 00->02) were
    // rejected and resent, not decoded.
    expect(c.stats.checksumErrors, 3);
    expect(link.unanswered, isEmpty);
  });

  test('faults and alarms equal the Python client (faults.hex)', () async {
    final link = ReplayLink([capture('readmem'), capture('faults')]);
    final c = ExcarController(link, await tableStore(), config: fastConfig);
    await c.connect();
    final f = await c.readFaults();
    final pyf = py['faults'] as Map<String, dynamic>;
    for (final (set, key) in [(f.faults, 'faults'), (f.alarms, 'alarms')]) {
      final want = pyf[key] as Map<String, dynamic>;
      expect(set.active, isEmpty);
      expect(want['active'], isEmpty);
      expect(set.history.lastIndex, want['history_last_index'], reason: key);
      expect(set.history.crc16, want['history_crc16'], reason: key);
      expect(set.counters.total, want['counters_total'], reason: key);
      expect(set.counters.crc16, want['counters_crc16'], reason: key);
      expect(set.nonZeroCounters.length, (want['counters'] as List).length,
          reason: key);
      final hist = set.history.chronological;
      final wantHist = (want['history'] as List).cast<Map<String, dynamic>>();
      expect(hist.length, wantHist.length, reason: key);
      for (var i = 0; i < hist.length; i++) {
        final r = hist[i], w = wantHist[i];
        expect(r.slot, w['slot']);
        expect(r.rawCode, w['raw_code']);
        expect(r.subcode, w['subcode']);
        expect(r.timeS, w['time_s']);
        expect(r.timeHms, w['time_hms']);
        expect(r.mcState, w['mc_state']);
        expect(set.defFor(r)!.name, w['name']);
        expect(set.defFor(r)!.code, w['code']);
        final a = r.analog.toJson();
        for (final k in [
          'motor_rpm',
          'motor_current_a',
          'motor_u_current_a',
          'motor_w_current_a',
          'dc_current_a',
          'motor_temp_c',
          'dc_voltage_v',
          'igbt_temp_c'
        ]) {
          expect(a[k], w[k], reason: '$key slot ${r.slot} $k');
        }
        expect(a['confidence'], 'unverified');
        expect(r.raw, hasLength(28));
      }
    }
    // The owner's notes: 2x UnderVoltage at 74:52:39 / :42 with the
    // impossible 0.87 V @ 157.5 A (why analog history fields are unverified).
    final uv = f.faults.history.chronological;
    expect(uv.map((r) => f.faults.defFor(r)!.name),
        ['UnderVoltage', 'UnderVoltage']);
    expect(uv.first.analog.dcVoltageV, 0.87);
    expect(uv.first.analog.dcCurrentA, 157.5);
    expect(UnverifiedAnalog.confidence, FieldConfidence.unverified);
    expect(f.alarms.history.chronological.map((r) => f.alarms.defFor(r)!.name),
        contains('GearFault'));
    // faults.hex has 5 bit-flipped replies; every one was rejected.
    expect(c.stats.checksumErrors, 5);
    expect(link.unanswered, isEmpty);
  });

  test(
      'full dump replay (dump.hex) equals the Python full dump for all 1651 variables',
      () async {
    final link = ReplayLink([capture('readmem'), capture('dump')]);
    final c = ExcarController(link, await tableStore(), config: fastConfig);
    await c.connect();
    final raw = await c.readMany(c.table!.vars.values);
    final dump = pythonFullDump();
    final rows = (dump['rows'] as List).cast<List>();
    var n = 0;
    for (final r in rows) {
      final name = r[0] as String;
      expect(raw[name], r[1], reason: name);
      expect(c.table![name].scaled(raw[name]!, c.scales), r[2], reason: name);
      n++;
    }
    expect(n, 1651);
    // Power-up marker.
    expect(raw['DirtyFlag0']! & 0xFFFF, 0xA5A5);
    expect(link.unanswered, isEmpty);
    expect(c.stats.checksumErrors, 2);
  });

  test('the wire sequence never contains a non-whitelisted opcode', () async {
    final link =
        ReplayLink([capture('readmem'), capture('live'), capture('faults')]);
    final c = ExcarController(link, await tableStore(), config: fastConfig);
    await c.connect();
    await c.readRaw(kPythonTelemetryVars);
    await c.readFaults();
    for (final f in link.written) {
      final h = parseHostBody(iterFrames(f).single)!;
      expect(isReadOnlyOpcode(h.cmd), isTrue);
      // Known CM7 firmware: straight to READMEM_EX (spec 4.2), never 01/D*/E*.
      expect(h.cmd, anyOf(cmdGetInfo, cmdReadMemEx));
    }
  });
}
