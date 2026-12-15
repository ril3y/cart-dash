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

  group('a completed charge keeps its final SOC (Codex probes, 12-14)', () {
    // As the dash's estimate does when it takes an outcome: its SOC then,
    // stamped with the outcome's time.
    Map<String, Object?> outcome(String o, double soc) =>
        {Keys.batteryChargeOutcome: o, Keys.batteryChargeEndSocPct: soc};

    (SessionRecord, Map<String, double>) closeAfter(void Function() end) {
      put({Keys.batteryState: 'resting'}, 0);
      rec.tick(at(0));
      charge(1, 50);
      put({Keys.batterySocPct: 98.0}, 50);
      rec.tick(at(50));
      end();
      // On from the last tick end() made (a tick back in time is the
      // clock set back).
      for (var s = 71; s <= 100; s++) {
        rec.tick(at(s));
      }
      rec.flush();
      final closed = store.sessions(SessionTypes.charge, sim: false).first;
      expect(closed.isOpen, isFalse);
      expect(closed.endReason, EndReasons.complete);
      return (closed, store.metrics(closed.id!));
    }

    test('99 % and the end at the same time, then 100 % from the estimate', () {
      final (s, m) = closeAfter(() {
        put({Keys.batterySocPct: 99.0, Keys.batteryState: 'resting'}, 60);
        put(outcome('complete', 100), 60);
        rec.tick(at(60));
        put({Keys.batterySocPct: 100.0}, 60.3);
        rec.tick(at(60.3));
      });
      expect(s.endedAt, at(60));
      expect(m[ChargeMetrics.socEnd], 100);
    });

    test('99 % at 59 s, idle at 60 s, complete and 100 % at 65 s', () {
      final (s, m) = closeAfter(() {
        put({Keys.batterySocPct: 99.0}, 59);
        rec.tick(at(59));
        put({Keys.batteryState: 'resting'}, 60);
        rec.tick(at(60));
        put({...outcome('complete', 100), Keys.batterySocPct: 100.0}, 65);
        rec.tick(at(65));
      });
      expect(s.endedAt, at(60));
      expect(m[ChargeMetrics.socEnd], 100);
    });

    test('a drive away after the end is not the charge (stage, temp, SOC)', () {
      final (s, m) = closeAfter(() {
        put({Keys.batteryStage: 'finish', Keys.batteryTempC: 25.0}, 50);
        rec.tick(at(50));
        put({Keys.batteryTempC: 25.4, Keys.batterySocPct: 99.0}, 59);
        rec.tick(at(59));
        put({Keys.batteryState: 'resting', ...outcome('complete', 100)}, 60);
        rec.tick(at(60));
        put({
          Keys.batteryStage: 'idle',
          Keys.batterySocPct: 100.0,
          Keys.batteryTempC: 25.5,
        }, 65);
        rec.tick(at(65));
        put({Keys.batteryState: 'discharging', Keys.batterySocPct: 97.0}, 70);
        rec.tick(at(70));
      });
      expect(s.endedAt, at(60));
      expect(m[ChargeMetrics.socEnd], 100);
      expect(m[ChargeMetrics.tempCEnd], 25.4);
      expect(m[ChargeMetrics.tempCMax], 25.4);
      final staged = m.entries
          .where((e) => e.key.startsWith(ChargeMetrics.stagePrefix))
          .fold(0.0, (a, e) => a + e.value);
      expect(staged, closeTo(60, 1), reason: 'stages end at the end');
    });

    test("the next charge does not inherit the last one's final SOC", () {
      put({Keys.batteryState: 'resting'}, 0);
      rec.tick(at(0));
      charge(1, 50);
      put({Keys.batterySocPct: 93.0}, 59);
      rec.tick(at(59));
      put({Keys.batteryState: 'resting', ...outcome('complete', 93)}, 61);
      for (var s = 61; s <= 90; s++) {
        rec.tick(at(s));
      }
      // A new charge (past the resume gap) at 80 %, its outcome cleared;
      // it stops with none.
      put({Keys.batteryChargeOutcome: null, Keys.batterySocPct: 80.0}, 2000);
      charge(2000, 2050);
      put({Keys.batterySocPct: 84.0}, 2050);
      rec.tick(at(2050));
      put({Keys.batteryState: 'resting'}, 2060);
      for (var s = 2060; s <= 2080; s++) {
        rec.tick(at(s));
      }
      rec.flush();
      final all = store.sessions(SessionTypes.charge, sim: false);
      expect(all, hasLength(2));
      final [first, second] = [...all]..sort((a, b) => a.id!.compareTo(b.id!));
      expect(store.metrics(first.id!)[ChargeMetrics.socEnd], 93);
      expect(second.endReason, EndReasons.stopped);
      expect(store.metrics(second.id!)[ChargeMetrics.socEnd], 84);
    });

    test('an outcome first seen on the closing tick keeps its SOC', () {
      put({Keys.batteryState: 'resting'}, 0);
      rec.tick(at(0));
      put({Keys.batterySocPct: 88.0}, 1);
      charge(1, 50);
      put({Keys.batteryState: 'resting'}, 60);
      for (var s = 60; s <= 74; s++) {
        rec.tick(at(s));
      }
      // Published between ticks; the close (debounce over) comes on the
      // same tick that first sees it.
      put(outcome('complete', 93), 75);
      rec.tick(at(76));
      rec.flush();
      final closed = store.sessions(SessionTypes.charge, sim: false).first;
      expect(closed.isOpen, isFalse);
      expect(closed.endReason, EndReasons.complete);
      expect(store.metrics(closed.id!)[ChargeMetrics.socEnd], 93);
    });

    // Codex's SQLite probes (12-14, 21:58): 88 % at the start, idle at
    // 60 s, then complete with a final 93 %.
    SessionRecord probe(DateTime outcomeAt, DateTime closeTick,
        {bool tickWhileIdle = true}) {
      put({Keys.batteryState: 'resting'}, 0);
      rec.tick(at(0));
      put({Keys.batterySocPct: 88.0}, 1);
      charge(1, 50);
      put({Keys.batteryState: 'resting'}, 60);
      rec.tick(at(60));
      if (tickWhileIdle) {
        for (var s = 61; s <= 74; s++) {
          rec.tick(at(s));
        }
      }
      for (final e in outcome('complete', 93).entries) {
        w.put(e.key, e.value,
            quality: SignalQuality.live, source: 'charger.live', at: outcomeAt);
      }
      rec.tick(closeTick);
      rec.flush();
      final closed = store.latestSession(SessionTypes.charge, sim: false)!;
      expect(closed.isOpen, isFalse);
      expect(closed.endReason, EndReasons.complete);
      return closed;
    }

    test('an outcome at a fractional time keeps its SOC through storage', () {
      final s = probe(at(75).add(const Duration(microseconds: 417)), at(76));
      expect(store.metrics(s.id!)[ChargeMetrics.socEnd], 93);
    });

    test('a reloaded session recomputes the same final SOC', () {
      final s = probe(at(75), at(76));
      expect(store.metrics(s.id!)[ChargeMetrics.socEnd], 93);
      final again = store.latestSession(SessionTypes.charge, sim: false)!;
      expect(again.outcomeAt, at(75));
      expect(again.endSoc, 93);
      expect(rec.summarize(again)![ChargeMetrics.socEnd], 93);
      expect(store.metrics(s.id!)[ChargeMetrics.socEnd], 93);
    });

    test('an outcome long after the end (a late tick) keeps its SOC', () {
      final s = probe(at(105), at(106), tickWhileIdle: false);
      expect(store.metrics(s.id!)[ChargeMetrics.socEnd], 93);
    });

    test('a resumed charge: one history row, its new final SOC, stable', () {
      void putAt(Map<String, Object?> v, DateTime t,
          {SignalQuality q = SignalQuality.live}) {
        for (final e in v.entries) {
          w.put(e.key, e.value, quality: q, source: 'charger.live', at: t);
        }
      }

      void charging(int from, int to, int startedAt) {
        for (var s = from; s <= to; s++) {
          put({
            Keys.batteryState: 'charging',
            Keys.batteryPlugged: true,
            Keys.batteryCurrent: 10.0,
            Keys.batteryVoltage: 52.0,
            Keys.batteryChargeMinutes: (s - startedAt) ~/ 60,
          }, s);
          rec.tick(at(s));
        }
      }

      put({Keys.batteryState: 'resting'}, 0);
      rec.tick(at(0));
      put({Keys.batterySocPct: 85.0}, 1);
      charging(1, 59, 0);
      putAt({Keys.batteryState: 'resting', ...outcome('interrupted', 90)},
          at(60));
      for (var s = 60; s <= 80; s++) {
        rec.tick(at(s));
      }
      // The same charge (its counter at 2 min) again: reopened.
      charging(120, 179, 0);
      final reopened = store.latestSession(SessionTypes.charge, sim: false)!;
      expect(reopened.isOpen, isTrue);
      expect(reopened.endSoc, isNull, reason: 'cleared on reopen');
      putAt(
          {Keys.batteryState: 'resting', ...outcome('complete', 95)}, at(180));
      for (var s = 180; s <= 200; s++) {
        rec.tick(at(s));
      }
      rec.flush();
      final all = store.sessions(SessionTypes.charge, sim: false);
      expect(all, hasLength(1));
      final one = all.single;
      expect(one.endReason, EndReasons.complete);
      expect(one.endSoc, 95);
      expect(store.metrics(one.id!)[ChargeMetrics.socEnd], 95);
      expect(rec.summarize(store.session(one.id!)!)![ChargeMetrics.socEnd], 95);
    });

    test("a final SOC from the other origin (sim) is not a live charge's", () {
      put({Keys.batteryState: 'resting'}, 0);
      rec.tick(at(0));
      put({Keys.batterySocPct: 88.0}, 1);
      charge(1, 50);
      put({Keys.batteryState: 'resting'}, 60);
      for (var s = 60; s <= 74; s++) {
        rec.tick(at(s));
      }
      final t = at(75).add(const Duration(microseconds: 417));
      w.put(Keys.batteryChargeOutcome, 'complete',
          quality: SignalQuality.live, source: 'charger.live', at: t);
      w.put(Keys.batteryChargeEndSocPct, 93.0,
          quality: SignalQuality.sim, source: 'charger.sim', at: t);
      rec.tick(at(76));
      rec.flush();
      final closed = store.latestSession(SessionTypes.charge, sim: false)!;
      expect(closed.endReason, EndReasons.complete);
      expect(closed.endSoc, isNull);
      expect(store.metrics(closed.id!)[ChargeMetrics.socEnd], 88);
    });

    test('a charge a device ended below 100 % keeps its own final SOC', () {
      final (_, m) = closeAfter(() {
        put({Keys.batterySocPct: 93.0}, 59);
        rec.tick(at(59));
        put({Keys.batteryState: 'resting', ...outcome('complete', 93)}, 60);
        rec.tick(at(60));
        // A rest correction just after: not the charge's end.
        put({Keys.batterySocPct: 97.0}, 66);
        rec.tick(at(66));
      });
      expect(m[ChargeMetrics.socEnd], 93);
    });
  });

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
    expect(closed.endReason, EndReasons.stopped);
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
