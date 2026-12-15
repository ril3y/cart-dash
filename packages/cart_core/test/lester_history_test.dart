import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cart_core/src/lester_history.dart';
import 'package:charger_health/charger_health.dart';
import 'package:lester_protocol/lester_protocol.dart';
import 'package:test/test.dart';
import 'package:vehicle_bus/vehicle_bus.dart';

/// The owner's real charger history (195 records), as charger-kit exports
/// it.
const fixture = '../../../charger-kit/packages/charger_health/test/fixtures/'
    'owner_history_22201_22202.csv';

final now = DateTime(2026, 12, 14, 21);

HistoryRecord rec(
  int id, {
  int minutes = 120,
  double ah = 40,
  double begin = 50,
  double end = 59,
  int term = 8, // Progressive dV/dt
  int error = 0,
  int fault1 = 0,
  DateTime? at,
}) =>
    HistoryRecord(
      index: 0,
      phase0: 0,
      phase1: 0,
      phase2: 0,
      chargeId: id & 0xFFFF,
      chargeTimeMinutes: minutes,
      ampHours: ah,
      beginVolts: begin,
      endVolts: end,
      powerCutback: 0,
      error: error,
      warning: 0,
      fault1: fault1,
      fault2: 0,
      termination: term,
      flags: 0,
      temperature: 20,
      profileNumber: 22202,
      timestampRaw: at == null
          ? 0
          : (at.year << 20) |
              (at.month << 16) |
              (at.day << 11) |
              (at.hour << 6) |
              at.minute,
      raw: Uint8List(0),
    );

/// A charger whose history is [log] (oldest first, the last is cycle
/// [total]).
class FakeLink implements LesterHistoryLink {
  FakeLink(this.log, {int? total}) : total = total ?? log.length;

  List<HistoryRecord> log;
  int total;
  @override
  bool ready = true;
  @override
  int connectionGeneration = 0;
  @override
  String? serial = 'SN1';
  @override
  bool? charging = false;
  @override
  int chargesEnded = 0;

  /// Runs once, after the first cycle-count read (a charge ending mid-read).
  void Function()? afterTotal;
  @override
  double? maxChargeAmps = 25;
  Exception? failWith;
  int reads = 0;

  /// Adds charges at the newest end.
  void add(List<HistoryRecord> more) {
    log = [...log, ...more];
    total += more.length;
  }

  @override
  Future<int> totalCycles() async {
    if (failWith != null) throw failWith!;
    final t = total;
    final hook = afterTotal;
    afterTotal = null;
    hook?.call();
    return t;
  }

  @override
  Future<HistoryRecord> record(int index) async {
    if (failWith != null) throw failWith!;
    reads++;
    final hook = afterRecord;
    if (hook != null) {
      afterRecord = null;
      final r = _at(index);
      hook();
      return r;
    }
    return _at(index);
  }

  /// Runs once, after the first record read (the charger changing state
  /// while a page is being read).
  void Function()? afterRecord;

  /// Status 16 (null: firmware without it).
  int? minutesSince;

  /// Runs once, after the minutes read.
  void Function()? afterMinutes;
  Exception? minutesFail;

  @override
  Future<int?> minutesSinceLastCharge() async {
    if (minutesFail != null) throw minutesFail!;
    final m = minutesSince;
    final hook = afterMinutes;
    afterMinutes = null;
    hook?.call();
    return m;
  }

  HistoryRecord _at(int index) {
    final kept = total < 220 ? total : 220;
    if (index >= kept || index >= log.length) {
      throw RangeError.index(index, log, 'history');
    }
    return log[log.length - 1 - index];
  }
}

