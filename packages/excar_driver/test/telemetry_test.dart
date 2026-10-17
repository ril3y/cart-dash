import 'dart:typed_data';

import 'package:excar_driver/excar_driver.dart';
import 'package:excar_protocol/excar_protocol.dart';
import 'package:test/test.dart';

import 'helpers.dart';

/// Simulated cart with a controllable clock shared by the scenario and the
/// poller.
class Rig {
  Rig._(this.link, this.tamper, this.controller, this.clock);
  final SimulatedExcarLink link;
  final TamperLink tamper;
  final ExcarController controller;
  final FakeClock clock;

  static Future<Rig> create(
      {bool scenario = false, LineNoise noise = LineNoise.none}) async {
    final clock = FakeClock();
    final store = await tableStore();
    final table = await store.varTable('TFW-P0301');
    final link = SimulatedExcarLink.fromSeed(await seedJson(),
        noise: noise,
        scenarioTable: scenario ? table : null,
        elapsed: () => clock.elapsed);
    final tamper = TamperLink(link);
    final c = ExcarController(tamper, store, config: fastConfig);
    await c.connect();
    return Rig._(link, tamper, c, clock);
  }

  ExcarPoller poller([PollerConfig config = const PollerConfig()]) =>
      ExcarPoller(controller, config: config, clock: clock.now);
}

class FakeClock {
  final DateTime start = DateTime.utc(2026, 10, 17, 12);
  Duration elapsed = Duration.zero;
  DateTime now() => start.add(elapsed);
  void advance(Duration d) => elapsed += d;
}

