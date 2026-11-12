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
  // back as the charger was finishing: first a resting pulse (the stored
  // session closes as complete), then the last charging pulse of the same
  // charge. One charge, one session.
  test('restart into a finishing charge: the last pulse reopens the session',
      () {
    step(0, charging(minutes: 0));
    step(600, charging(minutes: 10));
    d.persist();
    final id = d.current!.id;
    final d2 = ChargeDetector(store);
    bus.set(idle(), at(1200));
    final closed =
        (major(d2.update(bus.call, at(1200))).single as SessionClosed).session;
    expect(closed.endReason, EndReasons.complete);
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
    step(900, idle());
    step(920);
    expect(d.current, isNull);
    final e = step(1200, charging());
    expect(e.single, isA<SessionOpened>());
    expect(store.sessions(SessionTypes.charge, sim: false), hasLength(2));
  });

  test('closes on charge complete after the debounce, ended when first seen',
      () {
    step(0, idle());
    step(1, charging(minutes: 0));
    step(100, charging(minutes: 2));
    expect(step(200, idle()), isEmpty, reason: 'debounce');
    expect(step(210), isEmpty);
    final e = step(216);
    final closed = (e.single as SessionClosed).session;
    expect(closed.endedAt, at(200));
    expect(closed.endReason, EndReasons.complete);
    expect(d.current, isNull);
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
    final closed =
        (major(d2.update(bus.call, at(900))).single as SessionClosed).session;
    expect(closed.endedAt, at(600));
    expect(closed.endReason, EndReasons.complete);
    expect(d2.current, isNull);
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
