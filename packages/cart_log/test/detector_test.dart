import 'package:cart_log/cart_log.dart';
import 'package:test/test.dart';
import 'package:vehicle_bus/vehicle_bus.dart';

/// A tiny bus: values with a quality, read like `VehicleBus.latest`.
class FakeRead {
  final values = <String, Signal>{};
  SignalQuality quality = SignalQuality.live;

  void set(Map<String, Object?> v, DateTime at) {
    for (final e in v.entries) {
      values[e.key] = Signal(
          key: e.key,
          value: e.value,
          quality: quality,
          timestamp: at,
          source:
              quality == SignalQuality.sim ? 'charger.sim' : 'charger.live');
    }
  }

  void staleAll() => values.updateAll((_, s) => s.toStale());
  Signal? call(String k) => values[k];
}

final t0 = DateTime(2026, 10, 26, 20);
DateTime at(int seconds) => t0.add(Duration(seconds: seconds));

Map<String, Object?> charging({num? minutes, bool ac = true, num soc = 40}) => {
      Keys.batteryState: 'charging',
      Keys.batteryPlugged: ac,
      Keys.batterySocPct: soc,
      Keys.batteryChargeMinutes: minutes,
    };

Map<String, Object?> idle({bool ac = true}) => {
      Keys.batteryState: 'resting',
      Keys.batteryPlugged: ac,
      Keys.batteryChargeMinutes: null,
    };

