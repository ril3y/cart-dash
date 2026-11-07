// Paths the main detector and store tests do not reach: sim and real data
// taking turns, a restart into a session whose start was never known,
// trips resumed after the key went off, deleting sessions and the SQLite
// store's transactions.
import 'package:cart_log/cart_log.dart';
import 'package:cart_log/sqlite.dart';
import 'package:test/test.dart';
import 'package:vehicle_bus/vehicle_bus.dart';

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
          source: quality == SignalQuality.sim ? 'x.sim' : 'x.live');
    }
  }

  void staleAll() => values.updateAll((_, s) => s.toStale());
  Signal? call(String k) => values[k];
}

final t0 = DateTime(2026, 10, 26, 20);
DateTime at(int seconds) => t0.add(Duration(seconds: seconds));

List<SessionEvent> major(List<SessionEvent> e) => [
      for (final x in e)
        if (x is! SessionUpdated) x
    ];

Map<String, Object?> charging({num? minutes, bool ac = true, num soc = 40}) => {
      Keys.batteryState: 'charging',
      Keys.batteryPlugged: ac,
      Keys.batterySocPct: soc,
      Keys.batteryChargeMinutes: minutes,
    };

Map<String, Object?> keyOn({double odo = 1000}) => {
      Keys.ctrlLink: 'connected',
      Keys.ctrlKsiVoltage: 50.0,
      Keys.packVoltage: 50.0,
      Keys.ctrlOdometerKm: odo,
    };

