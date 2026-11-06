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
          source: quality == SignalQuality.sim ? 'excar.sim' : 'excar.live');
    }
  }

  void staleAll() => values.updateAll((_, s) => s.toStale());
  Signal? call(String k) => values[k];
}

final t0 = DateTime(2026, 10, 26, 9);
DateTime at(int seconds) => t0.add(Duration(seconds: seconds));

/// Key on, connected, at [odo] km (and optionally a position).
Map<String, Object?> on(
        {double odo = 1000, double ksi = 50, double? lat, double? lon}) =>
    {
      Keys.ctrlLink: 'connected',
      Keys.ctrlKsiVoltage: ksi,
      Keys.batteryVoltage: 50.0,
      Keys.batterySocPct: 80.0,
      Keys.ctrlOdometerKm: odo,
      if (lat != null) Keys.gpsFix: true,
      if (lat != null) Keys.gpsLat: lat,
      if (lon != null) Keys.gpsLon: lon,
    };

void main() {
  late MemoryLogStore store;
  late TripDetector d;
  late FakeRead bus;

  setUp(() {
    store = MemoryLogStore();
    d = TripDetector(store);
    bus = FakeRead();
  });

  List<SessionEvent> major(List<SessionEvent> e) => [
        for (final x in e)
          if (x is! SessionUpdated) x
      ];

  List<SessionEvent> step(int s, [Map<String, Object?>? v]) {
    if (v != null) bus.set(v, at(s));
    return major(d.update(bus.call, at(s)));
  }

  List<SessionRecord> trips({bool sim = false}) =>
      store.sessions(SessionTypes.trip, sim: sim);

  group('key state', () {
    test('KSI decides while the controller is connected', () {
      bus.set(on(ksi: 50), at(0));
      expect(KeyState.of(bus.call).on, isTrue);
      bus.set(on(ksi: 0.3), at(1));
      expect(KeyState.of(bus.call).on, isFalse);
    });

    test('without KSI, fresh controller data means on', () {
      bus.set({Keys.ctrlLink: 'connected', Keys.speedMph: 0.0}, at(0));
      expect(KeyState.of(bus.call).why, 'link');
      expect(KeyState.of(bus.call).on, isTrue);
    });

    test('link lost is unknown; ACC answers when the controller cannot', () {
      bus.set({Keys.ctrlLink: 'lost'}, at(0));
      expect(KeyState.of(bus.call).on, isNull);
      bus.set({Keys.bodyAcc: false}, at(0));
      expect(KeyState.of(bus.call).on, isFalse);
      expect(KeyState.of(bus.call).why, 'acc');
    });

    test('plugged into the charger is off, whatever the controller says', () {
      bus.set({...on(), Keys.batteryPlugged: true}, at(0));
      expect(KeyState.of(bus.call).on, isFalse);
    });
  });

  test('opens at key on, recorded from the start', () {
    expect(step(0, {...on(ksi: 0)}), isEmpty);
    final e = step(10, on());
    expect(e.single, isA<SessionOpened>());
    final s = d.current!;
    expect(s.type, SessionTypes.trip);
    expect(s.startedAt, at(10));
    expect(s.startKnown, isTrue, reason: 'key off was seen first');
    expect(s.startSoc, 80);
    expect(d.kept, isFalse);
  });

  test("the start SOC is the dash's estimate, the BDI only without it", () {
    step(0, {...on(ksi: 0)});
    step(10, {...on(), Keys.batterySocPct: 62.4});
    expect(d.current!.startSoc, 62.4);
    expect(d.signals, contains(Keys.batterySocPct));
  });

  test('kept once the odometer has gone 500 yd; ends at key off', () {
    step(0, on(odo: 1000));
    step(60, on(odo: 1000.3));
    expect(d.kept, isFalse);
    step(120, on(odo: 1000.5));
    expect(d.distanceM, closeTo(500, 1e-6));
    expect(d.kept, isTrue);
    // Parked with the key on: still the same trip.
    step(900, on(odo: 1000.5));
    expect(d.current, isNotNull);
    expect(step(1000, on(odo: 1000.5, ksi: 0)), isEmpty, reason: 'debounce');
    final e = step(1006);
    final closed = (e.single as SessionClosed).session;
    expect(closed.endedAt, at(1000));
    expect(closed.endReason, EndReasons.keyOff);
    expect(trips(), hasLength(1));
  });

  test('shorter than 500 yd: discarded at key off', () {
    step(0, on(odo: 1000));
    step(60, on(odo: 1000.4));
    step(70, on(odo: 1000.4, ksi: 0));
    final e = step(80);
    expect(e.single, isA<SessionDiscarded>());
    expect(trips(), isEmpty);
    expect(d.current, isNull);
  });

  test("the threshold is the owner's setting", () {
    d.keepMeters = 300;
    step(0, on(odo: 1000));
    step(60, on(odo: 1000.4));
    expect(d.kept, isTrue);
  });

  test('no odometer: distance from GPS', () {
    bus.set({
      Keys.ctrlLink: 'connected',
      Keys.ctrlKsiVoltage: 50.0,
      Keys.gpsFix: true,
      Keys.gpsLat: 40.0,
      Keys.gpsLon: -75.0,
    }, at(0));
    d.update(bus.call, at(0));
    // About 111 m of latitude per 0.001°: five steps, ~556 m.
    for (var i = 1; i <= 5; i++) {
      bus.set({
        Keys.ctrlKsiVoltage: 50.0,
        Keys.gpsLat: 40.0 + 0.001 * i,
        Keys.gpsLon: -75.0
      }, at(i * 20));
      d.update(bus.call, at(i * 20));
    }
    expect(d.distanceSource, 2);
    expect(d.distanceM, closeTo(556, 2));
    expect(d.kept, isTrue);
  });

  test('link blip: held, then continued; no second trip', () {
    step(0, on(odo: 1000));
    step(30, on(odo: 1000.6));
    bus.set({Keys.ctrlLink: 'lost'}, at(31));
    bus.staleAll();
    expect(step(90), isEmpty, reason: 'held, not ended');
    expect(d.current, isNotNull);
    expect(step(120, on(odo: 1000.7)), isEmpty);
    expect(trips(), hasLength(1));
    expect(d.distanceM, closeTo(700, 1e-6));
  });

  test('link gone past the resume gap: ends where it was last seen', () {
    step(0, on(odo: 1000));
    step(30, on(odo: 1000.6));
    bus.set({Keys.ctrlLink: 'lost'}, at(31));
    bus.staleAll();
    final e = step(30 + 121);
    final closed = (e.single as SessionClosed).session;
    expect(closed.endReason, EndReasons.lost);
    expect(closed.endedAt, at(30));
    // The key comes back on later: a new trip.
    expect(step(400, on(odo: 1000.6)).single, isA<SessionOpened>());
  });

  test('restart mid-trip resumes it with its distance so far', () {
    step(0, on(odo: 1000));
    // What the recorder stored meanwhile.
    store.addSamples([
      SampleRow(Keys.ctrlOdometerKm, at(0), value: 1000),
      SampleRow(Keys.ctrlOdometerKm, at(50), value: 1000.3),
    ]);
    step(60, on(odo: 1000.3));
    d.persist();
    final id = d.current!.id;
    final d2 = TripDetector(store);
    expect(d2.start(at(90)), isEmpty);
    bus.set(on(odo: 1000.3), at(100));
    final e = major(d2.update(bus.call, at(100)));
    expect(e.single, isA<SessionResumed>());
    expect(d2.current!.id, id);
    expect(d2.distanceM, closeTo(300, 1e-6));
    bus.set(on(odo: 1000.5), at(130));
    d2.update(bus.call, at(130));
    expect(d2.kept, isTrue);
    expect(trips(), hasLength(1));
  });

  test('restart long after: the stored trip ends at last seen (or goes)', () {
    step(0, on(odo: 1000));
    store.addSamples([
      SampleRow(Keys.ctrlOdometerKm, at(0), value: 1000),
      SampleRow(Keys.ctrlOdometerKm, at(50), value: 1000.6),
    ]);
    step(60, on(odo: 1000.6));
    d.persist();
    final d2 = TripDetector(store);
    final e = d2.start(at(3600));
    final closed = (e.single as SessionClosed).session;
    expect(closed.endedAt, at(60));
    expect(closed.endReason, EndReasons.lost);
    expect(store.openSession(SessionTypes.trip, sim: false), isNull);
  });

  test(
      'restart, then the key is off: a kept trip ends at last seen, '
      'with its stored distance (not discarded)', () {
    step(0, on(odo: 1000));
    store.addSamples([
      SampleRow(Keys.ctrlOdometerKm, at(0), value: 1000),
      SampleRow(Keys.ctrlOdometerKm, at(50), value: 1000.6),
    ]);
    step(60, on(odo: 1000.6));
    d.persist();
    final id = d.current!.id;
    final d2 = TripDetector(store);
    expect(d2.start(at(70)), isEmpty, reason: 'recent: may still resume');
    bus.set(on(odo: 1000.6, ksi: 0.2), at(80));
    final e = major(d2.update(bus.call, at(80)));
    final closed = (e.single as SessionClosed).session;
    expect(closed.id, id);
    expect(closed.endedAt, at(60));
    expect(closed.endReason, EndReasons.lost);
    expect(trips().single.id, id);
  });

  test('restart long after a short trip discards it', () {
    step(0, on(odo: 1000));
    step(60, on(odo: 1000));
    d.persist();
    final e = TripDetector(store).start(at(3600));
    expect(e.single, isA<SessionDiscarded>());
    expect(trips(), isEmpty);
  });

  test('simulated trips are kept apart', () {
    bus.quality = SignalQuality.sim;
    step(0, on());
    expect(d.current!.sim, isTrue);
    expect(store.openSession(SessionTypes.trip, sim: false), isNull);
    expect(store.openSession(SessionTypes.trip, sim: true), isNotNull);
  });

  test('the recorder samples trip signals and stores the summary', () {
    final r = Recorder(store,
        detectors: [d], analyzers: const [TripAnalyzer()], clock: () => t0);
    final vb = VehicleBus();
    final w = vb.claimWriter();
    void put(int s, Map<String, Object?> v) {
      for (final e in v.entries) {
        w.publish(Signal(
            key: e.key,
            value: e.value,
            quality: SignalQuality.live,
            timestamp: at(s),
            source: 'excar.live'));
      }
    }

    r.attach(vb);
    for (var s = 0; s <= 120; s++) {
      put(s, {
        ...on(odo: 1000 + (s ~/ 20) * 0.1),
        Keys.speedMph: 12.0,
        Keys.batteryCurrent: s.isEven ? -60.0 : -20.0,
      });
      r.tick(at(s));
    }
    put(121, on(odo: 1000.6, ksi: 0));
    r.tick(at(121));
    r.tick(at(127));
    final trip = trips().single;
    expect(trip.endedAt, at(121));
    final m = store.metrics(trip.id!);
    expect(m[TripMetrics.distanceM], closeTo(600, 1e-6));
    expect(m[TripMetrics.whOut], greaterThan(0));
    expect(m[TripMetrics.peakA], 60);
    r.dispose();
  });
}