void main() {
  late MemoryLogStore store;
  late ChargeDetector d;
  late FakeRead bus;

  setUp(() {
    store = MemoryLogStore();
    d = ChargeDetector(store);
    bus = FakeRead();
  });

  /// Events without the periodic last-seen saves.
  List<SessionEvent> major(List<SessionEvent> e) => [
        for (final x in e)
          if (x is! SessionUpdated) x
      ];

  List<SessionEvent> step(int s, [Map<String, Object?>? v]) {
    if (v != null) bus.set(v, at(s));
    return major(d.update(bus.call, at(s)));
  }

  test('opens on charging with AC; seen start knows the start SOC', () {
    expect(step(0, idle()), isEmpty);
    final e = step(10, charging(minutes: 0, soc: 35));
    expect(e.single, isA<SessionOpened>());
    final s = d.current!;
    expect(s.startedAt, at(10));
    expect(s.startKnown, isTrue);
    expect(s.startSoc, 35);
    expect(s.id, isNotNull);
    expect(store.openSession(SessionTypes.charge, sim: false)!.id, s.id);
  });

  test('does not open while charging is stale or AC reported absent', () {
    bus.set(charging(), at(0));
    bus.staleAll();
    expect(d.update(bus.call, at(0)), isEmpty);
    expect(step(1, charging(ac: false)), isEmpty);
    expect(d.current, isNull);
  });

  test('backdates a charge first seen mid-way from minutes-charging', () {
    step(0, charging(minutes: 90, soc: 70));
    final s = d.current!;
    expect(s.startedAt, at(0).subtract(const Duration(minutes: 90)));
    expect(s.startKnown, isTrue);
    expect(s.startSoc, isNull, reason: 'mid-charge SOC is not the start');
  });

  test('without a count, dates from first seen and backdates once known', () {
    step(0, charging());
    expect(d.current!.startedAt, at(0));
    expect(d.current!.startKnown, isFalse);
    bus.set(charging(minutes: 45), at(30));
    final e = d.update(bus.call, at(30));
    expect(e.single, isA<SessionUpdated>());
    expect(d.current!.startedAt, at(30).subtract(const Duration(minutes: 45)));
    expect(d.current!.startKnown, isTrue);
  });

  // The K706 after an app restart mid-charge (2026-11-06 21:40): the
  // controller came up first (resting), then the charger's current
  // (charging, no count yet), then its status with the count (3 h 15 m).
  // The start was stamped at the restart and never corrected.
  test("a start taken from a seen idle yields to the charger's count", () {
    step(0, idle());
    step(10, charging());
    expect(d.current!.startedAt, at(10));
    expect(d.current!.startKnown, isTrue);
    bus.set(charging(minutes: 195), at(20));
    final e = d.update(bus.call, at(20));
    expect(e.single, isA<SessionUpdated>());
    expect(d.current!.startedAt, at(20).subtract(const Duration(minutes: 195)));
    expect(d.current!.startKnown, isTrue);
  });

  // The K706 again (22:19 → 22:27): the unit went down mid-charge and came
  // back as the charger was finishing: first a resting pulse, then the
  // last charging pulse of the same charge. One charge, one session, and
  // no "complete" in between (it would post a false notice).
  test('restart into a finishing charge: a resting pulse does not close it',
      () {
    step(0, charging(minutes: 0));
    step(600, charging(minutes: 10));
    d.persist();
    final id = d.current!.id;
    final d2 = ChargeDetector(store);
    bus.set(idle(), at(1200));
    expect(major(d2.update(bus.call, at(1200))), isEmpty);
    bus.set(charging(minutes: 20), at(1210));
    final e = major(d2.update(bus.call, at(1210)));
    expect(e.single, isA<SessionResumed>());
    expect(d2.current!.id, id);
    expect(store.sessions(SessionTypes.charge, sim: false), hasLength(1));
  });

  // But a charge that completed and a new one with no count to tie them
  // stay apart (a BMS or shunt sees a charge, not which one).
  test('a completed charge is not reopened by a countless new one', () {
    step(0, charging(minutes: 0));
    step(600, charging(minutes: 10));
    step(900, {...idle(), Keys.batteryChargeOutcome: 'complete'});
    step(920);
    expect(d.current, isNull);
    final e = step(1200, charging());
    expect(e.single, isA<SessionOpened>());
    expect(store.sessions(SessionTypes.charge, sim: false), hasLength(2));
  });

  test('clock evidence: confirmed only while every write was', () {
    var ok = true;
    d = ChargeDetector(store, clockConfirmed: () => ok);
    step(0, idle());
    step(1, charging(minutes: 0));
    expect(d.current!.clockConfirmed, isTrue);
    expect(store.session(d.current!.id!)!.clockConfirmed, isTrue);
    ok = false; // the dash's clock went unverified mid-charge
    step(5, charging(minutes: 0));
    expect(d.current!.clockConfirmed, isFalse);
    expect(store.session(d.current!.id!)!.clockConfirmed, isFalse,
        reason: 'saved at once, not at the next periodic save');
    ok = true; // confirmed again later: this session stays unconfirmed
    step(100, charging(minutes: 2));
    step(200, idle());
    step(210);
    final e = step(216, {Keys.batteryChargeOutcome: 'complete'});
    expect((e.single as SessionClosed).session.clockConfirmed, isFalse);
    // Not tracked: stays null.
    expect(ChargeDetector(store).clockConfirmed, isNull);
  });

  test('closes on charge complete after the debounce, ended when first seen',
      () {
    step(0, idle());
    step(1, charging(minutes: 0));
    step(100, charging(minutes: 2));
    expect(step(200, idle()), isEmpty, reason: 'debounce');
    expect(step(210), isEmpty);
    final e = step(216, {Keys.batteryChargeOutcome: 'complete'});
    final closed = (e.single as SessionClosed).session;
    expect(closed.endedAt, at(200));
    expect(closed.endReason, EndReasons.complete);
    expect(d.current, isNull);
  });

  test('a device that ends before the state goes resting: ended at its end',
      () {
    // The Lester: idle and its outcome at 1260 s, the pack model still
    // "charging" until 1270 s.
    step(0, idle());
    step(1, charging(minutes: 0));
    step(1200, charging(minutes: 20));
    expect(step(1260, {Keys.batteryChargeOutcome: 'complete'}), isEmpty);
    expect(step(1270, idle()), isEmpty, reason: 'debounce');
    final closed = (step(1286).single as SessionClosed).session;
    expect(closed.endedAt, at(1260));
    expect(closed.endReason, EndReasons.complete);
  });

  for (final entry in {
    'interrupted': EndReasons.interrupted,
    'fault': EndReasons.fault,
    'unknown': EndReasons.stopped,
    null: EndReasons.stopped,
  }.entries) {
    test('BMS-only stop records the observed outcome ${entry.key}', () {
      step(0, {Keys.batteryState: 'charging'});
      step(60, {Keys.batteryState: 'resting'});
      final closed = step(76, {Keys.batteryChargeOutcome: entry.key}).single
          as SessionClosed;
      expect(closed.session.endReason, entry.value);
    });
  }

  test('resting through topping resumes on restart and waits for idle', () {
    step(0, charging());
    d.persist();
    d = ChargeDetector(store);
    final events = step(30, {...idle(), Keys.batteryChargePhase: 'topping'});
    expect(events.single, isA<SessionResumed>());
    expect(step(60, {Keys.batteryChargePhase: 'topping'}), isEmpty);
    expect(step(70, {Keys.batteryChargePhase: 'idle'}), isEmpty);
    final closed = step(86, {Keys.batteryChargeOutcome: 'complete'}).single
        as SessionClosed;
    expect(closed.session.endedAt, at(70));
    expect(closed.session.endReason, EndReasons.complete);
  });

  test('a stale, prior or future outcome cannot complete this session', () {
    for (final instant in [0, 60, 200]) {
      store = MemoryLogStore();
      d = ChargeDetector(store);
      bus.values.clear();
      step(30, charging());
      step(70, idle());
      bus.set({Keys.batteryChargeOutcome: 'complete'}, at(instant));
      if (instant == 60) {
        bus.values.update(Keys.batteryChargeOutcome, (s) => s.toStale());
      }
      final event = step(90).single as SessionClosed;
      expect(event.session.endReason, EndReasons.stopped);
    }
  });

  test(
      'phase-only topping holds a charge until the phase expires and the link is lost',
      () {
    step(0, charging());
    bus.values.clear();
    expect(step(50, {Keys.batteryChargePhase: 'topping'}), isEmpty);
    expect(d.current!.lastSeenAt, at(50));
    expect(step(100), isEmpty);
    final closed = step(400).single as SessionClosed;
    expect(closed.session.endReason, EndReasons.lost);
  });

  test('a backward time step across a restart cannot resume the future episode',
      () {
    step(300, charging());
    d.persist();
    final id = d.current!.id;
    d = ChargeDetector(store);
    final events = step(60, charging());
    expect(events.whereType<SessionResumed>(), isEmpty);
    expect(events.whereType<SessionClosed>().single.session.endReason,
        EndReasons.lost);
    expect(d.current!.id, isNot(id));
  });

  test('a single odd not-charging reading does not split the charge', () {
    step(0, charging(minutes: 0));
    step(5, idle());
    expect(step(10, charging(minutes: 0)), isEmpty);
    expect(step(40), isEmpty);
    expect(d.current, isNotNull);
    expect(store.sessions(SessionTypes.charge, sim: false), hasLength(1));
  });

  test('closes as unplugged when the charger reports AC gone', () {
    step(0, charging(minutes: 0));
    step(50, idle(ac: false));
    final closed = (step(70).single as SessionClosed).session;
    expect(closed.endReason, EndReasons.unplugged);
    expect(closed.endedAt, at(50));
  });

  test('BLE blip: stale data keeps the session open within the grace', () {
    step(0, charging(minutes: 0));
    step(60, charging(minutes: 1));
    bus.staleAll();
    expect(major(d.update(bus.call, at(60 + 4 * 60))), isEmpty);
    expect(step(60 + 4 * 60 + 30, charging(minutes: 5)), isEmpty);
    expect(store.sessions(SessionTypes.charge, sim: false), hasLength(1));
    expect(d.current!.lastSeenAt, at(60 + 4 * 60 + 30));
  });

  test('link lost past the grace closes at last seen; same charge reopens', () {
    step(0, charging(minutes: 0));
    step(60, charging(minutes: 1));
    bus.staleAll();
    final e = d.update(bus.call, at(60 + 6 * 60));
    final closed = (e.single as SessionClosed).session;
    expect(closed.endReason, EndReasons.lost);
    expect(closed.endedAt, at(60));
    // Ten minutes later the charger is back, same charge (count agrees).
    final back = step(60 + 16 * 60, charging(minutes: 17));
    expect(back.single, isA<SessionResumed>());
    expect(d.current!.id, closed.id);
    expect(d.current!.isOpen, isTrue);
    expect(store.sessions(SessionTypes.charge, sim: false), hasLength(1));
  });

  test('a new charge after a lost one opens a new session', () {
    step(0, charging(minutes: 0));
    bus.staleAll();
    d.update(bus.call, at(10 * 60));
    // 20 min later, a charge that started 1 min ago: not the same one.
    final e = step(20 * 60, charging(minutes: 1));
    expect(e.single, isA<SessionOpened>());
    expect(store.sessions(SessionTypes.charge, sim: false), hasLength(2));
  });

  test('restart mid-charge resumes the stored session, no duplicate', () {
    step(0, charging(minutes: 0));
    step(600, charging(minutes: 10));
    d.persist();
    final id = d.current!.id;
    // New app run: new detector, same store.
    final d2 = ChargeDetector(store);
    expect(d2.start(at(700)), isEmpty);
    bus.set(charging(minutes: 12), at(720));
    final e = major(d2.update(bus.call, at(720)));
    expect(e.single, isA<SessionResumed>());
    expect(d2.current!.id, id);
    expect(store.sessions(SessionTypes.charge, sim: false), hasLength(1));
  });

  test('restart after the charge ended closes the stored one at last seen', () {
    step(0, charging(minutes: 0));
    step(600, charging(minutes: 10));
    d.persist();
    final d2 = ChargeDetector(store);
    bus.set(idle(), at(900));
    expect(major(d2.update(bus.call, at(900))), isEmpty,
        reason: 'debounced like any close');
    bus.set(idle(), at(916));
    final closed =
        (major(d2.update(bus.call, at(916))).single as SessionClosed).session;
    expect(closed.endedAt, at(600));
    expect(closed.endReason, EndReasons.stopped);
    expect(d2.current, isNull);
  });

  test('restart mid-charge: an idle status before the charger speaks waits',
      () {
    step(0, charging(minutes: 0));
    step(60, charging(minutes: 1));
    d.persist();
    final id = d.current!.id;
    final d2 = ChargeDetector(store);
    // The controller is up first: the pack model says resting, and there
    // is no plug state at all yet (2026-12-14, a reinstall mid-bulk).
    bus.values.clear();
    bus.set({Keys.batteryState: 'resting'}, at(90));
    expect(major(d2.update(bus.call, at(90))), isEmpty);
    expect(d2.current!.id, id, reason: 'not closed as complete');
    bus.set({Keys.batteryState: 'resting'}, at(110));
    expect(major(d2.update(bus.call, at(110))), isEmpty);
    // The charger connects: still charging, the same charge.
    bus.set(charging(minutes: 2), at(120));
    final e = major(d2.update(bus.call, at(120)));
    expect(e.single, isA<SessionResumed>());
    expect(d2.current!.id, id);
    expect(store.sessions(SessionTypes.charge, sim: false), hasLength(1));
  });

  test('restart: no charger within the grace closes it as lost, not complete',
      () {
    step(0, charging(minutes: 0));
    step(60, charging(minutes: 1));
    d.persist();
    final d2 = ChargeDetector(store);
    bus.values.clear();
    bus.set({Keys.batteryState: 'resting'}, at(90));
    expect(major(d2.update(bus.call, at(90))), isEmpty);
    bus.set({Keys.batteryState: 'resting'}, at(90 + 121));
    final closed =
        (major(d2.update(bus.call, at(90 + 121))).single as SessionClosed)
            .session;
    expect(closed.endReason, EndReasons.lost);
    expect(closed.endedAt, at(60));
  });

  test('restart wait runs out even when the status goes stale', () {
    step(0, charging(minutes: 0));
    step(60, charging(minutes: 1));
    d.persist();
    final d2 = ChargeDetector(store);
    bus.values.clear();
    bus.set({Keys.batteryState: 'resting'}, at(90));
    expect(major(d2.update(bus.call, at(90))), isEmpty);
    bus.staleAll();
    expect(major(d2.update(bus.call, at(150))), isEmpty);
    final closed =
        (major(d2.update(bus.call, at(90 + 600))).single as SessionClosed)
            .session;
    expect(closed.endReason, EndReasons.lost);
    expect(closed.endedAt, at(60));
  });

  test('no fresh status at all after a restart: the stored one ends lost', () {
    step(0, charging(minutes: 0));
    step(60, charging(minutes: 1));
    d.persist();
    final d2 = ChargeDetector(store);
    expect(d2.start(at(90)), isEmpty, reason: 'recent: may resume');
    bus.values.clear();
    expect(major(d2.update(bus.call, at(100))), isEmpty);
    final closed =
        (major(d2.update(bus.call, at(100 + 121))).single as SessionClosed)
            .session;
    expect(closed.endReason, EndReasons.lost);
    expect(closed.endedAt, at(60));
    expect(store.openSession(SessionTypes.charge, sim: false), isNull);
    // The charge shows up later after all: the same session again.
    bus.set(charging(minutes: 5), at(300));
    expect(major(d2.update(bus.call, at(300))).single, isA<SessionResumed>());
  });

  test('restart: the charger unplugged closes it at once', () {
    step(0, charging(minutes: 0));
    step(60, charging(minutes: 1));
    d.persist();
    final d2 = ChargeDetector(store);
    bus.set(idle(ac: false), at(90));
    final closed =
        (major(d2.update(bus.call, at(90))).single as SessionClosed).session;
    expect(closed.endReason, EndReasons.unplugged);
  });

  test('restart into a different charge closes the old and opens a new one',
      () {
    step(0, charging(minutes: 0));
    step(600, charging(minutes: 10));
    d.persist();
    final d2 = ChargeDetector(store);
    // 20 min later: charging, but the charger says this charge is 2 min old.
    bus.set(charging(minutes: 2), at(600 + 20 * 60));
    final e = major(d2.update(bus.call, at(600 + 20 * 60)));
    expect(e.map((e) => e.runtimeType), [SessionClosed, SessionOpened]);
    expect(store.sessions(SessionTypes.charge, sim: false), hasLength(2));
  });

  test('start-up closes sessions left open too long ago', () {
    step(0, charging(minutes: 0));
    d.persist();
    final d2 = ChargeDetector(store);
    final e = d2.start(at(3 * 3600));
    expect((e.single as SessionClosed).session.endReason, EndReasons.lost);
    expect(store.openSession(SessionTypes.charge, sim: false), isNull);
  });

  test('a restarted charger count replaces the open session', () {
    step(0, charging(minutes: 0));
    step(60, charging(minutes: 1));
    // Charger restarted a charge during a short gap (count back to 0).
    final e = step(30 * 60, charging(minutes: 0));
    expect(e.map((e) => e.runtimeType), [SessionClosed, SessionOpened]);
    expect((e.first as SessionClosed).session.endReason, EndReasons.replaced);
  });

  test('simulated data is kept apart and its count is ignored', () {
    bus.quality = SignalQuality.sim;
    step(0, charging(minutes: 400));
    expect(d.current!.sim, isTrue);
    expect(d.current!.startedAt, at(0),
        reason: 'script minutes are compressed');
    expect(store.openSession(SessionTypes.charge, sim: false), isNull);
  });
}
