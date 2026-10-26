import 'package:cart_log/cart_log.dart';
import 'package:cart_log/sqlite.dart';
import 'package:test/test.dart';
import 'package:vehicle_bus/vehicle_bus.dart';

final t0 = DateTime(2026, 10, 26, 20);
DateTime at(num s) => t0.add(Duration(milliseconds: (s * 1000).round()));

void main() {
  late VehicleBus bus;
  late BusWriter w;
  late LogStore store;
  late Recorder rec;
  final changes = <RecorderChange>[];

  void put(Map<String, Object?> v, num s,
      {SignalQuality q = SignalQuality.live}) {
    for (final e in v.entries) {
      w.put(e.key, e.value, quality: q, source: 'charger.live', at: at(s));
    }
  }

  setUp(() {
    bus = VehicleBus();
    w = bus.claimWriter();
    store = SqliteLogStore.memory();
    rec = Recorder(store, clock: () => at(0));
    changes.clear();
    rec.changes.listen(changes.add);
    rec.attach(bus);
  });

  tearDown(() => rec.dispose());

  /// A charge at 50 V rising 0.01 V/s, 10 A, heartbeats every second.
  void charge(int from, int to) {
    for (var s = from; s <= to; s++) {
      put({
        Keys.chargerCharging: true,
        Keys.chargerAcPresent: true,
        Keys.chargerStage: s < 60 ? 'bulk' : 'absorb',
        Keys.chargerVolts: 50 + 0.01 * s,
        Keys.chargerAmps: 10.0,
        Keys.chargerAmpHours: 10.0 * s / 3600,
        Keys.chargerMinutesCharging: s ~/ 60,
      }, s);
      rec.tick(at(s));
    }
  }

  test('records nothing while no session is open', () {
    put({Keys.chargerCharging: false, Keys.chargerVolts: 52.0}, 0);
    for (var s = 0; s < 20; s++) {
      rec.tick(at(s));
    }
    expect(store.counts().samples, 0);
  });

  test('records the curve every 5 s while charging, writes in batches', () {
    put({Keys.chargerCharging: false}, 0);
    rec.tick(at(0));
    charge(1, 120);
    rec.flush();
    final s = store.samples(
        [Keys.chargerVolts, Keys.chargerAmps, Keys.chargerStage],
        at(0),
        at(200));
    // Volts drift 0.05 V per 5 s (under the 0.2 V deadband): every 5 s.
    expect(s[Keys.chargerVolts]!.length, inInclusiveRange(23, 25));
    expect(s[Keys.chargerAmps]!.length, inInclusiveRange(23, 25));
    // Stage: first value, the change at 60 s, then the 1 min heartbeat.
    expect([for (final p in s[Keys.chargerStage]!) p.text],
        ['bulk', 'absorb', 'absorb']);
    expect(changes.where((c) => c.samples.isNotEmpty).length, lessThan(30),
        reason: 'batched, not per sample');
  });

  test('a jump past the deadband is recorded at once', () {
    charge(0, 10);
    final before = store
        .samples([Keys.chargerAmps], at(0), at(100))[Keys.chargerAmps]!.length;
    put({Keys.chargerAmps: 2.0}, 11.5);
    rec.tick(at(11.5));
    rec.flush(at(11.5));
    final after =
        store.samples([Keys.chargerAmps], at(0), at(100))[Keys.chargerAmps]!;
    expect(after.length, before + 1);
    expect(after.last.value, 2.0);
  });

  test('a reading from just before the open is stamped at the start', () {
    put({
      Keys.chargerCharging: true,
      Keys.chargerAcPresent: true,
      Keys.chargerStage: 'bulk',
    }, 0.4);
    rec.tick(at(1));
    final s = rec.current(SessionTypes.charge)!;
    final stage = store.samples([Keys.chargerStage], s.startedAt, at(10));
    expect(stage[Keys.chargerStage]!.single.at, s.startedAt);
  });

  test('stale values are not recorded', () {
    charge(0, 5);
    final n = store.counts().samples;
    w.markStale(namespace: Namespace.charger);
    for (var s = 6; s < 30; s++) {
      rec.tick(at(s));
    }
    rec.flush();
    expect(store.counts().samples, n);
  });

  test('close stores the summary metrics', () {
    put({Keys.chargerCharging: false}, 0);
    rec.tick(at(0));
    charge(1, 600);
    put({Keys.chargerCharging: false, Keys.chargerAcPresent: true}, 601);
    for (var s = 601; s <= 620; s++) {
      rec.tick(at(s));
    }
    final closed = store.sessions(SessionTypes.charge, sim: false).single;
    expect(closed.endReason, EndReasons.complete);
    final m = store.metrics(closed.id!);
    expect(m[ChargeMetrics.ahIntegrated], closeTo(10 * 595 / 3600, 0.05));
    expect(m[ChargeMetrics.ahCharger], closeTo(10 * 600 / 3600, 0.05));
    expect(m[ChargeMetrics.peakA], 10);
    expect(m[ChargeMetrics.whIn], greaterThan(0));
    expect(m[ChargeMetrics.stageS('bulk')], closeTo(59, 5));
    expect(changes.expand((c) => c.events).whereType<SessionClosed>(),
        hasLength(1));
  });

  test('dispose flushes buffered samples and leaves the session open', () {
    final mem = MemoryLogStore();
    final r = Recorder(mem)..attach(bus);
    put({Keys.chargerCharging: true, Keys.chargerAmps: 10.0}, 1);
    r.tick(at(1));
    final n = mem.counts().samples;
    put({Keys.chargerAmps: 3.0}, 3);
    r.tick(at(3));
    expect(mem.counts().samples, n, reason: 'still buffered');
    r.dispose();
    expect(mem.counts().samples, n + 1);
    expect(mem.openSession(SessionTypes.charge, sim: false), isNotNull);
  });

  test('restart mid-charge resumes, no duplicate session', () {
    final file = SqliteLogStore.memory();
    final r1 = Recorder(file);
    r1.attach(bus);
    put({Keys.chargerCharging: false}, 0);
    r1.tick(at(0));
    for (var s = 1; s <= 60; s++) {
      put({
        Keys.chargerCharging: true,
        Keys.chargerAcPresent: true,
        Keys.chargerVolts: 55.0,
        Keys.chargerAmps: 12.0,
        Keys.chargerMinutesCharging: s ~/ 60
      }, s);
      r1.tick(at(s));
    }
    r1.detach();
    for (final d in r1.detectors) {
      d.persist();
    }
    final id = file.openSession(SessionTypes.charge, sim: false)!.id;
    // Second run on the same store.
    final r2 = Recorder(file, clock: () => at(90));
    r2.attach(bus);
    put({
      Keys.chargerCharging: true,
      Keys.chargerAcPresent: true,
      Keys.chargerVolts: 55.1,
      Keys.chargerAmps: 12.0,
      Keys.chargerMinutesCharging: 1
    }, 90);
    r2.tick(at(90));
    expect(r2.current(SessionTypes.charge)!.id, id);
    expect(file.sessions(SessionTypes.charge, sim: false), hasLength(1));
    r2.dispose();
  });
}
