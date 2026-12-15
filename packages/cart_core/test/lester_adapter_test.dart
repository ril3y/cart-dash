import 'package:cart_core/cart_core.dart';
import 'package:fake_async/fake_async.dart';
import 'package:test/test.dart';

/// The Lester's own rules, replayed from charges the cart logged
/// (cart_log.db on the head unit, copied to
/// .claude/incidents/2026-12-14-charge-fixtures/). The log records the
/// fused `battery.*` keys, so each timeline is the stage and plug changes
/// as logged, at their minute offsets, fed back as the charger's keys.
/// Only this adapter knows these stage names; what leaves it is
/// `ChargePhase` and `ChargeOutcome`.
void main() {
  final t0 = DateTime(2026, 12, 4, 21, 59, 12);
  late Map<String, Signal> values;
  late LesterPackAdapter lester;

  setUp(() {
    values = {};
    lester = LesterPackAdapter();
  });

  DateTime at(num minutes) => t0.add(Duration(seconds: (minutes * 60).round()));

  void put(String key, Object? v, DateTime when) => values[key] = Signal(
      key: key,
      value: v,
      quality: SignalQuality.live,
      timestamp: when,
      source: 'charger.live');

  /// The adapter's reading at [minutes], after setting [changes] then.
  PackReading read(num minutes, [Map<String, Object?> changes = const {}]) {
    final when = at(minutes);
    for (final e in changes.entries) {
      put(e.key, e.value, when);
    }
    // The charger re-sends its status every few seconds: same values, new
    // time.
    for (final k in values.keys.toList()) {
      put(k, values[k]!.value, when);
    }
    return lester.read((k) => values[k], when)!;
  }

  Map<String, Object?> plugIn(String stage) => {
        Keys.chargerAcPresent: true,
        Keys.chargerCharging: true,
        Keys.chargerStage: stage,
      };

  const idle = {
    Keys.chargerStage: 'idle',
    Keys.chargerCharging: false,
    Keys.chargerAmps: 0.0,
  };

  /// Replays [stages] (minute -> stage), reading every minute between, and
  /// returns the reading after the last.
  PackReading replay(Map<num, String> stages, {num? until}) {
    final marks = stages.keys.toList()..sort();
    final end = until ?? marks.last;
    var r = read(marks.first, plugIn(stages[marks.first]!));
    for (var m = marks.first + 1; m <= end; m++) {
      final change = stages[m];
      r = change == null
          ? read(m)
          : change == 'idle'
              ? read(m, idle)
              : read(m, {Keys.chargerStage: change});
    }
    return r;
  }

  group('finished charges from the log are complete', () {
    test('session 204 (12-04): bulk 335 min, absorb 15, finish 103', () {
      final r = replay({0: 'bulk', 335: 'absorb', 350: 'finish', 453: 'idle'});
      expect(r.phase, ChargePhase.idle);
      expect(r.outcome, ChargeOutcome.complete);
      expect(r.outcomeAt, at(453));
    });

    test('session 192 (12-01): pack nearly full, finish 45 min', () {
      final r = replay({0: 'bulk', 2: 'absorb', 3: 'finish', 47: 'idle'});
      expect(r.outcome, ChargeOutcome.complete);
    });

    test('session 164 (11-25): finish 72 min', () {
      final r = replay({0: 'bulk', 20: 'absorb', 32: 'finish', 104: 'idle'});
      expect(r.outcome, ChargeOutcome.complete);
    });
  });

  group('phases', () {
    test('bulk is the main charge; absorb and finish are topping', () {
      expect(read(0, plugIn('bulk')).phase, ChargePhase.charging);
      expect(read(1, {Keys.chargerStage: 'absorb'}).phase, ChargePhase.topping);
      expect(read(2, {Keys.chargerStage: 'finish'}).phase, ChargePhase.topping);
      expect(
          read(3, {Keys.chargerStage: 'phase 4'}).phase, ChargePhase.topping);
    });

    test('a stage name it does not know is no phase', () {
      expect(read(0, plugIn('done')).phase, isNull);
    });

    test(
        '12-14: plugged in at 82 %, it says 100 % in bulk: a charge, '
        'no outcome', () {
      final r = read(0, {...plugIn('bulk'), Keys.chargerSocPct: 100.0});
      expect(r.phase, ChargePhase.charging);
      expect(r.soc, 100, reason: 'passed on as its estimate, nothing more');
      expect(r.socKind, SocKind.estimated);
      expect(r.outcome, isNull);
    });

    test(
        'session 189 (12-01): "balance" at 12 A from plug-in is a charge, '
        'not maintenance', () {
      final r = replay({0: 'balance'}, until: 93);
      expect(r.phase, ChargePhase.charging);
      expect(r.outcome, isNull);
    });

    test('the phase code wins over a stale balance flag', () {
      final r = read(0, {...plugIn('balance'), Keys.chargerPhase: 0});
      expect(r.phase, ChargePhase.charging);
      final post = read(5, {Keys.chargerPhase: -1});
      expect(post.phase, ChargePhase.maintaining,
          reason: 'post-charge by the code');
    });

    test('equalize after a completed charge is maintaining', () {
      replay({0: 'bulk', 10: 'finish', 40: 'idle'});
      final r = read(41, {Keys.chargerStage: 'equalize'});
      expect(r.phase, ChargePhase.maintaining);
      expect(r.outcome, ChargeOutcome.complete);
    });
  });

  group('charges that did not finish', () {
    test('session 165 (11-25): unplugged in absorb', () {
      replay({0: 'bulk', 6: 'absorb'}, until: 8);
      final r = read(8, {Keys.chargerAcPresent: false});
      expect(r.outcome, ChargeOutcome.interrupted);
      expect(r.outcomeAt, at(8));
    });

    test('session 167 (11-25): unplugged in bulk', () {
      replay({0: 'bulk'}, until: 2);
      final r = read(2.5, {Keys.chargerAcPresent: false});
      expect(r.outcome, ChargeOutcome.interrupted);
    });

    test('idle straight out of bulk (stopped, AC still there)', () {
      final r = replay({0: 'bulk', 30: 'idle'});
      expect(r.outcome, ChargeOutcome.interrupted);
    });

    test('a finish shorter than 20 min is not complete', () {
      final r = replay({0: 'bulk', 5: 'finish', 15: 'idle'});
      expect(r.outcome, ChargeOutcome.interrupted);
    });

    test('a fault during the charge', () {
      replay({0: 'bulk'}, until: 3);
      read(4, {Keys.chargerLedFault: 'overTemp'});
      read(5, {Keys.chargerLedFault: null});
      final r = replay({6: 'finish', 40: 'idle'});
      expect(r.outcome, ChargeOutcome.fault);
    });
  });

  group('after a restart (the dash did not see the whole charge)', () {
    test('arrived during finish, idle 10 min later: unknown', () {
      final r = replay({0: 'finish', 10: 'idle'});
      expect(r.outcome, ChargeOutcome.unknown);
    });

    test('arrived during finish, saw 25 min of it: complete', () {
      final r = replay({0: 'finish', 25: 'idle'});
      expect(r.outcome, ChargeOutcome.complete);
    });

    test('arrived after the charge: idle has no outcome', () {
      final r = read(0, {...plugIn('idle'), Keys.chargerCharging: false});
      expect(r.phase, ChargePhase.idle);
      expect(r.outcome, isNull);
    });
  });

  group('only what the dash watched counts (Codex probes, 2026-12-14)', () {
    test('one finish frame, silence, idle 30 min later: not complete', () {
      replay({0: 'bulk', 5: 'finish'});
      // No readings at all for 30 min (link lost, or the dash asleep).
      final r = read(35, idle);
      expect(r.outcome, isNot(ChargeOutcome.complete));
      expect(r.outcome, ChargeOutcome.unknown);
    });

    test('back after silence, then 25 min of finish watched: complete', () {
      replay({0: 'bulk', 5: 'finish'});
      final r = replay({40: 'finish', 65: 'idle'});
      expect(r.outcome, ChargeOutcome.complete);
    });

    test('voltage heartbeats without its status do not keep the watch', () {
      replay({0: 'bulk', 5: 'finish'});
      // 30 min of voltage only (no stage, phase, charging or AC update).
      for (var m = 6; m <= 35; m++) {
        put(Keys.chargerVolts, 61.0, at(m));
        lester.read((k) => values[k], at(m));
      }
      final r = read(36, idle);
      expect(r.outcome, isNot(ChargeOutcome.complete));
    });

    test('heartbeats (AC, volts, amps) without status do not keep the watch',
        () {
      replay({0: 'bulk', 5: 'finish'});
      for (var m = 6; m <= 26; m++) {
        put(Keys.chargerAcPresent, true, at(m));
        put(Keys.chargerVolts, 61.0, at(m));
        put(Keys.chargerAmps, 4.0, at(m));
        lester.read((k) => values[k], at(m));
      }
      final r = read(26, idle);
      expect(r.outcome, isNot(ChargeOutcome.complete));
    });

    test('AC gone on a heartbeat still ends the charge', () {
      replay({0: 'bulk'}, until: 3);
      put(Keys.chargerAcPresent, false, at(4));
      final r = lester.read((k) => values[k], at(4))!;
      expect(r.outcome, ChargeOutcome.interrupted);
    });

    test('a clock step back breaks the watch too', () {
      replay({0: 'bulk', 5: 'finish'}, until: 30);
      final r = read(10, idle);
      expect(r.outcome, isNot(ChargeOutcome.complete));
    });

    test('a fault first seen on the last frame makes it a fault', () {
      replay({0: 'bulk', 5: 'finish'}, until: 40);
      final r = read(41, {...idle, Keys.chargerLedFault: 'overTemp'});
      expect(r.outcome, ChargeOutcome.fault);
    });

    test('a fault, then AC gone: fault, not interrupted', () {
      replay({0: 'bulk'}, until: 3);
      final r = read(
          4, {Keys.chargerLedFault: 'overTemp', Keys.chargerAcPresent: false});
      expect(r.outcome, ChargeOutcome.fault);
    });
  });

  test('a new charge clears the last outcome', () {
    replay({0: 'bulk', 10: 'finish', 40: 'idle'});
    final r = read(50, {Keys.chargerStage: 'bulk', Keys.chargerCharging: true});
    expect(r.outcome, isNull);
    expect(r.phase, ChargePhase.charging);
  });

  test('each field carries its own time', () {
    read(0, plugIn('bulk'));
    put(Keys.chargerVolts, 52.0, at(1));
    put(Keys.chargerAmps, 20.0, at(0.5));
    final r = lester.read((k) => values[k], at(1))!;
    expect(r.timeOf(PackField.voltage), at(1));
    expect(r.timeOf(PackField.current), at(0.5));
    expect(r.point, MeasurementPoint.chargerOutput);
  });

  test('through the pack model: phase and outcome on battery.*', () {
    fakeAsync((a) {
      final now = a.getClock(t0).now;
      final bus = VehicleBus();
      final writer = bus.claimWriter();
      PackFusion(
              bus: bus,
              writer: writer,
              adapters: [LesterPackAdapter()],
              clock: now)
          .start();
      void p(Map<String, Object?> m) {
        for (final e in m.entries) {
          writer.put(e.key, e.value,
              quality: SignalQuality.live, source: 'charger.live', at: now());
        }
      }

      p({...plugIn('bulk'), Keys.chargerAmps: 20.0, Keys.chargerVolts: 52.0});
      a.elapse(const Duration(seconds: 1));
      expect(bus.latest(Keys.batteryChargePhase)?.value, 'charging');
      expect(bus.latest(Keys.batteryChargeOutcome), isNull);
      p({Keys.chargerStage: 'finish'});
      // Its status every 6 s.
      for (var i = 0; i < 300; i++) {
        p({Keys.chargerStage: 'finish', Keys.chargerVolts: 61.0});
        a.elapse(const Duration(seconds: 6));
      }
      p(idle);
      final ended = now();
      a.elapse(const Duration(seconds: 1));
      expect(bus.latest(Keys.batteryChargePhase)?.value, 'idle');
      final o = bus.latest(Keys.batteryChargeOutcome)!;
      expect(o.value, 'complete');
      expect(o.timestamp, ended);
      // The stage name still reaches the dash, for display.
      expect(bus.latest(Keys.batteryStage)?.value, 'idle');
    });
  });
}