void main() {
  group('lanes', () {
    test(
        'fast lane = 3 blocks, slow lane spread over cycles; parked values from the dump',
        () async {
      final rig = await Rig.create();
      final p = rig.poller();
      expect(p.fastBlocks.map((b) => (b.start, b.size)),
          [(0x208, 24), (0x256, 2), (0x2F2, 2)]);
      expect(p.slowBlocks.length, lessThanOrEqualTo(10));
      final s = await p.pollOnce();
      // First cycle reads every slow block too.
      for (final n in [...kFastVars, ...kSlowVars]) {
        expect(s[n]!.status, ReadingStatus.fresh, reason: n);
      }
      expect(s['DCVoltage']!.value, 50.41);
      expect(s['KSIVoltage']!.value, 50.27);
      expect(s['CtrlPwrVoltage']!.value, 13.08);
      expect(s['IGBTTemperature']!.value, 35);
      expect(s['MotorTemperature']!.value, 30);
      expect(s['BoardTemperature']!.value, 62);
      expect(s['BatBdiPercentage']!.value, 96.2);
      expect(s['FwdDI']!.value, 0); // neutral at dump time
      expect(s['ActiveFault']!.value, 0);
      expect(s['TotalMeater']!.value, 232.8);
      expect(s['OperatingTime']!.value, 78.8);
      expect(s['DCVoltage']!.unit, 'V');
      expect(s.speedFromRpmKmh, 0);
    });

    test('later cycles: all fast blocks + one slow block each', () async {
      final rig = await Rig.create();
      final p = rig.poller();
      await p.pollOnce();
      final before = rig.controller.stats.transactions;
      await p.pollOnce();
      expect(rig.controller.stats.transactions - before, 3 + 1);
    });

    test('bulk fault read interleaves with polling on the same link', () async {
      final rig = await Rig.create();
      final p = rig.poller();
      final faults = rig.controller.readFaults();
      final polls = [for (var i = 0; i < 3; i++) await p.pollOnce()];
      final f = await faults;
      expect(polls.last['DCVoltage']!.isFresh, isTrue);
      expect(f.faults.history.chronological, isNotEmpty);
    });
  });

  group('staleness and plausibility', () {
    test('values age to stale (fast 1 s, slow 5 s) when reads stop succeeding',
        () async {
      final rig = await Rig.create();
      final p = rig.poller();
      await p.pollOnce();
      rig.tamper.mute = true;
      rig.clock.advance(const Duration(milliseconds: 1500));
      final s = await p.pollOnce();
      expect(s['DCVoltage']!.status, ReadingStatus.stale);
      expect(s['DCVoltage']!.value, 50.41); // last good value kept, greyed
      expect(s['IGBTTemperature']!.status, ReadingStatus.fresh);
      rig.clock.advance(const Duration(seconds: 5));
      final s2 = await p.pollOnce();
      expect(s2['IGBTTemperature']!.status, ReadingStatus.stale);
      expect(rig.controller.needsReconnect, isTrue);
    });

    test(
        'a checksum-valid but corrupted reply (compensating flips) is gated, not shown',
        () async {
      final rig = await Rig.create();
      final p = rig.poller();
      await p.pollOnce();
      rig.clock.advance(const Duration(milliseconds: 100));
      rig.tamper
        ..matchNext = ((req) =>
            req[1] == cmdReadMemEx && req[4] == 0x08 && req[5] == 0x02)
        ..tamper = ((r) {
          final t = Uint8List.fromList(r);
          // DCVoltage high byte 0x13 -> 0x93 and a +0x80 elsewhere: CS still OK.
          t[3] ^= 0x80;
          t[5] ^= 0x80;
          return t;
        });
      final s = await p.pollOnce();
      expect(rig.controller.stats.checksumErrors, 0);
      expect(s['DCVoltage']!.status, ReadingStatus.stale);
      expect(s['DCVoltage']!.value, 50.41);
      expect(s['DCVoltage']!.note, startsWith('rejected'));
      expect(p.rejectedSamples, greaterThan(0));
      rig.clock.advance(const Duration(milliseconds: 100));
      final s2 = await p.pollOnce();
      expect(s2['DCVoltage']!.status, ReadingStatus.fresh);
    });

    test('gate: range, enum, jump with confirmation', () {
      final g = PlausibilityGate(const PlausibilityRule(
          min: -30, max: 80, maxRatePerSecond: 80, jumpSlack: 0.5));
      final t0 = DateTime.utc(2026);
      DateTime t(int ms) => t0.add(Duration(milliseconds: ms));
      expect(g.check(0, 0, t(0)), GateVerdict.accept);
      expect(g.check(0, 100, t(100)), GateVerdict.rejectRange);
      expect(g.check(0, 7.5, t(100)), GateVerdict.accept); // 75 km/h/s
      expect(g.check(0, 30, t(200)), GateVerdict.rejectJump); // +22.5 in 100 ms
      expect(g.lastAccepted, 7.5);
      expect(
          g.check(0, 30.2, t(300)), GateVerdict.accept); // confirmed new level
      final e = PlausibilityGate(const PlausibilityRule(), allowed: {0, 1});
      expect(e.check(2, 2, t(0)), GateVerdict.rejectEnum);
      expect(e.check(1, 1, t(0)), GateVerdict.accept);
    });

    test('table limits are used where no default rule exists', () async {
      final t = await (await tableStore()).varTable('TFW-P0301');
      final g = PlausibilityGate.forVar(t['MotDirReq'], {});
      expect(g.rule.min, isNull);
      final soc = PlausibilityGate.forVar(t['BatBdiPercentage'], {});
      expect(soc.rule.max, 100);
      final fwd = PlausibilityGate.forVar(t['FwdDI'], {});
      expect(fwd.allowed, {0, 1});
    });
  });

  group('scripted drive scenario', () {
    test(
        'scenario profile: 0 -> 25 mph, hill sag below the 43.33 V cutback, regen',
        () {
      final s = DriveScenario();
      expect(s.at(1).mph, 0);
      expect(s.at(8).mph, closeTo(20, 0.01));
      expect(s.at(25).mph, 25);
      expect(s.at(25).kmh, closeTo(40.23, 0.01));
      expect(s.rpmForKmh(s.at(25).kmh), closeTo(5228, 5));
      expect(s.at(35).packV, lessThan(43.33));
      expect(s.at(35).uvCutbackAlarm, isTrue);
      expect(s.at(50).packA, lessThan(0));
      expect(s.at(58).mph, 0);
      expect(s.at(60 + 25).mph, 25); // loops
    });

    test(
        'poller follows the drive at 10 Hz; gates accept real motion; alarm visible',
        () async {
      final rig = await Rig.create(scenario: true);
      final p = rig.poller();
      final samples = <double, ExcarSnapshot>{};
      for (var i = 0; i <= 600; i++) {
        rig.clock.elapsed = Duration(milliseconds: 100 * i);
        samples[i / 10] = await p.pollOnce();
        if (i == 350) {
          final f = await rig.controller.readFaults();
          expect(f.alarms.active.map((a) => a.name),
              contains('UnderVoltageCutback'));
        }
      }
      ExcarSnapshot at(double t) => samples[t]!;
      expect(at(25)['VehSpeedKmh']!.value, closeTo(40.2, 0.15));
      expect(at(25)['MotorSpeed']!.value, closeTo(5228, 5));
      expect(at(25).speedFromRpmKmh, closeTo(40.2, 0.2));
      expect(at(35)['DCVoltage']!.value, lessThan(43.33));
      expect(at(50)['DCCurrent']!.value, lessThan(0));
      expect(at(59)['VehSpeedKmh']!.value, 0);
      // Real motion must never be gated out: every fast sample fresh.
      for (final e in samples.entries) {
        for (final n in kFastVars) {
          expect(e.value[n]!.status, ReadingStatus.fresh,
              reason: '$n at ${e.key}s');
        }
      }
      expect(p.rejectedSamples, 0);
      expect((at(59)['TotalMeater']!.value as num), greaterThan(232.8));
      expect(rig.link.target.forbiddenSeen, isEmpty);
    });

    test('noisy line during the drive: wrong numbers are never shown',
        () async {
      final rig = await Rig.create(
          scenario: true,
          noise: const LineNoise(flipPerByte: 0.02, dropReply: 0.01, seed: 3));
      final p = rig.poller();
      final drive = DriveScenario();
      var fresh = 0, stale = 0;
      for (var i = 0; i <= 600; i++) {
        rig.clock.elapsed = Duration(milliseconds: 100 * i);
        final s = await p.pollOnce();
        final r = s['VehSpeedKmh']!;
        if (r.isFresh) {
          fresh++;
          expect(r.value!.toDouble(), closeTo(drive.at(i / 10).kmh, 0.11),
              reason: 't=${i / 10}');
        } else {
          stale++;
        }
        final v = s['DCVoltage']!;
        if (v.isFresh) {
          expect(v.value!.toDouble(), closeTo(drive.at(i / 10).packV, 0.011));
        }
      }
      expect(fresh, greaterThan(550));
      // ignore: avoid_print
      print(
          'noisy drive: VehSpeedKmh fresh $fresh, stale $stale; ${rig.controller.stats}; '
          'flipped ${rig.link.flippedBytes}, dropped ${rig.link.droppedReplies}');
    });
  });
}