List<HistoryRecord> loadOwnerHistory() {
  final lines = File(fixture).readAsLinesSync().where((l) => l.isNotEmpty);
  final header = lines.first.split(',');
  final byLabel = {
    for (final t in TerminationReason.values) t.label.toLowerCase(): t.bit
  };
  List<String> split(String line) {
    final out = <String>[];
    final b = StringBuffer();
    var q = false;
    for (final ch in line.split('')) {
      if (ch == '"') {
        q = !q;
      } else if (ch == ',' && !q) {
        out.add('$b');
        b.clear();
      } else {
        b.write(ch);
      }
    }
    return out..add('$b');
  }

  final out = [
    for (final line in lines.skip(1))
      () {
        final f = split(line);
        String v(String n) => f[header.indexOf(n)];
        var term = 0;
        for (final l in v('termination').split(',')) {
          final k = l.trim().toLowerCase();
          if (k.isNotEmpty) term |= byLabel[k]!;
        }
        return rec(int.parse(v('charge_id')),
            minutes: int.parse(v('minutes')),
            ah: double.parse(v('amp_hours')),
            begin: double.parse(v('begin_volts')),
            end: double.parse(v('end_volts')),
            term: term,
            error: int.parse(v('error')),
            fault1: int.parse(v('fault1')),
            at: v('ended_at').isEmpty ? null : DateTime.parse(v('ended_at')));
      }(),
  ]..sort((a, b) => a.chargeId.compareTo(b.chargeId));
  return out;
}

Map<String, Object?> cursorOf(String c) =>
    jsonDecode(c) as Map<String, Object?>;

