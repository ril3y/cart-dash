import 'dart:io';

import 'package:cart_log/cart_log.dart';
import 'package:cart_log/sqlite.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';
import 'package:vehicle_bus/vehicle_bus.dart';

final t0 = DateTime.utc(2026, 12, 15, 9);

/// A stand-in setup: label (cosmetic), reserve (projection), capacity and
/// sign (calibration), charger (binding).
Map<String, Object?> setup(
        {String label = 'Cart',
        double reserve = 0.5,
        int capacity = 225,
        String sign = 'dischargePositive',
        String charger = 'lester'}) =>
    {
      'label': label,
      'reserve': reserve,
      'capacity': capacity,
      'sign': sign,
      'charger': charger,
    };

SetupEffect classify(SetupCommitKind kind, Map<String, Object?>? committed,
    Map<String, Object?> candidate) {
  if (committed == null) return const SetupEffect(changes: ['initial']);
  bool changed(String k) => committed[k] != candidate[k];
  final sign = changed('sign');
  return SetupEffect(
    changes: [
      for (final k in candidate.keys)
        if (changed(k)) k
    ],
    recalibrates: changed('capacity') || sign,
    rebinds: changed('charger'),
    reprojects: changed('reserve'),
    signChanged: sign,
    carry: {
      if (kind == SetupCommitKind.replacePack && !sign) 'whPerMile',
      if (kind == SetupCommitKind.edit &&
          changed('charger') &&
          !changed('capacity') &&
          !sign)
        'estimate',
    },
  );
}

SessionRecord session(String type, int startMin) => SessionRecord(
    type: type,
    sim: false,
    startedAt: t0.add(Duration(minutes: startMin)),
    lastSeenAt: t0.add(Duration(minutes: startMin + 5)));