void main() {
  group('ChargeDetector', () {
    late MemoryLogStore store;
    late ChargeDetector d;
    late FakeRead bus;

    setUp(() {
      store = MemoryLogStore();
      d = ChargeDetector(store);
      bus = FakeRead();
    });

    List<SessionEvent> step(int s, [Map<String, Object?>? v]) {
      if (v != null) bus.set(v, at(s));
      return major(d.update(bus.call, at(s)));
    }

    test(
        'real data then sim data: the real charge ends as lost, a sim one '
        'opens', () {
      step(0, charging(minutes: 0));
      final real = d.current!;
      expect(real.sim, isFalse);
      bus.quality = SignalQuality.sim;
      final e = step(10, charging());
      expect(e, hasLength(2));
      final closed = (e[0] as SessionClosed).session;
      expect(closed.id, real.id);
      expect(closed.endReason, EndReasons.lost);
      expect(closed.endedAt, at(0));
      expect((e[1] as SessionOpened).session.sim, isTrue);
      expect(store.openSession(SessionTypes.charge, sim: false), isNull);
    });

    test("the simulator's minutes-charging count never backdates", () {
      bus.quality = SignalQuality.sim;
      step(0, charging(minutes: 300));
      expect(d.current!.startedAt, at(0));
      expect(d.current!.startKnown, isFalse);
    });

    test(
        'restart: an open charge whose start was never known resumes when '
        'the count puts its start no later than recorded', () {
      // First seen mid-charge without a count: start unknown.
      step(0, charging());
      expect(d.current!.startKnown, isFalse);
      step(60, charging());
      d.persist();
      final id = d.current!.id;

      final d2 = ChargeDetector(store);
      expect(d2.start(at(120)), isEmpty);
      // The charger now says 30 min: implied start 28 min before first
      // seen, which an unknown start allows.
      bus.set(charging(minutes: 30), at(120));
      final e = major(d2.update(bus.call, at(120)));
      expect(e.single, isA<SessionResumed>());
      expect(d2.current!.id, id);
    });

    test(
        'restart: an unknown-start charge is not resumed when the count '
        'says it began after it was first seen', () {
      step(0, charging());
      step(60, charging());
      d.persist();
      final d2 = ChargeDetector(store);
      d2.start(at(1200));
      // 1 minute charging at t=1200: started at 1140, well after 0 + 5 min.
      bus.set(charging(minutes: 1), at(1200));
      final e = major(d2.update(bus.call, at(1200)));
      expect(e, hasLength(2));
      expect((e[0] as SessionClosed).session.endReason, EndReasons.lost);
      expect((e[0] as SessionClosed).session.endedAt, at(60));
      final opened = (e[1] as SessionOpened).session;
      expect(opened.startKnown, isTrue);
      expect(opened.startedAt, at(1140));
    });

    test('an end before the start is clamped to the start', () {
      // Backdated by the count to before it was last seen... then lost.
      step(100, charging(minutes: 1));
      expect(d.current!.startedAt, at(40));
      bus.staleAll();
      final e = step(100 + 301);
      final closed = (e.single as SessionClosed).session;
      expect(closed.endedAt!.isBefore(closed.startedAt), isFalse);
      expect(closed.duration, const Duration(seconds: 60));
    });
  });

  group('TripDetector', () {
    late MemoryLogStore store;
    late TripDetector d;
    late FakeRead bus;

    setUp(() {
      store = MemoryLogStore();
      d = TripDetector(store);
      bus = FakeRead();
    });

    List<SessionEvent> step(int s, [Map<String, Object?>? v]) {
      if (v != null) bus.set(v, at(s));
      return major(d.update(bus.call, at(s)));
    }

    test('real trip then sim data: the real one ends where last seen', () {
      step(0, keyOn(odo: 1000));
      step(30, keyOn(odo: 1000.6));
      expect(d.current!.sim, isFalse);
      bus.quality = SignalQuality.sim;
      final e = step(40, keyOn(odo: 5));
      final closed = e.whereType<SessionClosed>().single.session;
      expect(closed.sim, isFalse);
      expect(closed.endReason, EndReasons.lost);
      expect(closed.endedAt, at(30));
      expect(e.whereType<SessionOpened>().single.session.sim, isTrue);
    });
  });

  void storeContract(String name, LogStore Function() make) {
    group(name, () {
      late LogStore store;
      setUp(() => store = make());
      tearDown(() => store.close());

      SessionRecord add(int s) => store.insertSession(SessionRecord(
          type: SessionTypes.trip,
          sim: false,
          startedAt: at(s),
          lastSeenAt: at(s)));

      test('deleteSession takes the session and its metrics, nothing else', () {
        final a = add(0), b = add(100);
        store.putMetrics(a.id!, {'distance_m': 50}, version: 1);
        store.putMetrics(b.id!, {'distance_m': 900}, version: 1);
        store.deleteSession(a.id!);
        expect(store.session(a.id!), isNull);
        expect(store.metrics(a.id!), isEmpty);
        expect(store.session(b.id!), isNotNull);
        expect(store.metrics(b.id!), {'distance_m': 900});
        expect(store.latestSession(SessionTypes.trip, sim: false)!.id, b.id);
        expect([
          for (final s in store.sessions(SessionTypes.trip, sim: false)) s.id
        ], [
          b.id
        ]);
      });

      test('putMetrics replaces the previous set', () {
        final a = add(0);
        store.putMetrics(a.id!, {'x': 1, 'y': 2}, version: 1);
        store.putMetrics(a.id!, {'x': 3}, version: 2);
        expect(store.metrics(a.id!), {'x': 3});
      });

      test('addSamples with nothing is a no-op', () {
        store.addSamples(const []);
        expect(store.counts().samples, 0);
      });
    });
  }

  storeContract('MemoryLogStore', MemoryLogStore.new);
  storeContract('SqliteLogStore', SqliteLogStore.memory);

  group('SqliteLogStore only', () {
    test('metrics for a session that does not exist roll back', () {
      final s = SqliteLogStore.memory();
      addTearDown(s.close);
      final a = s.insertSession(SessionRecord(
          type: SessionTypes.charge,
          sim: false,
          startedAt: at(0),
          lastSeenAt: at(0)));
      s.putMetrics(a.id!, {'ah': 12}, version: 1);
      // Foreign keys are on: an unknown session fails and leaves the store
      // usable (the transaction is rolled back, not left open).
      expect(
          () => s.putMetrics(9999, {'ah': 1}, version: 1), throwsA(anything));
      expect(s.metrics(a.id!), {'ah': 12});
      s.putMetrics(a.id!, {'ah': 13}, version: 1);
      expect(s.metrics(a.id!), {'ah': 13});
    });

    test('non-finite metrics are not stored', () {
      final s = SqliteLogStore.memory();
      addTearDown(s.close);
      final a = s.insertSession(SessionRecord(
          type: SessionTypes.charge,
          sim: false,
          startedAt: at(0),
          lastSeenAt: at(0)));
      s.putMetrics(a.id!, {'ok': 1, 'nan': double.nan, 'inf': double.infinity},
          version: 1);
      expect(s.metrics(a.id!), {'ok': 1});
    });

    test('writes after close are ignored, not thrown', () {
      final s = SqliteLogStore.memory();
      final a = s.insertSession(SessionRecord(
          type: SessionTypes.charge,
          sim: false,
          startedAt: at(0),
          lastSeenAt: at(0)));
      s.close();
      // The recorder may still flush once while the app goes away.
      s.addSamples([SampleRow(Keys.batteryCurrent, at(1), value: 3)]);
      s.updateSession(a.copyWith(lastSeenAt: at(5)));
      s.deleteSession(a.id!);
      s.close();
    });
  });

  group('model', () {
    test('an open session lasts until last seen; a closed one until its end',
        () {
      final s = SessionRecord(
          type: SessionTypes.charge,
          sim: false,
          startedAt: at(0),
          lastSeenAt: at(90));
      expect(s.isOpen, isTrue);
      expect(s.duration, const Duration(seconds: 90));
      final c = s.copyWith(endedAt: at(60), endReason: EndReasons.complete);
      expect(c.isOpen, isFalse);
      expect(c.duration, const Duration(seconds: 60));
      final r = c.copyWith(reopen: true);
      expect(r.isOpen, isTrue);
      expect(r.endReason, isNull);
    });

    test('a sample row prints its value or text', () {
      expect(SampleRow(Keys.batteryCurrent, at(0), value: 3).toString(),
          contains('=3'));
      expect(SampleRow(Keys.batteryStage, at(0), text: 'bulk').toString(),
          contains('=bulk'));
    });
  });
}