void main() {
  late FakeLink link;
  late LesterChargeHistory h;
  void use(List<HistoryRecord> log, {int? total}) {
    link = FakeLink(log, total: total);
    h = LesterChargeHistory(link);
  }

  /// Reads until no more, returning every record.
  Future<(List<PastCharge>, String, List<HistoryBatch>)> drain(String? from,
      {int max = 50}) async {
    var c = from;
    final all = <PastCharge>[];
    final batches = <HistoryBatch>[];
    while (true) {
      final b = await h.read(c, max: max);
      batches.add(b);
      all.addAll(b.records);
      c = b.nextCursor;
      if (!b.more) return (all, c, batches);
    }
  }

  group('identity and readiness', () {
    test('device is lester:<serial>; unknown until identified', () async {
      use([rec(1)]);
      expect(h.device, 'lester:SN1');
      expect(h.pack, mainPack);
      expect(h.simulated, isFalse);
      link.serial = null;
      expect(h.device, isNull);
      expect(h.ready, isFalse);
      await expectLater(h.read(null), throwsStateError);
    });

    test('not ready until the first status says whether it is charging',
        () async {
      use([rec(1)]);
      link.charging = null;
      expect(h.ready, isFalse);
      await expectLater(h.read(null), throwsStateError);
      link.charging = true;
      expect(h.ready, isTrue);
    });

    test('a failed read throws (never an empty batch)', () async {
      use([rec(1), rec(2)]);
      final base = await h.read(null);
      link.failWith = TimeoutException('history');
      await expectLater(
          h.read(base.nextCursor), throwsA(isA<TimeoutException>()));
    });
  });

  group('new pack or charger binding', () {
    test(
        'exclude the entire idle head, including the charge in progress '
        'at first connection', () async {
      use([rec(1), rec(2)]);
      link.charging = true;
      await expectLater(h.baselineAfterCutover(), throwsStateError);
      link
        ..charging = false
        ..chargesEnded += 1;
      final base = await h.baselineAfterCutover();
      expect(base.batch.coverage, HistoryCoverage.baseline);
      expect(base.batch.records, isEmpty);
      expect(base.batch.more, isFalse);
      expect(base.stillCurrent(), isTrue);
      link.add([rec(3)]);
      final page = await h.read(base.batch.nextCursor);
      expect(page.records.map((r) => r.recordId), ['e0-3']);
    });

    test('empty ring moving during its baseline retries at the raw total',
        () async {
      use([]);
      link.afterTotal = () => link.add([rec(1)]);
      await expectLater(h.baselineAfterCutover(), throwsStateError);
      final base = await h.baselineAfterCutover();
      expect(cursorOf(base.batch.nextCursor)['n'], 1);
    });

    for (final change in <String, void Function(FakeLink)>{
      'charge starts': (l) => l.charging = true,
      'charge starts and ends': (l) => l.chargesEnded++,
      'device changes': (l) => l.serial = 'SN2',
      'same serial reconnects': (l) => l.connectionGeneration++,
      'device disconnects': (l) => l.ready = false,
    }.entries) {
      test('${change.key} during the baseline or before commit', () async {
        use([rec(1), rec(2)]);
        final earlier = await h.baselineAfterCutover();
        link.afterRecord = () => change.value(link);
        await expectLater(h.baselineAfterCutover(), throwsStateError);
        expect(earlier.stillCurrent(), isFalse);
        link
          ..charging = false
          ..ready = true;
        expect((await h.baselineAfterCutover()).stillCurrent(), isTrue);
      });
    }
  });

  group('baseline then new charges', () {
    test('first read imports nothing; the next reads only new charges',
        () async {
      use([rec(1), rec(2), rec(3)]);
      final base = await h.read(null);
      expect(base.coverage, HistoryCoverage.baseline);
      expect(base.records, isEmpty);
      expect(cursorOf(base.nextCursor), {'v': 1, 'e': 0, 'n': 3, 'id': 3});

      final nothing = await h.read(base.nextCursor);
      expect(nothing.records, isEmpty);
      expect(nothing.coverage, HistoryCoverage.contiguous);
      expect(nothing.nextCursor, base.nextCursor);

      link.add([
        rec(4, at: DateTime(2026, 12, 13, 22)),
        rec(5, term: 16384, minutes: 40, at: DateTime(2026, 12, 14, 7)),
      ]);
      final b = await h.read(base.nextCursor);
      expect(b.coverage, HistoryCoverage.contiguous);
      expect([for (final r in b.records) r.recordId], ['e0-4', 'e0-5']);
      expect(
          [for (final r in b.records) r.outcome], ['complete', 'interrupted']);
      expect(b.records.first.device, 'lester:SN1');
      expect(b.records.first.order, 4);
      expect(b.records.first.endedAt, DateTime(2026, 12, 13, 22));
      expect(b.records.first.time, HistoryTime.device);
      expect(b.records.first.duration, const Duration(minutes: 120));
      expect(b.records.last.reason, 'Unplugged');
      expect(cursorOf(b.nextCursor)['n'], 5);

      // A replay of the same cursor gives the same records (same ids).
      final again = await h.read(base.nextCursor);
      expect([for (final r in again.records) r.recordId], ['e0-4', 'e0-5']);
    });

    test('a fresh empty ring, then its first charge', () async {
      use([]);
      final base = await h.read(null);
      expect(base.coverage, HistoryCoverage.baseline);
      expect(cursorOf(base.nextCursor), {'v': 1, 'e': 0, 'n': 0, 'id': null});
      link.add([rec(1)]);
      final b = await h.read(base.nextCursor);
      expect([for (final r in b.records) r.recordId], ['e0-1']);
      expect(b.coverage, HistoryCoverage.contiguous);
    });

    test('blips and empty records advance the cursor but are not charges',
        () async {
      use([rec(1)]);
      final base = await h.read(null);
      link.add([
        rec(2, minutes: 1, ah: 0.1, term: 16384), // plug-in blip
        rec(3, minutes: 0, ah: 40, term: 32), // nothing charged
      ]);
      final b = await h.read(base.nextCursor);
      expect(b.records, isEmpty);
      expect(b.ignored, 2);
      expect(cursorOf(b.nextCursor)['n'], 3);
    });

    test('a blip that carries a fault is kept, as a fault', () async {
      use([rec(1)]);
      final base = await h.read(null);
      link.add([rec(2, minutes: 1, ah: 0.1, term: 16384, fault1: 4)]);
      final b = await h.read(base.nextCursor);
      expect([for (final r in b.records) r.outcome], ['fault']);
    });

    test('while charging the newest record waits (it may be running)',
        () async {
      use([rec(1)]);
      final base = await h.read(null);
      link.add([rec(2), rec(3)]);
      link.charging = true;
      final b = await h.read(base.nextCursor);
      expect([for (final r in b.records) r.recordId], ['e0-2']);
      link.charging = false;
      final c = await h.read(b.nextCursor);
      expect([for (final r in c.records) r.recordId], ['e0-3']);
    });

    test('batches: bounded, oldest first, no repeats, more until done',
        () async {
      use([rec(1)]);
      final base = await h.read(null);
      link.add([for (var i = 2; i <= 13; i++) rec(i)]);
      final (all, _, batches) = await drain(base.nextCursor, max: 5);
      expect(batches.map((b) => b.records.length), [5, 5, 2]);
      expect(batches.map((b) => b.more), [true, true, false]);
      expect([for (final r in all) r.order], [for (var i = 2; i <= 13; i++) i]);
    });
  });

  group('review 2026-12-14 (Codex probes)', () {
    test('the ring moving during a read: nothing kept, the retry is right',
        () async {
      use([rec(1)]);
      final base = await h.read(null);
      link.add([rec(2), rec(3)]);
      link.afterTotal = () => link.add([rec(4)]); // a charge ends mid-read
      await expectLater(h.read(base.nextCursor), throwsStateError);
      final b = await h.read(base.nextCursor); // retried from the same cursor
      expect([for (final r in b.records) r.recordId], ['e0-2', 'e0-3', 'e0-4']);
      expect([for (final r in b.records) r.raw['chargeId']], [2, 3, 4]);
      expect(b.coverage, HistoryCoverage.contiguous);
    });

    test('...and during the baseline', () async {
      use([rec(1), rec(2)]);
      link.afterTotal = () => link.add([rec(3)]);
      await expectLater(h.read(null), throwsStateError);
      final base = await h.read(null);
      expect(cursorOf(base.nextCursor)['n'], 3);
    });

    test(
        'round 2: a charge starting during the read (idle -> charging): '
        'nothing kept; the running record is not consumed', () async {
      use([rec(1)]);
      final base = await h.read(null);
      link.add([rec(2, minutes: 0, ah: 0)]); // just started, 0 minutes
      link.afterTotal = () => link.charging = true;
      await expectLater(h.read(base.nextCursor), throwsStateError);
      // Retried while charging: the running record waits.
      final b = await h.read(base.nextCursor);
      expect(b.records, isEmpty);
      expect(b.ignored, 0);
      // It ends with its final contents: imported once.
      link
        ..log = [rec(1), rec(2)]
        ..charging = false
        ..chargesEnded += 1;
      final c = await h.read(b.nextCursor);
      expect([for (final r in c.records) r.recordId], ['e0-2']);
    });

    test(
        'round 2: the head held back while charging (count unchanged) is not '
        'a reset; no duplicate when idle returns', () async {
      use([rec(1)]);
      final base = await h.read(null);
      link.add([rec(2)]);
      final a = await h.read(base.nextCursor);
      expect([for (final r in a.records) r.recordId], ['e0-2']);
      // Charging again, but the count is still 2 (polled apart).
      link.charging = true;
      final b = await h.read(a.nextCursor);
      expect(b.records, isEmpty);
      expect(b.coverage, HistoryCoverage.contiguous);
      expect(cursorOf(b.nextCursor)['n'], 2, reason: 'the cursor is kept');
      link.charging = false;
      final c = await h.read(b.nextCursor);
      expect(c.records, isEmpty, reason: 'e0-2 is not imported again');
      link.add([rec(3)]);
      final d = await h.read(c.nextCursor);
      expect([for (final r in d.records) r.recordId], ['e0-3']);
    });

    test(
        'round 3: idle, charging, idle within one read: retried from the '
        'old cursor; the finished charge imported once', () async {
      use([rec(1)]);
      final base = await h.read(null);
      link.add([rec(2, minutes: 0, ah: 0)]);
      // After the zero-minute row is read, the charge runs and finishes.
      link.afterRecord = () {
        link
          ..log = [rec(1), rec(2)]
          ..chargesEnded += 1;
      };
      await expectLater(h.read(base.nextCursor), throwsStateError);
      final b = await h.read(base.nextCursor);
      expect([for (final r in b.records) r.recordId], ['e0-2']);
      expect(b.ignored, 0);
      final c = await h.read(b.nextCursor);
      expect(c.records, isEmpty);
    });

    test('a charge ending on the link bumps the revision', () {
      use([rec(1)]);
      final r0 = h.revision;
      link.chargesEnded++;
      expect(h.revision, isNot(r0));
    });

    test('an impossible packed date (31 February) is unknown, not March',
        () async {
      use([rec(1, at: DateTime(2026, 1, 20))]);
      final base = await h.read(null);
      // DateTime(2026, 2, 31) would be 3 March: pack the fields by hand.
      final bad = rec(2);
      link.add([
        HistoryRecord(
            index: 0,
            phase0: 0,
            phase1: 0,
            phase2: 0,
            chargeId: 2,
            chargeTimeMinutes: bad.chargeTimeMinutes,
            ampHours: bad.ampHours,
            beginVolts: bad.beginVolts,
            endVolts: bad.endVolts,
            powerCutback: 0,
            error: 0,
            warning: 0,
            fault1: 0,
            fault2: 0,
            termination: bad.termination,
            flags: 0,
            temperature: 20,
            profileNumber: 22202,
            timestampRaw: (2026 << 20) | (2 << 16) | (31 << 11) | (10 << 6),
            raw: Uint8List(0)),
      ]);
      final b = await h.read(base.nextCursor);
      expect(b.records.single.time, HistoryTime.unknown);
      expect(b.records.single.endedAt, isNull);
      expect(b.records.single.raw['timestampRaw'], isNonZero);
    });

    test('a running-total Ah across the 16-bit id wrap is derived', () async {
      use([rec(65535, ah: 600, minutes: 60)], total: 65535);
      final base = await h.read(null);
      link.add([rec(65536, ah: 610, minutes: 60)]); // id 0
      final b = await h.read(base.nextCursor);
      final r = b.records.single;
      expect(r.ah, HistoryAh.derived);
      expect(r.ampHours, closeTo(10, 1e-9));
    });
  });

  group('gaps', () {
    test('a reset (the count goes back): gap, new epoch, new ids', () async {
      use([rec(1), rec(2), rec(3)]);
      final base = await h.read(null);
      use([rec(1, ah: 30), rec(2, ah: 31)]); // a reset charger, 2 charges
      final b = await h.read(base.nextCursor);
      expect(b.coverage, HistoryCoverage.gap);
      expect([for (final r in b.records) r.recordId], ['e1-1', 'e1-2']);
    });

    test('more new charges than the ring keeps: gap, the kept ones read',
        () async {
      use([for (var i = 1; i <= 10; i++) rec(i)]);
      final base = await h.read(null);
      link.add([for (var i = 11; i <= 240; i++) rec(i)]);
      final (all, _, batches) = await drain(base.nextCursor);
      expect(batches.first.coverage, HistoryCoverage.gap);
      expect(all.first.order, 21, reason: 'the oldest of the 220 kept');
      expect(all.last.order, 240);
      expect(all, hasLength(220));
    });

    test('the record at the cursor replaced: gap', () async {
      use([rec(1), rec(2), rec(3)]);
      final base = await h.read(null);
      // Same count, but the log was rewritten under us.
      link.log = [rec(1), rec(2), rec(9), rec(4)];
      link.total = 4;
      final b = await h.read(base.nextCursor);
      expect(b.coverage, HistoryCoverage.gap);
    });

    test('16-bit charge ids wrap without a gap', () async {
      const first = 65534;
      use([for (var i = first; i <= 65535; i++) rec(i)], total: 65535);
      final base = await h.read(null);
      link.add([rec(65536), rec(65537)]); // ids 0 and 1
      final b = await h.read(base.nextCursor);
      expect(b.coverage, HistoryCoverage.contiguous);
      expect([for (final r in b.records) r.recordId], ['e0-65536', 'e0-65537']);
    });
  });

  group('outcome (review 2026-12-14 item 4)', () {
    String of(int term, {int error = 0, int fault1 = 0}) =>
        LesterChargeHistory.outcomeOf(
            rec(1, term: term, error: error, fault1: fault1));
    int b(TerminationReason t) => t.bit;

    test('Progressive dV/dt alone is complete', () {
      expect(of(b(TerminationReason.progressiveDvDt)), 'complete');
    });
    test('mixed with a limit, or another ending, is unknown', () {
      expect(
          of(b(TerminationReason.progressiveDvDt) |
              b(TerminationReason.maxTime)),
          'unknown');
      expect(of(b(TerminationReason.dvDt)), 'unknown');
      expect(of(b(TerminationReason.diDt)), 'unknown');
      expect(of(b(TerminationReason.maxTime)), 'unknown');
      expect(of(b(TerminationReason.commsFailure)), 'unknown');
      expect(of(0), 'unknown');
    });
    test('unplugged or a manual stop is interrupted', () {
      expect(of(b(TerminationReason.unplug)), 'interrupted');
      expect(of(b(TerminationReason.manualStop)), 'interrupted');
      expect(
          of(b(TerminationReason.unplug) |
              b(TerminationReason.progressiveDvDt)),
          'interrupted');
    });
    test('a recorded fault or a thermal ending is a fault, first', () {
      expect(of(b(TerminationReason.progressiveDvDt), error: 3), 'fault');
      expect(of(b(TerminationReason.unplug), fault1: 1), 'fault');
      expect(of(b(TerminationReason.batteryOverTemp)), 'fault');
      expect(of(b(TerminationReason.thermalRunaway)), 'fault');
    });
  });

  group('time confidence', () {
    test('undated, ahead of the dash, before the previous one, or fine',
        () async {
      use([rec(1, at: DateTime(2026, 12, 13, 12))]);
      final base = await h.read(null);
      link.add([
        rec(2), // undated
        // After the dash's now: a fast clock, which a clock check explains
        // (review 2026-12-14), so not a disagreement by itself.
        rec(3, at: DateTime(2026, 12, 15, 9)),
        rec(4, at: DateTime(2026, 12, 12, 9)), // before #1's end
        rec(5, at: DateTime(2026, 12, 14, 8)),
      ]);
      final b = await h.read(base.nextCursor);
      expect([
        for (final r in b.records) r.time
      ], [
        HistoryTime.unknown,
        HistoryTime.device,
        HistoryTime.disagrees,
        HistoryTime.device,
      ]);
      expect(b.records.first.endedAt, isNull);
      expect(b.records.map((r) => r.era), everyElement('e0'));
    });
  });

  group("the owner's history (195 records)", () {
    final owner = loadOwnerHistory();
    final classified = {
      for (final c in classifyHistory(owner, maxChargeAmps: 25)) c.chargeId: c
    };

    test('read from nothing: every real charge once, blips left out', () async {
      use(owner);
      final (all, cursor, batches) =
          await drain('{"v":1,"e":0,"n":0,"id":null}');
      expect(batches.every((b) => b.coverage == HistoryCoverage.contiguous),
          isTrue);
      final ignored = batches.fold(0, (a, b) => a + b.ignored);
      final notCharges = classified.values
          .where((c) =>
              (c.recordClass == RecordClass.blip ||
                  c.recordClass == RecordClass.noCharge) &&
              LesterChargeHistory.outcomeOf(c.record) != 'fault')
          .length;
      expect(ignored, notCharges);
      expect(all.length + ignored, 195);
      expect({for (final r in all) r.recordId}.length, all.length);
      final byOutcome = <String, int>{};
      for (final r in all) {
        byOutcome[r.outcome] = (byOutcome[r.outcome] ?? 0) + 1;
      }
      expect(byOutcome['fault'], isNull, reason: 'no codes in this log');
      expect(byOutcome['complete'], greaterThanOrEqualTo(120));
      expect(cursorOf(cursor)['n'], 195);
    });

    test('Ah and its kind match the whole-log classifier at any boundary',
        () async {
      use(owner);
      // Start the cursor just before each record: the reader must fetch
      // the record before it to work out a running-total Ah.
      for (var n = 1; n < 195; n += 7) {
        final b = await h.read(
            jsonEncode({'v': 1, 'e': 0, 'n': n, 'id': owner[n - 1].chargeId}),
            max: 1);
        if (b.records.isEmpty) continue;
        final r = b.records.single;
        final c = classified[r.order]!;
        expect(r.ampHours, c.ahEstimate, reason: '#${r.order}');
        expect(r.ah == HistoryAh.derived, c.ahIsDerived, reason: '#${r.order}');
      }
    });
  });

  group('clock check (charger clock design)', () {
    // The charger's clock runs 3 h 7 min behind real time.
    final real = DateTime(2026, 12, 14, 20, 30);
    final deviceEnd = DateTime(2026, 12, 14, 16, 53); // = real end - 3:07
    FakeLink link0() => FakeLink([
          rec(1, at: DateTime(2026, 12, 12, 8)),
          rec(2, at: deviceEnd),
        ])
          ..minutesSince = 30;
    LesterChargeHistory history(FakeLink l, {DateTime? trusted}) =>
        LesterChargeHistory(l, trustedNow: () => trusted);

    test('idle, trusted clock: newest end paired with its minute count',
        () async {
      final b = await history(link0(), trusted: real).read(null);
      final c = b.clockCheck!;
      expect(c.basis, 'elapsed');
      expect(c.deviceAt, deviceEnd);
      expect(c.realAt, DateTime(2026, 12, 14, 20));
      expect(c.offset, -const Duration(hours: 3, minutes: 7));
      expect(c.uncertainty,
          greaterThanOrEqualTo(LesterChargeHistory.clockCheckResolution));
      expect(c.realFor(deviceEnd), DateTime(2026, 12, 14, 20));
    });

    test('no check: clock unverified, charging, old firmware, saturated',
        () async {
      final unverified = link0();
      expect((await history(unverified).read(null)).clockCheck, isNull,
          reason: 'dash clock not verified');
      expect(unverified.reads, 1, reason: 'and no extra charger reads');
      expect(
          (await history(link0()..charging = true, trusted: real).read(null))
              .clockCheck,
          isNull);
      expect(
          (await history(link0()..minutesSince = null, trusted: real)
                  .read(null))
              .clockCheck,
          isNull);
      expect(
          (await history(link0()..minutesSince = 0xFFFF, trusted: real)
                  .read(null))
              .clockCheck,
          isNull);
    });

    test('no check when a charge ends or starts during it', () async {
      final ended = link0();
      ended.afterMinutes = () => ended.add([rec(3, at: deviceEnd)]);
      expect(
          (await history(ended, trusted: real).read(null)).clockCheck, isNull);
      final started = link0();
      started.afterMinutes = () => started.charging = true;
      expect((await history(started, trusted: real).read(null)).clockCheck,
          isNull);
    });

    test('no check for an undated newest record; a failure keeps the batch',
        () async {
      final undated = FakeLink([rec(1, at: deviceEnd), rec(2)])
        ..minutesSince = 30;
      expect((await history(undated, trusted: real).read(null)).clockCheck,
          isNull);
      final failing = link0()..minutesFail = Exception('timeout');
      final b = await history(failing, trusted: real).read(null);
      expect(b.clockCheck, isNull);
      expect(b.coverage, HistoryCoverage.baseline);
    });

    test('no check when the reference clock jumps during the read', () async {
      // Codex probe: a three-day jump while the minutes are being read.
      final l = link0();
      var jumped = false;
      l.afterMinutes = () => jumped = true;
      final h = LesterChargeHistory(l,
          trustedNow: () => jumped ? real.add(const Duration(days: 3)) : real);
      expect((await h.read(null)).clockCheck, isNull);
    });

    test('the check carries the era, and never crosses an unseen reset',
        () async {
      final l = link0();
      final h = history(l, trusted: real);
      final b = await h.read(null);
      expect(b.clockCheck?.era, 'e0');
      // The log is reset after this read: the count drops below the
      // cursor. The next read sees it (a new era), and its check says so.
      l
        ..log = [rec(1, at: deviceEnd)]
        ..total = 1;
      final next = await h.read(b.nextCursor);
      expect(next.coverage, HistoryCoverage.gap);
      expect(next.clockCheck?.era, 'e1');
    });

    test('checks compare by their uncertainties', () {
      DeviceClockCheck at(int offsetS, {int u = 120}) => DeviceClockCheck(
          deviceAt: deviceEnd.add(Duration(seconds: offsetS)),
          realAt: deviceEnd,
          uncertainty: Duration(seconds: u),
          basis: 'elapsed');
      expect(at(0).disagreesWith(at(200)), isFalse);
      expect(at(0).disagreesWith(at(300)), isTrue);
      expect(at(0).covers(deviceEnd.add(const Duration(days: 14))), isTrue);
      expect(at(0).covers(deviceEnd.add(const Duration(days: 15))), isFalse);
      final j = at(60).toJson();
      expect(DeviceClockCheck.fromJson(j)?.offset, const Duration(minutes: 1));
      expect(DeviceClockCheck.fromJson({'basis': 'x'}), isNull);
    });
  });
}
