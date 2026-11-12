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
        Keys.batteryState: 'charging',
        Keys.batteryPlugged: true,
        Keys.batteryStage: s < 60 ? 'bulk' : 'absorb',
        Keys.batteryVoltage: 50 + 0.01 * s,
        Keys.batteryCurrent: 10.0,
        Keys.batteryChargeAh: 10.0 * s / 3600,
        Keys.batteryChargeMinutes: s ~/ 60,
      }, s);
      rec.tick(at(s));
    }
  }

  test('records nothing while no session is open', () {
    put({Keys.batteryState: 'resting', Keys.batteryVoltage: 52.0}, 0);
    for (var s = 0; s < 20; s++) {
      rec.tick(at(s));
    }
    expect(store.counts().samples, 0);
  });

  test('records the curve every 2 s while charging, writes in batches', () {
    put({Keys.batteryState: 'resting'}, 0);
    rec.tick(at(0));
    charge(1, 120);
    rec.flush();
    final s = store.samples(
        [Keys.batteryVoltage, Keys.batteryCurrent, Keys.batteryStage],
        at(0),
        at(200));
    // Volts drift 0.02 V per 2 s (under the 0.1 V deadband): the pack's
    // 2 s heartbeat, for volts and the steady amps alike.
    expect(s[Keys.batteryVoltage]!.length, inInclusiveRange(59, 61));
    expect(s[Keys.batteryCurrent]!.length, inInclusiveRange(59, 61));
    // Stage: first value, the change at 60 s, then the 1 min heartbeat.
    expect([for (final p in s[Keys.batteryStage]!) p.text],
        ['bulk', 'absorb', 'absorb']);
    expect(changes.where((c) => c.samples.isNotEmpty).length, lessThan(30),
        reason: 'batched, not per sample');
  });

  test('a jump past the deadband is recorded at once', () {
    charge(0, 10);
    final before = store.samples(
        [Keys.batteryCurrent], at(0), at(100))[Keys.batteryCurrent]!.length;
    put({Keys.batteryCurrent: 2.0}, 11.5);
    rec.tick(at(11.5));
    rec.flush(at(11.5));
    final after = store
        .samples([Keys.batteryCurrent], at(0), at(100))[Keys.batteryCurrent]!;
    expect(after.length, before + 1);
    expect(after.last.value, 2.0);
  });

  test('a reading from just before the open is stamped at the start', () {
    put({
      Keys.batteryState: 'charging',
      Keys.batteryPlugged: true,
      Keys.batteryStage: 'bulk',
    }, 0.4);
    rec.tick(at(1));
    final s = rec.current(SessionTypes.charge)!;
    final stage = store.samples([Keys.batteryStage], s.startedAt, at(10));
    expect(stage[Keys.batteryStage]!.single.at, s.startedAt);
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
    put({Keys.batteryState: 'resting'}, 0);
    rec.tick(at(0));
    charge(1, 600);
    put({Keys.batteryState: 'resting', Keys.batteryPlugged: true}, 601);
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
    put({Keys.batteryState: 'charging', Keys.batteryCurrent: 10.0}, 1);
    r.tick(at(1));
    final n = mem.counts().samples;
    put({Keys.batteryCurrent: 3.0}, 3);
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
    put({Keys.batteryState: 'resting'}, 0);
    r1.tick(at(0));
    for (var s = 1; s <= 60; s++) {
      put({
        Keys.batteryState: 'charging',
        Keys.batteryPlugged: true,
        Keys.batteryVoltage: 55.0,
        Keys.batteryCurrent: 12.0,
        Keys.batteryChargeMinutes: s ~/ 60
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
      Keys.batteryState: 'charging',
      Keys.batteryPlugged: true,
      Keys.batteryVoltage: 55.1,
      Keys.batteryCurrent: 12.0,
      Keys.batteryChargeMinutes: 1
    }, 90);
    r2.tick(at(90));
    expect(r2.current(SessionTypes.charge)!.id, id);
    expect(file.sessions(SessionTypes.charge, sim: false), hasLength(1));
    r2.dispose();
  });
}