void main() {
  late Directory dir;
  late String path;
  late SqliteLogStore store;
  var ops = 0;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('setup_commit');
    path = '${dir.path}/log.db';
    store = SqliteLogStore.open(path);
  });
  tearDown(() {
    store.close();
    dir.deleteSync(recursive: true);
  });

  SetupReceipt commit(Map<String, Object?> s,
      {SetupCommitKind? kind,
      int? base,
      String? op,
      Map<String, Object?>? calibration}) {
    final request = SetupRequest(
        opId: op ?? 'op${ops++}',
        kind: kind ??
            (store.committedSetup() == null
                ? SetupCommitKind.initialize
                : SetupCommitKind.edit),
        baseRev: base ?? store.committedSetup()?.rev ?? 0,
        setup: s,
        calibration: calibration);
    return store.commitSetup(request, classify);
  }

  group('receipts', () {
    test('the first commit records the setup the log ran with', () {
      final r = commit(setup(), calibration: {'chemistry': 'flooded'});
      expect(r.rev, 1);
      expect(r.epochSeq, 1, reason: 'no new epoch for the initial record');
      expect(store.currentPack().calibration, {'chemistry': 'flooded'});
      expect(store.committedSetup()!.setup, setup());
    });

    test('A, B, then A retried after a reopen returns A and keeps B', () {
      commit(setup());
      final a = commit(setup(label: 'A'), op: 'A');
      final b = commit(setup(label: 'B'), op: 'B');
      store.close();
      store = SqliteLogStore.open(path);
      final retry = store.commitSetup(
          SetupRequest(
              opId: 'A',
              kind: SetupCommitKind.edit,
              baseRev: a.rev - 1,
              setup: setup(label: 'A')),
          classify);
      expect(retry.replayed, isTrue);
      expect(retry.rev, a.rev);
      expect(store.committedSetup()!.rev, b.rev);
      expect(store.committedSetup()!.setup['label'], 'B');
    });

    test('an op id reused for another change or kind is refused', () {
      commit(setup());
      commit(setup(label: 'A'), op: 'A');
      expect(() => commit(setup(label: 'other'), op: 'A', base: 1),
          throwsA(isA<OpIdReused>()));
      expect(
          () => commit(setup(label: 'A'),
              op: 'A', base: 1, kind: SetupCommitKind.replacePack),
          throwsA(isA<OpIdReused>()));
    });

    test('two edits from the same base: the second is a conflict', () {
      commit(setup());
      commit(setup(label: 'first'), base: 1);
      expect(
          () => commit(setup(label: 'second'), base: 1),
          throwsA(isA<SetupConflict>()
              .having((e) => e.currentRev, 'currentRev', 2)));
      expect(store.committedSetup()!.setup['label'], 'first');
    });
  });

  group('what a change does', () {
    test('a cosmetic edit: no epoch, same projection, writers keep going', () {
      final first = commit(setup());
      final writer = LeasedLogStore(store);
      final r = commit(setup(label: 'Renamed'));
      expect(r.epochSeq, first.epochSeq);
      expect(r.projection, first.projection);
      expect(() => writer.insertSession(session(SessionTypes.trip, 0)),
          returnsNormally);
    });

    test('a reserve change: same epoch, new projection, old writers ended', () {
      final a = commit(setup());
      final writer = LeasedLogStore(store);
      writer.putPackState({'estimate': '62'});
      final b = commit(setup(reserve: 0.4));
      expect(b.epochSeq, a.epochSeq);
      expect(b.projection, isNot(a.projection));
      expect(() => writer.putPackState({'estimate': 'late, old reserve'}),
          throwsA(isA<StaleLease>()));
      expect(store.packState(), isEmpty, reason: 'nothing carried, no late');
      final c = commit(setup(reserve: 0.5));
      expect(c.projection, isNot(a.projection),
          reason: "reserve A→B→A: A's saves are not adopted again");
      expect(store.packState(), isEmpty);
    });

    test(
        'a recalibration: rev+1, same install, binding and history key; '
        'an open trip ends there', () {
      commit(setup());
      final trip = store.insertSession(session(SessionTypes.trip, 0));
      final r = commit(setup(capacity: 160), calibration: {'ratedAh': 160});
      final e = store.currentPack();
      expect(r.epochSeq, e.seq);
      expect((e.install, e.rev, e.binding, e.historyKey), (1, 1, 1, 'main'));
      expect(e.reason, PackEpochReason.calibrated);
      expect(e.calibration, {'ratedAh': 160});
      expect(store.session(trip.id!)!.endReason, EndReasons.setupChanged);
      expect(
          store.session(trip.id!)!.endedAt!.isAtSameMomentAs(trip.lastSeenAt),
          isTrue);
    });

    test(
        'an open charge blocks a change that starts an epoch; nothing '
        'is written', () {
      commit(setup());
      store.insertSession(session(SessionTypes.charge, 0));
      expect(() => commit(setup(capacity: 160)), throwsA(isA<SetupBlocked>()));
      expect(store.committedSetup()!.rev, 1);
      expect(store.packEpochs(), hasLength(1));
      // A cosmetic edit is fine meanwhile.
      expect(commit(setup(label: 'x')).rev, 2);
    });

    test(
        'a charger rebind: a new binding and key, same calibration; the '
        'estimate carried', () {
      final a = commit(setup());
      store.putPackState({'estimate': '62', 'whPerMile': '110'});
      final trip = store.insertSession(session(SessionTypes.trip, 0));
      final r = commit(setup(charger: 'other'));
      final e = store.currentPack();
      expect((e.install, e.rev, e.binding), (1, 0, 2));
      expect(e.historyKey, 'main#${e.seq}');
      expect(e.reason, PackEpochReason.chargerRebound);
      expect(r.projection, isNot(a.projection));
      expect(store.packState(), {'estimate': '62'});
      expect(store.session(trip.id!)!.isOpen, isTrue,
          reason: 'a rebind changes no calibration: the trip goes on');
    });

    test('a rebind with a chemistry fix: calibration wins, nothing carried',
        () {
      commit(setup());
      store.putPackState({'estimate': '62'});
      commit(setup(charger: 'other', capacity: 160));
      final e = store.currentPack();
      expect((e.rev, e.binding), (1, 2));
      expect(e.reason, PackEpochReason.calibrated);
      expect(store.packState(), isEmpty);
    });

    test(
        'a replacement is asked for: an identical pack is a new install; '
        'learned Wh/mi carried', () {
      commit(setup());
      store.putPackState({'estimate': '62', 'whPerMile': '110'});
      final r = commit(setup(), kind: SetupCommitKind.replacePack);
      final e = store.currentPack();
      expect((e.install, e.rev, e.binding), (2, 0, 2));
      expect(e.reason, PackEpochReason.replaced);
      expect(r.epochSeq, e.seq);
      expect(store.packState(), {'whPerMile': '110'});
      // The same settings as an edit change nothing.
      final same = commit(setup());
      expect(same.epochSeq, e.seq);
      expect(same.projection, r.projection);
    });

    test('a replacement that also fixes the sign carries nothing', () {
      commit(setup());
      store.putPackState({'whPerMile': '110'});
      commit(setup(sign: 'chargePositive'), kind: SetupCommitKind.replacePack);
      expect(store.packState(), isEmpty);
    });

    test('a carry survives later commits and a restart', () {
      commit(setup());
      store.putPackState({'whPerMile': '110'});
      commit(setup(), kind: SetupCommitKind.replacePack);
      commit(setup(label: 'cosmetic'));
      commit(setup(label: 'again'));
      store.close();
      store = SqliteLogStore.open(path);
      expect(store.packState(), {'whPerMile': '110'});
    });

    test('sessions record the epoch they were created in', () {
      commit(setup());
      final before = store.insertSession(session(SessionTypes.trip, 0));
      commit(setup(), kind: SetupCommitKind.replacePack);
      final after = store.insertSession(session(SessionTypes.trip, 10));
      expect(store.epochOfSession(before.id!).install, 1);
      expect(store.epochOfSession(after.id!).install, 2);
    });
  });

  group('leases', () {
    test('a stale writer writes nothing anywhere', () {
      commit(setup());
      final old = LeasedLogStore(store);
      final s = old.insertSession(session(SessionTypes.trip, 0));
      commit(setup(capacity: 160));
      final sessions = store.counts().sessions;
      final samples = store.counts().samples;
      for (final write in <void Function()>[
        () => old.insertSession(session(SessionTypes.trip, 20)),
        () => old.updateSession(s.copyWith(endReason: 'x')),
        () => old.addSamples([SampleRow('a', t0, value: 1)]),
        () => old.putMetrics(s.id!, {'m': 1}, version: 1),
        () => old.deleteSession(s.id!),
        () => old.putPackState({'estimate': '1'}),
        () => old.putCartState({'odometer': '1'}),
      ]) {
        expect(write, throwsA(isA<StaleLease>()));
      }
      expect(store.counts().sessions, sessions);
      expect(store.counts().samples, samples);
      expect(store.metrics(s.id!), isEmpty);
      expect(store.session(s.id!)!.endReason, EndReasons.setupChanged);
      expect(store.cartState(), isEmpty);
    });

    test('a newer lease ends the older one (a replaced recorder)', () {
      final first = LeasedLogStore(store);
      final second = LeasedLogStore(store);
      expect(() => first.addSamples([SampleRow('a', t0, value: 1)]),
          throwsA(isA<StaleLease>()));
      second.addSamples([SampleRow('a', t0, value: 1)]);
      expect(store.counts().samples, 1);
    });

    test('a recorder whose lease ended retires instead of retrying', () {
      commit(setup());
      final logs = <String>[];
      final writer = LeasedLogStore(store);
      final detector = _Writing(writer);
      final recorder = Recorder(writer,
          detectors: [detector], clock: () => t0, log: logs.add);
      recorder.attach(VehicleBus());
      recorder.tick(t0);
      expect(detector.writes, 1);
      commit(setup(capacity: 160));
      recorder.tick(t0.add(const Duration(seconds: 1)));
      expect(recorder.retired, isTrue);
      recorder.tick(t0.add(const Duration(seconds: 2)));
      expect(detector.calls, 2, reason: 'retired: no more ticks');
      expect(logs.where((l) => l.contains('retired')), hasLength(1));
      recorder.dispose();
    });

    test('a log in memory refuses to commit a setup', () {
      expect(
          () => MemoryLogStore().commitSetup(
              SetupRequest(
                  opId: 'x',
                  kind: SetupCommitKind.edit,
                  baseRev: 0,
                  setup: setup()),
              classify),
          throwsA(isA<SetupBlocked>()));
    });
  });

  group('review 2026-12-15 (Codex probes)', () {
    test('the first commit must be the initial record, and only once', () {
      expect(() => commit(setup(), kind: SetupCommitKind.edit),
          throwsA(isA<SetupBlocked>()));
      expect(() => commit(setup(), kind: SetupCommitKind.replacePack),
          throwsA(isA<SetupBlocked>()));
      commit(setup());
      expect(() => commit(setup(capacity: 1), kind: SetupCommitKind.initialize),
          throwsA(isA<SetupBlocked>()));
      // A first edit after it is a real edit: an epoch, and the charge check.
      store.insertSession(session(SessionTypes.charge, 0));
      expect(() => commit(setup(capacity: 160)), throwsA(isA<SetupBlocked>()));
    });

    test('a rolled-back signal id is never reused for another signal', () {
      commit(setup());
      final ctl = sqlite3.open(path);
      addTearDown(ctl.dispose);
      ctl.execute('CREATE TABLE fail_next(n INTEGER)');
      ctl.execute('INSERT INTO fail_next VALUES(1)');
      ctl.execute('''
        CREATE TRIGGER inject BEFORE INSERT ON samples
        WHEN (SELECT n FROM fail_next) > 0
        BEGIN SELECT RAISE(ABORT, 'injected'); END''');
      final writer = LeasedLogStore(store);
      expect(() => writer.addSamples([SampleRow('amps', t0, value: 1)]),
          throwsA(isA<SqliteException>()));
      ctl.execute('UPDATE fail_next SET n = 0');
      writer.addSamples([SampleRow('volts', t0, value: 50)]);
      writer.addSamples([SampleRow('amps', t0, value: 2)]);
      expect(
          ctl
              .select('SELECT g.key, s.value FROM samples s JOIN signals g '
                  'ON g.id = s.signal ORDER BY s.rowid')
              .map((r) => (r['key'], r['value'])),
          [('volts', 50.0), ('amps', 2.0)]);
    });

    test(
        'segments belong to one epoch and one set of writers, on every '
        'handle', () {
      commit(setup());
      final other = SqliteLogStore.open(path); // open before the cutover
      addTearDown(other.close);
      other.addSamples([SampleRow('a', t0, value: 1)]);
      store.addSamples([SampleRow('a', t0, value: 1)]);
      commit(setup(), kind: SetupCommitKind.replacePack);
      final writer = LeasedLogStore(store);
      final trip = writer.insertSession(session(SessionTypes.trip, 0));
      writer.addSamples([SampleRow('a', t0, value: 2)]);
      other.addSamples([SampleRow('a', t0, value: 3)]);
      final ctl = sqlite3.open(path);
      addTearDown(ctl.dispose);
      int epochOfSegment(Object? id) => ctl.select(
          'SELECT epoch_seq FROM segments WHERE id = ?',
          [id]).first['epoch_seq'] as int;
      final e2 = store.currentPack().seq;
      expect(
          epochOfSegment(ctl.select('SELECT segment FROM sessions WHERE id = ?',
              [trip.id]).first['segment']),
          e2);
      for (final r in ctl.select(
          'SELECT segment, value FROM samples WHERE value > 1 ORDER BY rowid')) {
        expect(epochOfSegment(r['segment']), e2,
            reason: 'sample ${r['value']}');
      }
    });

    // A real recorder and trip detector: key off, then 30 s of driving
    // with the voltage falling 0.01 V a second.
    late DateTime now;
    late VehicleBus bus;
    late BusWriter put;
    void set(Map<String, Object?> v) {
      for (final e in v.entries) {
        put.put(e.key, e.value,
            quality: SignalQuality.live, source: 'excar.live', at: now);
      }
    }

    Map<String, Object?> key(double ksi, double odo, double volts) => {
          Keys.ctrlLink: 'connected',
          Keys.ctrlKsiVoltage: ksi,
          Keys.batteryVoltage: volts,
          Keys.ctrlOdometerKm: odo,
          Keys.speedMph: ksi > 1 ? 10.0 : 0.0,
        };

    Recorder recorderOn(LogStore s) =>
        Recorder(s, detectors: [TripDetector(s)], clock: () => now, log: (_) {})
          ..attach(bus);

    (Recorder, SessionRecord) drive() {
      now = t0;
      bus = VehicleBus();
      put = bus.claimWriter();
      final recorder = recorderOn(LeasedLogStore(store));
      set(key(0, 1000, 51));
      recorder.tick(now);
      for (var i = 1; i <= 30; i++) {
        now = t0.add(Duration(seconds: i));
        set(key(50, 1000 + i * 0.02, 50 - i * 0.01));
        recorder.tick(now);
      }
      return (recorder, store.openSession(SessionTypes.trip, sim: false)!);
    }

    List<(int, double)> volts(Database ctl) => [
          for (final r in ctl.select(
              'SELECT s.t, s.value FROM samples s JOIN signals g ON '
              'g.id = s.signal WHERE g.key = ? ORDER BY s.t, s.rowid',
              [Keys.batteryVoltage]))
            (r['t'] as int, r['value'] as double)
        ];

    test(
        'a trip a commit closes keeps every reading, its last one included, '
        'and gets its summary; new data goes to the new epoch', () {
      commit(setup());
      final (recorder, trip) = drive();
      // The setup editor's step: flush, then commit, with no gap between.
      recorder.flushForCommit();
      final committedAt = now;
      commit(setup(capacity: 160), calibration: {'ratedAh': 160});
      final closed = store.session(trip.id!)!;
      expect(closed.endReason, EndReasons.setupChanged);
      expect(closed.endedAt!.isAtSameMomentAs(committedAt), isTrue,
          reason: 'ends at the last moment recorded');
      final ctl = sqlite3.open(path);
      addTearDown(ctl.dispose);
      final last = volts(ctl).last;
      expect(last.$1, committedAt.millisecondsSinceEpoch,
          reason: 'the reading the sampler held at second 30');
      expect(last.$2, closeTo(49.70, 1e-9));
      // The old recorder is done; a new one finishes the trip.
      now = now.add(const Duration(seconds: 1));
      set(key(50, 1000.7, 49.6));
      recorder.tick(now);
      recorder.flush(now);
      expect(recorder.retired, isTrue);
      recorder.dispose();
      final next = recorderOn(LeasedLogStore(store));
      expect(store.metrics(trip.id!), isNotEmpty, reason: 'summarized');
      expect(store.pendingSummaries(), isEmpty);
      store.close();
      store = SqliteLogStore.open(path);
      expect(store.metrics(trip.id!), isNotEmpty, reason: 'kept on restart');
      expect(
          ctl.select(
              'SELECT COUNT(*) AS n FROM samples s JOIN segments g ON '
              'g.id = s.segment WHERE g.epoch_seq = 1 AND s.t > ?',
              [committedAt.millisecondsSinceEpoch]).first['n'],
          0,
          reason: 'nothing after the cutover is filed under the old epoch');
      next.dispose();
    });

    test(
        'a failed pre-commit flush throws, keeps every reading, and the '
        'change is not made; the retry writes each reading once', () {
      commit(setup());
      final (recorder, trip) = drive();
      final ctl = sqlite3.open(path);
      addTearDown(ctl.dispose);
      final before = volts(ctl);
      ctl.execute('CREATE TRIGGER inject BEFORE INSERT ON samples '
          "BEGIN SELECT RAISE(ABORT, 'injected'); END");
      expect(recorder.flushForCommit, throwsA(isA<SqliteException>()));
      expect(volts(ctl), before, reason: 'nothing half-written');
      // The editor does not commit after a throw: the trip and epoch stay.
      expect(store.session(trip.id!)!.isOpen, isTrue);
      expect(store.packEpochs(), hasLength(1));
      expect(recorder.retired, isFalse);
      ctl.execute('DROP TRIGGER inject');
      recorder.flushForCommit();
      final after = volts(ctl);
      expect(after.map((r) => r.$1).toSet(), hasLength(after.length),
          reason: 'no reading twice');
      expect(after.length, greaterThan(before.length));
      expect(after.last.$1, now.millisecondsSinceEpoch);
      expect(after.last.$2, closeTo(49.70, 1e-9));
      commit(setup(capacity: 160));
      expect(store.session(trip.id!)!.endReason, EndReasons.setupChanged);
      recorder.dispose();
    });

    test(
        'the closed trip is summarized however many later sessions there '
        'are', () {
      commit(setup());
      final (recorder, trip) = drive();
      recorder.flushForCommit();
      commit(setup(capacity: 160));
      recorder.dispose();
      expect(store.pendingSummaries(), [trip.id]);
      // 25 later trips (a clock set back, say), already summarized.
      for (var i = 0; i < 25; i++) {
        final s = store.insertSession(SessionRecord(
            type: SessionTypes.trip,
            sim: false,
            startedAt: now.add(Duration(hours: i + 1)),
            lastSeenAt: now.add(Duration(hours: i + 1, minutes: 5)),
            endedAt: now.add(Duration(hours: i + 1, minutes: 5)),
            endReason: EndReasons.keyOff));
        store.putMetrics(s.id!, {'m': 1}, version: 1);
      }
      store.close();
      store = SqliteLogStore.open(path);
      final next = recorderOn(LeasedLogStore(store));
      expect(store.metrics(trip.id!), isNotEmpty);
      expect(store.pendingSummaries(), isEmpty);
      next.dispose();
    });
  });

  test('a restored snapshot brings its own saved state', () {
    commit(setup());
    store.putPackState({'estimate': '62'});
    store.putCartState({'odometer': '1000'});
    store.close();
    File(path).copySync('$path.snapshot');
    store = SqliteLogStore.open(path);
    store.putPackState({'estimate': '40'});
    store.putCartState({'odometer': '1012'});
    store.close();
    for (final side in ['-wal', '-shm']) {
      final f = File('$path$side');
      if (f.existsSync()) f.deleteSync();
    }
    File('$path.snapshot').copySync(path);
    store = SqliteLogStore.open(path);
    expect(store.packState(), {'estimate': '62'});
    expect(store.cartState(), {'odometer': '1000'});
  });
}

/// Writes a session on every update.
class _Writing implements SessionDetector {
  _Writing(this.store);
  final LogStore store;
  int calls = 0, writes = 0;

  @override
  String get type => SessionTypes.trip;
  @override
  List<String> get signals => const [];
  @override
  SessionRecord? get current => null;
  @override
  List<SessionEvent> start(DateTime now) => const [];
  @override
  List<SessionEvent> update(BusRead read, DateTime now) {
    calls++;
    store.insertSession(session(SessionTypes.trip, calls));
    writes++;
    return const [];
  }

  @override
  void persist() {}
}
