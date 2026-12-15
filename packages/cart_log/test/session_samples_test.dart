import 'dart:io';

import 'package:cart_log/cart_log.dart';
import 'package:cart_log/sqlite.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';
import 'package:vehicle_bus/vehicle_bus.dart';

import 'fixtures/schema_v4.dart';

/// Step 2 of the pack identity work: a session reads the readings it
/// acquired, per run, not whatever falls in its wall-time range.
final t0 = DateTime.utc(2026, 12, 15, 9);
DateTime at(int s) => t0.add(Duration(seconds: s));

void main() {
  late Directory dir;
  late String path;
  late DateTime wall; // the dash clock the store sees
  late SqliteLogStore store;

  SqliteLogStore open() => SqliteLogStore.open(path, clock: () => wall);

  setUp(() {
    dir = Directory.systemTemp.createTempSync('session_samples');
    path = '${dir.path}/log.db';
    wall = t0;
    store = open();
  });
  tearDown(() {
    store.close();
    dir.deleteSync(recursive: true);
  });

  SessionRecord trip(int from, int to, {bool sim = false}) =>
      store.insertSession(SessionRecord(
          type: SessionTypes.trip,
          sim: sim,
          startedAt: at(from),
          lastSeenAt: at(to),
          endedAt: at(to),
          endReason: EndReasons.keyOff));

  /// [n] volts readings at [from].. one a second, owned by [s].
  void volts(SessionRecord s, int from, int n, double v) {
    for (var i = 0; i < n; i++) {
      wall = wall.add(const Duration(seconds: 1));
      store.addSamples([
        SampleRow(Keys.batteryVoltage, at(from + i),
            value: v, sessions: [s.id!])
      ]);
    }
  }

  List<double?> read(SessionRecord s) => [
        for (final p in store
            .sessionSamples(s, [Keys.batteryVoltage])[Keys.batteryVoltage])
          p.value
      ];

  test(
      'two sessions at the same wall times (the clock set back between) '
      'read only their own readings', () {
    final a = trip(0, 10);
    volts(a, 0, 10, 50);
    wall = wall.subtract(const Duration(hours: 1)); // a new segment
    final b = trip(0, 10);
    volts(b, 0, 10, 40);
    expect(read(a), List.filled(10, 50.0));
    expect(read(b), List.filled(10, 40.0));
  });

  test(
      'the same clock set back with no restart: a session spanning it '
      'reads both parts, and the next session none of them', () {
    final a = trip(100, 60);
    volts(a, 100, 5, 50); // 100..104
    wall = wall.subtract(const Duration(hours: 1));
    volts(a, 50, 5, 49); // after the jump: 50..54
    final b = trip(100, 104);
    volts(b, 100, 5, 30); // the same times as a's first part
    expect(read(a), [...List.filled(5, 50.0), ...List.filled(5, 49.0)],
        reason: 'run order: before the jump, then after');
    expect(read(b), List.filled(5, 30.0));
  });

  test(
      'two sessions in run A; the second resumed in run B with an '
      'overlapping clock reads both runs and not the first', () {
    final first = trip(0, 20);
    volts(first, 0, 20, 51);
    final second = trip(30, 100);
    volts(second, 30, 10, 50); // 30..39 in run A
    store.close();
    wall = wall.subtract(const Duration(minutes: 30)); // run B, clock behind
    store = open();
    volts(second, 5, 10, 48); // 5..14: inside the first's wall range
    expect(read(first), List.filled(20, 51.0));
    expect(read(second), [...List.filled(10, 50.0), ...List.filled(10, 48.0)]);
  });

  test('sim and live sessions at overlapping times stay apart', () {
    final live = trip(0, 10);
    volts(live, 0, 10, 50);
    final sim = trip(0, 10, sim: true);
    volts(sim, 0, 10, 47);
    expect(read(live), List.filled(10, 50.0));
    expect(read(sim), List.filled(10, 47.0));
  });

  test('readings of a session deleted meanwhile are still written', () {
    final short = trip(0, 5);
    store.deleteSession(short.id!);
    store.addSamples([
      SampleRow(Keys.batteryVoltage, at(1), value: 1, sessions: [short.id!])
    ]);
    expect(store.counts().samples, 1);
  });

  test('handles share one acquisition order; a failed write uses none of it',
      () {
    final other = open();
    addTearDown(other.close);
    final ctl = sqlite3.open(path);
    addTearDown(ctl.dispose);
    for (var i = 0; i < 4; i++) {
      (i.isEven ? store : other)
          .addSamples([SampleRow('x', at(i), value: i.toDouble())]);
    }
    ctl.execute('CREATE TRIGGER inject BEFORE INSERT ON samples '
        "BEGIN SELECT RAISE(ABORT, 'injected'); END");
    expect(() => store.addSamples([SampleRow('x', at(9), value: 9)]),
        throwsA(isA<SqliteException>()));
    ctl.execute('DROP TRIGGER inject');
    store.addSamples([SampleRow('x', at(5), value: 5)]);
    expect(
        ctl
            .select('SELECT seq FROM samples ORDER BY rowid')
            .map((r) => r['seq']),
        [1, 2, 3, 4, 5]);
  });

  test(
      'a migrated session resumed after the clock went back reads all '
      'of both parts, on one timeline whatever keys are read', () {
    // The old log: an open trip last seen at 1200 s, volts at 0, 600, 1200
    // and one speed reading.
    final old = store.insertSession(SessionRecord(
        type: SessionTypes.trip,
        sim: false,
        startedAt: at(0),
        lastSeenAt: at(1200)));
    store.addSamples([
      for (final s in [0, 600, 1200])
        SampleRow(Keys.batteryVoltage, at(s), value: 52),
      SampleRow(Keys.speedMph, at(600), value: 9),
    ]);
    store.close();
    final raw = sqlite3.open(path);
    downgradeToV4(raw);
    raw.dispose();
    store = open(); // migrates: the trip and its readings in segment 1
    // Resumed with the clock set back: readings at 300 and 900, closed at 900.
    final resumed = store.session(old.id!)!;
    expect(resumed.isOpen, isTrue);
    store.addSamples([
      for (final s in [300, 900])
        SampleRow(Keys.batteryVoltage, at(s), value: 49, sessions: [old.id!])
    ], acquiredAt: t0.subtract(const Duration(days: 1)));
    store.updateSession(resumed.copyWith(
        lastSeenAt: at(900), endedAt: at(900), endReason: EndReasons.keyOff));
    store.close();
    store = open();
    final closed = store.session(old.id!)!;
    expect(read(closed), [52, 52, 52, 49, 49]);
    final shifts = {
      for (final keys in [
        const <String>[],
        [Keys.batteryVoltage],
        [Keys.speedMph],
      ])
        store.sessionSamples(closed, keys).shift
    };
    expect(shifts, hasLength(1), reason: 'one timeline for any keys');
    expect(shifts.single, const Duration(minutes: 15, milliseconds: 1),
        reason: 'the resumed part follows the old one (1200 s), from 300 s');
  });

  test(
      'the recorder tags what it records: a summary reads its own trip '
      'when the clock went back between trips', () {
    final bus = VehicleBus();
    final put = bus.claimWriter();
    var now = t0;
    void set(double ksi, double odo, double v) {
      for (final e in {
        Keys.ctrlLink: 'connected',
        Keys.ctrlKsiVoltage: ksi,
        Keys.batteryVoltage: v,
        Keys.ctrlOdometerKm: odo,
        Keys.speedMph: ksi > 1 ? 10.0 : 0.0,
      }.entries) {
        put.put(e.key, e.value,
            quality: SignalQuality.live, source: 'excar.live', at: now);
      }
    }

    store.close();
    store = SqliteLogStore.open(path, clock: () => now);
    final recorder = Recorder(store,
        detectors: [TripDetector(store)], clock: () => now, log: (_) {});
    recorder.attach(bus);
    void drive(double volts, double odo) {
      set(0, odo, volts);
      recorder.tick(now);
      for (var i = 1; i <= 40; i++) {
        now = now.add(const Duration(seconds: 1));
        set(50, odo + i * 0.02, volts);
        recorder.tick(now);
      }
      for (var i = 0; i < 10; i++) {
        now = now.add(const Duration(seconds: 1));
        set(0, odo + 0.8, volts);
        recorder.tick(now);
      }
    }

    drive(50, 1000);
    now = t0; // the clock set back to the first trip's start
    drive(40, 1001);
    final trips = store.sessions(SessionTypes.trip, sim: false);
    expect(trips, hasLength(2));
    final byStart = {
      for (final t in trips)
        t.id!: store
            .sessionSamples(t, [Keys.batteryVoltage])[Keys.batteryVoltage]
            .map((p) => p.value)
            .toSet()
    };
    expect(
        byStart.values,
        containsAll([
          {50.0},
          {40.0}
        ]));
    recorder.dispose();
  });

  // ---- Review 2026-12-15 (Codex probes) ------------------------------------

  /// Both stores, with the same expectations.
  for (final kind in ['sqlite', 'memory']) {
    LogStore make() => kind == 'sqlite' ? store : MemoryLogStore();

    test(
        '$kind: rows tagged A, B, A in one segment: A reads only its own '
        'and the shared one; untagged and discarded rows belong to neither',
        () {
      final log = make();
      SessionRecord ins(bool sim) => log.insertSession(SessionRecord(
          type: SessionTypes.trip,
          sim: sim,
          startedAt: at(0),
          lastSeenAt: at(10),
          endedAt: at(10),
          endReason: EndReasons.keyOff));
      final a = ins(false), b = ins(true), gone = ins(false);
      log.deleteSession(gone.id!);
      var n = 0;
      void put(double v, List<int> owners) => log.addSamples(
          [SampleRow(Keys.batteryVoltage, at(n++), value: v, sessions: owners)],
          acquiredAt: at(n));
      put(50, [a.id!]);
      put(40, [b.id!]);
      // Untagged: in the file, a row no session owns. (A memory store reads
      // untagged rows by time: there they stand for fixture history; the
      // recorder tags every row it writes.)
      if (kind == 'sqlite') put(1, []);
      put(2, [gone.id!]);
      put(45, [a.id!, b.id!]);
      put(49, [a.id!]);
      List<double?> of(SessionRecord s) => [
            for (final p in log
                .sessionSamples(s, [Keys.batteryVoltage])[Keys.batteryVoltage])
              p.value
          ];
      expect(of(a), [50, 45, 49]);
      expect(of(b), [40, 45]);
    });

    test(
        '$kind: two runs at identical wall times add up, each once '
        '(trip Wh, charge Ah, durations)', () {
      final log = make();
      SessionRecord ins(String type) => log.insertSession(SessionRecord(
          type: type,
          sim: false,
          startedAt: at(0),
          lastSeenAt: at(1),
          endedAt: at(1),
          endReason: EndReasons.keyOff));
      final trip = ins(SessionTypes.trip);
      final charge = ins(SessionTypes.charge);
      // Each run: 50 V, 36 A for one second (0.5 Wh; 0.01 Ah).
      for (final (run, acquired) in [(1, at(100)), (2, at(50))]) {
        log.addSamples([
          for (final s in [0, 1]) ...[
            SampleRow(Keys.batteryVoltage, at(s),
                value: 50, sessions: [trip.id!, charge.id!]),
            SampleRow(Keys.batteryCurrent, at(s),
                value: -36, sessions: [trip.id!]),
            SampleRow(Keys.batteryCurrent, at(s),
                value: 36, sessions: [charge.id!]),
          ]
        ], acquiredAt: acquired);
        expect(run, isPositive);
      }
      const t = TripAnalyzer(), c = ChargeAnalyzer();
      final ts = log.sessionSamples(trip, t.inputs);
      final tm = t.summarize(ts.align(trip), ts.byKey);
      expect(tm[TripMetrics.whOut], closeTo(1.0, 0.01));
      expect(tm[TripMetrics.durationS], closeTo(2, 0.01));
      final cs = log.sessionSamples(charge, c.inputs);
      final cm = c.summarize(cs.align(charge), cs.byKey);
      expect(cm[ChargeMetrics.ahIntegrated], closeTo(0.02, 0.0005));
      expect(cm[ChargeMetrics.durationS], closeTo(2, 0.01));
      // The timeline never runs backwards.
      final volts = ts[Keys.batteryVoltage].map((p) => p.at).toList();
      for (var i = 1; i < volts.length; i++) {
        expect(volts[i].isBefore(volts[i - 1]), isFalse);
      }
    });

    for (final missing in [Keys.batteryCurrent, Keys.batteryVoltage]) {
      test(
          '$kind: a second run without ${missing.split('.').last} adds '
          'nothing: nothing held from the first run crosses', () {
        final log = make();
        SessionRecord ins(String type) => log.insertSession(SessionRecord(
            type: type,
            sim: false,
            startedAt: at(0),
            lastSeenAt: at(10),
            endedAt: at(10),
            endReason: EndReasons.keyOff));
        final trip = ins(SessionTypes.trip);
        final charge = ins(SessionTypes.charge);
        // Run 1: 50 V and 36 A for one second (0.5 Wh; 0.01 Ah).
        log.addSamples([
          for (final s in [0, 1]) ...[
            SampleRow(Keys.batteryVoltage, at(s),
                value: 50, sessions: [trip.id!, charge.id!]),
            SampleRow(Keys.batteryCurrent, at(s),
                value: -36, sessions: [trip.id!]),
            SampleRow(Keys.batteryCurrent, at(s),
                value: 36, sessions: [charge.id!]),
          ]
        ], acquiredAt: at(100));
        // Run 2, the clock set back: ten seconds of the other input only.
        log.addSamples([
          for (var s = 0; s <= 10; s++)
            if (missing == Keys.batteryCurrent)
              SampleRow(Keys.batteryVoltage, at(s),
                  value: 50, sessions: [trip.id!, charge.id!])
            else ...[
              SampleRow(Keys.batteryCurrent, at(s),
                  value: -36, sessions: [trip.id!]),
              SampleRow(Keys.batteryCurrent, at(s),
                  value: 36, sessions: [charge.id!]),
            ]
        ], acquiredAt: at(50));
        const t = TripAnalyzer(), c = ChargeAnalyzer();
        final ts = log.sessionSamples(trip, t.inputs);
        final tm = t.summarize(ts.align(trip), ts.byKey);
        expect(tm[TripMetrics.whOut], closeTo(0.5, 0.001));
        final cs = log.sessionSamples(charge, c.inputs);
        final cm = c.summarize(cs.align(charge), cs.byKey);
        expect(cm[ChargeMetrics.whIn], closeTo(0.5, 0.001));
        expect(
            cm[ChargeMetrics.ahIntegrated],
            missing == Keys.batteryCurrent
                ? closeTo(0.01, 0.0001)
                : closeTo(0.01 + 36 * 10 / 3600, 0.0001),
            reason: 'Ah needs only the current');
      });
    }
  }

  test(
      'a trip still moving when the clock goes back a day keeps every '
      'reading, both sides, in the order taken, before and after a reopen', () {
    final bus = VehicleBus();
    final put = bus.claimWriter();
    var now = t0;
    void set(double v, double odo) {
      for (final e in {
        Keys.ctrlLink: 'connected',
        Keys.ctrlKsiVoltage: v > 1 ? 50.0 : 0.0,
        Keys.batteryVoltage: v,
        Keys.ctrlOdometerKm: odo,
        Keys.speedMph: v > 1 ? 10.0 : 0.0,
      }.entries) {
        put.put(e.key, e.value,
            quality: SignalQuality.live, source: 'excar.live', at: now);
      }
    }

    store.close();
    store = SqliteLogStore.open(path, clock: () => now);
    final writer = LeasedLogStore(store);
    final recorder = Recorder(writer,
        detectors: [TripDetector(writer)], clock: () => now, log: (_) {});
    recorder.attach(bus);
    set(0, 1000);
    recorder.tick(now);
    for (var i = 1; i <= 30; i++) {
      now = t0.add(Duration(seconds: i));
      set(50, 1000 + i * 0.02);
      recorder.tick(now);
    }
    // Two more readings buffered, not yet flushed, then the jump.
    for (var i = 31; i <= 32; i++) {
      now = t0.add(Duration(seconds: i));
      set(50 - (i - 30) * 0.01, 1000 + i * 0.02);
      recorder.tick(now);
    }
    final back = t0.subtract(const Duration(days: 1));
    // A tick at once, before any device reports in the new era: the bus
    // still holds the old era's readings.
    now = back;
    recorder.tick(now);
    for (var i = 1; i <= 12; i++) {
      now = back.add(Duration(seconds: i));
      // Keys refresh on different ticks: volts every second, the rest
      // every other.
      // Rising 0.2 V a second: each reading moves past the deadband.
      if (i.isEven) {
        set(40 + i * 0.2, 1001 + i * 0.02);
      } else {
        put.put(Keys.batteryVoltage, 40 + i * 0.2,
            quality: SignalQuality.live, source: 'excar.live', at: now);
      }
      recorder.tick(now);
    }
    recorder.flush(now);
    final trip = store.openSession(SessionTypes.trip, sim: false)!;
    List<double?> volts() => [
          for (final p in store
              .sessionSamples(trip, [Keys.batteryVoltage])[Keys.batteryVoltage])
            p.value
        ];
    void check() {
      final v = volts();
      final firstForty = v.indexWhere((x) => x! < 45);
      expect(firstForty, isPositive, reason: 'post-jump readings kept');
      expect(v.sublist(0, firstForty).every((x) => x! > 49.9), isTrue);
      expect(v.sublist(firstForty).every((x) => x! < 45), isTrue,
          reason: 'in the order taken: all of before, then after');
      expect(v.sublist(firstForty),
          [for (var i = 1; i <= 12; i++) closeTo(40 + i * 0.2, 1e-9)],
          reason: 'every reading after the jump, in order');
      expect(v.sublist(0, firstForty), contains(closeTo(49.98, 1e-9)),
          reason: 'the batch buffered at the jump is kept');
      final series = store.sessionSamples(trip, [Keys.batteryVoltage]);
      expect(series.shift, greaterThan(const Duration(hours: 23)));
    }

    check();
    recorder.dispose();
    store.close();
    store = SqliteLogStore.open(path, clock: () => now);
    check();
  });
}
