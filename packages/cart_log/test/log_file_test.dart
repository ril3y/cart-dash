import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:cart_log/cart_log.dart';
import 'package:cart_log/sqlite.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import 'fixtures/schema_v4.dart';

final t0 = DateTime.utc(2026, 12, 15, 9);

SessionRecord charge(int startMin, int endMin) => SessionRecord(
    type: SessionTypes.charge,
    sim: false,
    startedAt: t0.add(Duration(minutes: startMin)),
    lastSeenAt: t0.add(Duration(minutes: endMin)));

/// The file's exact bytes, to show it was not written.
String sha(String path) => base64Encode(File(path).readAsBytesSync());

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('cart_log_file'));
  tearDown(() => dir.deleteSync(recursive: true));
  String at(String name) => '${dir.path}/$name';

  /// A legacy (v4) log with one charge closed on a claimed outcome.
  void legacyLog() {
    final s = SqliteLogStore.open(at(legacyLogFile));
    final a = s.insertSession(charge(0, 20));
    s.closeWithOutcome(
        a.copyWith(
            endedAt: t0.add(const Duration(minutes: 20)),
            endReason: EndReasons.complete),
        t0.add(const Duration(minutes: 20, microseconds: 417)),
        endSoc: 93);
    s.close();
    final db = sqlite3.open(at(legacyLogFile));
    downgradeToV4(db);
    db.dispose();
  }

  group('first start', () {
    test('no legacy log: a fresh log in its own file', () {
      final opened = openCartLog(dir.path);
      addTearDown(opened.store.close);
      expect(opened.origin, LogOrigin.fresh);
      expect(opened.note, isNull);
      expect(opened.store.origin, 'fresh');
      expect(opened.store.currentPack().seq, 1);
      expect(File(at(legacyLogFile)).existsSync(), isFalse);
      expect(File(at('$cartLogFile.staging')).existsSync(), isFalse);
    });

    test(
        'a legacy log is copied (its committed WAL included), never written; '
        'its claims stay claimed', () {
      legacyLog();
      // An older build still has the file open, with a committed session
      // only in its WAL.
      final writer = sqlite3.open(at(legacyLogFile));
      addTearDown(writer.dispose);
      writer.execute('PRAGMA journal_mode=WAL');
      writer.execute('PRAGMA wal_autocheckpoint=0');
      writer.execute(
          'INSERT INTO sessions(type, sim, started_at, start_known, '
          "last_seen_at) VALUES('charge', 0, ?, 0, ?)",
          [
            t0.add(const Duration(hours: 1)).millisecondsSinceEpoch,
            t0.add(const Duration(hours: 2)).millisecondsSinceEpoch
          ]);
      expect(File(at('$legacyLogFile-wal')).lengthSync(), greaterThan(0));
      final before = (sha(at(legacyLogFile)), sha(at('$legacyLogFile-wal')));

      final opened = openCartLog(dir.path);
      addTearDown(opened.store.close);
      expect(opened.origin, LogOrigin.migrated);
      final store = opened.store;
      expect(store.origin, 'migrated');
      final sessions = store.sessions(SessionTypes.charge, sim: false);
      expect(sessions, hasLength(2), reason: 'the WAL-only row came too');
      for (final s in sessions) {
        expect(store.epochOfSession(s.id!).seq, 1);
      }
      expect((sha(at(legacyLogFile)), sha(at('$legacyLogFile-wal'))), before,
          reason: 'the old file is read, never written');
      // The migrated claim still owns its outcome.
      final next = store.insertSession(charge(30, 40));
      final replay = store.closeWithOutcome(
          next.copyWith(
              endedAt: t0.add(const Duration(minutes: 40)),
              endReason: EndReasons.complete),
          t0.add(const Duration(minutes: 20, microseconds: 417)));
      expect(replay.endReason, EndReasons.stopped);
    });

    test('a later start opens the published log and does not copy again', () {
      legacyLog();
      var opened = openCartLog(dir.path);
      opened.store.insertSession(charge(50, 60));
      opened.store.close();
      opened = openCartLog(dir.path);
      addTearDown(opened.store.close);
      expect(opened.origin, LogOrigin.existing);
      expect(
          opened.store.sessions(SessionTypes.charge, sim: false), hasLength(2));
    });

    test('a staging file left by a crash is discarded and redone', () {
      legacyLog();
      File(at('$cartLogFile.staging')).writeAsStringSync('half a copy');
      File(at('$cartLogFile.staging-journal')).writeAsStringSync('junk');
      final opened = openCartLog(dir.path);
      addTearDown(opened.store.close);
      expect(opened.origin, LogOrigin.migrated);
      expect(
          opened.store.sessions(SessionTypes.charge, sim: false), hasLength(1));
      expect(File(at('$cartLogFile.staging')).existsSync(), isFalse);
      expect(File(at('$cartLogFile.staging-journal')).existsSync(), isFalse);
    });

    test('a failed migration publishes nothing and leaves no staging', () {
      // Claims to be v4 but has none of its tables.
      final db = sqlite3.open(at(legacyLogFile));
      db.execute('CREATE TABLE unrelated(x)');
      db.userVersion = 4;
      db.dispose();
      expect(() => openCartLog(dir.path), throwsA(isA<SqliteException>()));
      expect(File(at(cartLogFile)).existsSync(), isFalse);
      expect(File(at('$cartLogFile.staging')).existsSync(), isFalse);
    });

    test('a legacy file of an unknown schema is not imported', () {
      final db = sqlite3.open(at(legacyLogFile));
      db.execute('CREATE TABLE sessions(x)');
      db.userVersion = 9;
      db.dispose();
      final opened = openCartLog(dir.path);
      addTearDown(opened.store.close);
      expect(opened.origin, LogOrigin.fresh);
      expect(opened.note, contains('schema 9'));
    });

    test('an unreadable legacy file is not imported', () {
      File(at(legacyLogFile)).writeAsStringSync('not a database at all ' * 50);
      final opened = openCartLog(dir.path);
      addTearDown(opened.store.close);
      expect(opened.origin, LogOrigin.fresh);
      expect(opened.note, contains('not a readable log'));
    });
  });

  group('review 2026-12-15 (Codex probes)', () {
    const wait = Duration(milliseconds: 200);

    test('a locked legacy log publishes nothing; it migrates once released',
        () {
      legacyLog();
      final holder = sqlite3.open(at(legacyLogFile));
      holder.execute('PRAGMA journal_mode=DELETE');
      holder.execute('BEGIN EXCLUSIVE');
      holder.execute("UPDATE sessions SET source = 'held'");
      expect(() => openCartLog(dir.path, busyWait: wait),
          throwsA(isA<LogUnavailable>()));
      expect(File(at(cartLogFile)).existsSync(), isFalse);
      expect(File(at('$cartLogFile.staging')).existsSync(), isFalse);
      holder.execute('ROLLBACK');
      holder.dispose();
      final opened = openCartLog(dir.path, busyWait: wait);
      addTearDown(opened.store.close);
      expect(opened.origin, LogOrigin.migrated);
      expect(
          opened.store.sessions(SessionTypes.charge, sim: false), hasLength(1));
    });

    test('a zero-byte published log is refused and kept, not reinitialized',
        () {
      legacyLog();
      openCartLog(dir.path).store.close();
      File(at(cartLogFile)).writeAsBytesSync([]);
      for (final side in ['-wal', '-shm']) {
        final f = File(at('$cartLogFile$side'));
        if (f.existsSync()) f.deleteSync();
      }
      expect(
          () => openCartLog(dir.path),
          throwsA(isA<LogRecoveryNeeded>()
              .having((e) => e.reason, 'reason', contains('empty'))));
      expect(File(at(cartLogFile)).lengthSync(), 0);
    });

    test('a valid SQLite file at version 5 without the log is refused', () {
      final db = sqlite3.open(at(cartLogFile));
      db.execute('CREATE TABLE something_else(x)');
      db.userVersion = 5;
      db.dispose();
      final before = sha(at(cartLogFile));
      expect(
          () => openCartLog(dir.path),
          throwsA(isA<LogRecoveryNeeded>()
              .having((e) => e.reason, 'reason', contains('missing'))));
      expect(sha(at(cartLogFile)), before);
    });

    test('a rolled-back write never leaves its segment id behind', () {
      final path = at('s.db');
      SqliteLogStore.open(path).close();
      final ctl = sqlite3.open(path);
      addTearDown(ctl.dispose);
      ctl.execute('CREATE TABLE fail_next(n INTEGER)');
      ctl.execute('INSERT INTO fail_next VALUES(0)');
      ctl.execute('''
        CREATE TRIGGER inject BEFORE INSERT ON samples
        WHEN (SELECT n FROM fail_next) > 0
        BEGIN SELECT RAISE(ABORT, 'injected'); END''');
      ctl.execute('''
        CREATE TRIGGER inject_session BEFORE INSERT ON sessions
        WHEN (SELECT n FROM fail_next) > 0
        BEGIN SELECT RAISE(ABORT, 'injected'); END''');
      var now = t0;
      final store = SqliteLogStore.open(path, clock: () => now);
      addTearDown(store.close);
      void failing(void Function() write) {
        ctl.execute('UPDATE fail_next SET n = 1');
        expect(write, throwsA(isA<SqliteException>()));
        ctl.execute('UPDATE fail_next SET n = 0');
      }

      // The first write of a run (its segment begun inside it) fails.
      failing(() => store.addSamples([SampleRow('a', now, value: 1)]));
      store.addSamples([SampleRow('a', now, value: 1)]);
      // A session insert that fails, then succeeds.
      failing(() => store.insertSession(charge(0, 1)));
      store.insertSession(charge(0, 1));
      // A clock-back segment begun in a failing write.
      now = now.subtract(const Duration(days: 3));
      failing(() => store.addSamples([SampleRow('a', now, value: 2)]));
      store.addSamples([SampleRow('a', now, value: 2)]);
      expect(
          ctl
              .select('SELECT COUNT(*) AS n FROM samples WHERE segment NOT IN '
                  '(SELECT id FROM segments)')
              .first['n'],
          0);
      expect(
          ctl
              .select('SELECT COUNT(*) AS n FROM sessions WHERE segment NOT IN '
                  '(SELECT id FROM segments)')
              .first['n'],
          0);
      expect(
          ctl
              .select('SELECT reason FROM segments ORDER BY id')
              .map((r) => r['reason']),
          ['migrated', 'start', 'clock_back']);
    });

    group('SQLite ending the transaction itself', () {
      late Database ctl;
      late SqliteLogStore store;
      var now = t0;

      setUp(() {
        now = t0;
        final path = at('r.db');
        SqliteLogStore.open(path).close();
        ctl = sqlite3.open(path);
        ctl.execute('CREATE TABLE fail_next(n INTEGER)');
        ctl.execute('INSERT INTO fail_next VALUES(0)');
        for (final table in ['samples', 'sessions']) {
          ctl.execute('''
            CREATE TRIGGER rollback_$table BEFORE INSERT ON $table
            WHEN (SELECT n FROM fail_next) > 0
            BEGIN SELECT RAISE(ROLLBACK, 'original injected error'); END''');
        }
        store = SqliteLogStore.open(path, clock: () => now);
      });
      tearDown(() {
        store.close();
        ctl.dispose();
      });

      void failsWithOriginal(void Function() write) {
        ctl.execute('UPDATE fail_next SET n = 1');
        expect(
            write,
            throwsA(isA<SqliteException>().having((e) => e.message, 'message',
                contains('original injected error'))));
        ctl.execute('UPDATE fail_next SET n = 0');
      }

      int orphans(String table) => ctl
          .select('SELECT COUNT(*) AS n FROM $table WHERE segment NOT IN '
              '(SELECT id FROM segments)')
          .first['n'] as int;

      test('samples: original error kept, state restored, retry is whole', () {
        failsWithOriginal(
            () => store.addSamples([SampleRow('a', now, value: 1)]));
        store.addSamples([SampleRow('a', now, value: 1)]);
        now = now.subtract(const Duration(days: 3));
        failsWithOriginal(
            () => store.addSamples([SampleRow('a', now, value: 2)]));
        store.addSamples([SampleRow('a', now, value: 2)]);
        expect(orphans('samples'), 0);
        expect(ctl.select('SELECT COUNT(*) AS n FROM samples').first['n'], 2);
      });

      test('sessions: original error kept, state restored, retry is whole', () {
        failsWithOriginal(() => store.insertSession(charge(0, 1)));
        final s = store.insertSession(charge(0, 1));
        expect(store.session(s.id!), isNotNull);
        expect(orphans('sessions'), 0);
      });
    });

    test('a statement that fails to prepare leaves the handle usable', () {
      final path = at('p.db');
      var store = SqliteLogStore.open(path);
      store.close();
      // Rename the column the insert names, then put it back.
      final ctl = sqlite3.open(path);
      addTearDown(ctl.dispose);
      ctl.execute('ALTER TABLE samples RENAME COLUMN text TO legacy_text');
      store = SqliteLogStore.open(path);
      addTearDown(store.close);
      expect(() => store.addSamples([SampleRow('a', t0, value: 1)]),
          throwsA(isA<SqliteException>()));
      ctl.execute('ALTER TABLE samples RENAME COLUMN legacy_text TO text');
      store.addSamples([SampleRow('a', t0, value: 1)]);
      expect(ctl.select('SELECT COUNT(*) AS n FROM samples').first['n'], 1);
    });

    test('a published log with a renamed column is refused, bytes kept', () {
      openCartLog(dir.path).store.close();
      final db = sqlite3.open(at(cartLogFile));
      db.execute('ALTER TABLE samples RENAME COLUMN text TO legacy_text');
      db.execute('PRAGMA wal_checkpoint(TRUNCATE)');
      db.dispose();
      final before = sha(at(cartLogFile));
      expect(
          () => openCartLog(dir.path),
          throwsA(isA<LogRecoveryNeeded>()
              .having((e) => e.reason, 'reason', contains('samples differs'))));
      expect(sha(at(cartLogFile)), before);
    });

    test('a published log with an unexpected column is refused, bytes kept',
        () {
      openCartLog(dir.path).store.close();
      final db = sqlite3.open(at(cartLogFile));
      db.execute('ALTER TABLE samples ADD COLUMN extra TEXT NOT NULL '
          "DEFAULT ''");
      db.execute('PRAGMA wal_checkpoint(TRUNCATE)');
      db.dispose();
      final before = sha(at(cartLogFile));
      expect(
          () => openCartLog(dir.path),
          throwsA(isA<LogRecoveryNeeded>().having(
              (e) => e.reason, 'reason', contains('unexpected extra'))));
      expect(sha(at(cartLogFile)), before);
    });

    test('two isolates opening at once share one published log', () async {
      legacyLog();
      final path = dir.path;
      Future<String> open(int minute) => Isolate.run(() {
            final opened = openCartLog(path);
            opened.store.insertSession(charge(minute, minute + 1));
            opened.store.close();
            return opened.origin.name;
          });
      final origins = await Future.wait([open(100), open(200)]);
      expect(origins..sort(), ['existing', 'migrated'],
          reason: 'one creates, the other waits and opens it');
      final opened = openCartLog(path);
      addTearDown(opened.store.close);
      expect(
          opened.store.sessions(SessionTypes.charge, sim: false), hasLength(3),
          reason: 'the legacy charge and both new ones');
    });

    test('a copy that cannot be written publishes nothing', () {
      legacyLog();
      Directory(at('$cartLogFile.staging')).createSync();
      expect(() => openCartLog(dir.path), throwsA(isA<LogUnavailable>()));
      expect(File(at(cartLogFile)).existsSync(), isFalse);
    });
  });

  group('recovery, never a re-import', () {
    test('a log from a newer build is refused and left as it is', () {
      legacyLog();
      final db = sqlite3.open(at(cartLogFile));
      db.execute('CREATE TABLE future(x)');
      db.userVersion = 6;
      db.dispose();
      final before = sha(at(cartLogFile));
      expect(
          () => openCartLog(dir.path),
          throwsA(isA<LogRecoveryNeeded>()
              .having((e) => e.reason, 'reason', contains('newer build'))));
      expect(sha(at(cartLogFile)), before);
    });

    test('an unreadable log is refused, not replaced', () {
      legacyLog();
      File(at(cartLogFile)).writeAsStringSync('garbage ' * 100);
      final before = sha(at(cartLogFile));
      expect(() => openCartLog(dir.path), throwsA(isA<LogRecoveryNeeded>()));
      expect(sha(at(cartLogFile)), before);
    });

    test('SqliteLogStore refuses a newer schema too', () {
      final db = sqlite3.open(at('x.db'));
      db.userVersion = 6;
      db.dispose();
      expect(() => SqliteLogStore.open(at('x.db')),
          throwsA(isA<LogTooNewException>()));
    });
  });

  group('segments', () {
    test('one per run, and a new one when the dash clock goes back', () {
      var now = t0;
      var store = SqliteLogStore.open(at('s.db'), clock: () => now);
      expect(store.currentSegment, isNull, reason: 'reading starts none');
      store.addSamples([SampleRow('a', now, value: 1)]);
      final first = store.currentSegment!;
      expect(first, greaterThan(1), reason: 'segment 1 is the migrated one');
      final s = store.insertSession(charge(0, 1));
      // A small step back (device time order, clock slew) is not a jump.
      now = now.subtract(const Duration(milliseconds: 500));
      store.addSamples([SampleRow('a', now, value: 2)]);
      expect(store.currentSegment, first);
      now = now.subtract(const Duration(days: 3));
      store.addSamples([SampleRow('a', now, value: 3)]);
      final back = store.currentSegment!;
      expect(back, greaterThan(first));
      store.close();
      store = SqliteLogStore.open(at('s.db'), clock: () => now);
      store.addSamples([SampleRow('a', now, value: 4)]);
      expect(store.currentSegment, greaterThan(back), reason: 'a new run');
      store.close();
      final db = sqlite3.open(at('s.db'));
      addTearDown(db.dispose);
      expect(
          db
              .select('SELECT segment FROM samples ORDER BY rowid')
              .map((r) => r['segment']),
          [first, first, back, back + 1]);
      expect(
          db
              .select('SELECT reason FROM segments ORDER BY id')
              .map((r) => r['reason']),
          ['migrated', 'start', 'clock_back', 'start']);
      expect(
          db
              .select('SELECT epoch_seq, segment FROM sessions WHERE id = ?',
                  [s.id])
              .first
              .values,
          [1, first]);
    });
  });

  group('replay claims are owned by installation and binding', () {
    /// Starts epoch [seq] directly (the setup commit that does this is the
    /// next step).
    void epoch(String path,
        {required int seq,
        required int install,
        required int rev,
        required int binding,
        required String reason}) {
      final db = sqlite3.open(path);
      db.execute(
          'INSERT INTO pack_epochs(seq, install, rev, binding, history_key, '
          'reason) VALUES(?, ?, ?, ?, ?, ?)',
          [seq, install, rev, binding, 'main#$seq', reason]);
      db.dispose();
    }

    final outcome = t0.add(const Duration(minutes: 20, microseconds: 417));
    SessionRecord close(SqliteLogStore s, SessionRecord r) =>
        s.closeWithOutcome(
            r.copyWith(endedAt: outcome, endReason: EndReasons.complete),
            outcome);

    test('a retained outcome after a recalibration is still a replay', () {
      final path = at('c.db');
      var s = SqliteLogStore.open(path);
      expect(close(s, s.insertSession(charge(0, 20))).endReason,
          EndReasons.complete);
      s.close();
      epoch(path, seq: 2, install: 1, rev: 1, binding: 1, reason: 'calibrated');
      s = SqliteLogStore.open(path);
      addTearDown(s.close);
      final again = s.insertSession(charge(25, 30));
      expect(s.epochOfSession(again.id!).rev, 1);
      expect(close(s, again).endReason, EndReasons.stopped);
    });

    test('the same outcome time under another pack or charger is its own', () {
      final path = at('c.db');
      var s = SqliteLogStore.open(path);
      close(s, s.insertSession(charge(0, 20)));
      s.close();
      epoch(path, seq: 2, install: 2, rev: 0, binding: 2, reason: 'replaced');
      s = SqliteLogStore.open(path);
      final other = s.insertSession(charge(0, 20));
      expect(close(s, other).endReason, EndReasons.complete,
          reason: 'after a clock rollback, a new pack can end at that time');
      s.close();
      epoch(path,
          seq: 3, install: 2, rev: 0, binding: 3, reason: 'chargerRebound');
      s = SqliteLogStore.open(path);
      addTearDown(s.close);
      expect(close(s, s.insertSession(charge(0, 20))).endReason,
          EndReasons.complete);
    });

    test('sim claims are their own', () {
      final s = SqliteLogStore.memory();
      addTearDown(s.close);
      close(s, s.insertSession(charge(0, 20)));
      final sim = s.insertSession(SessionRecord(
          type: SessionTypes.charge,
          sim: true,
          startedAt: t0,
          lastSeenAt: outcome));
      expect(close(s, sim).endReason, EndReasons.complete);
    });
  });

  test('MemoryLogStore keeps the same epoch contract', () {
    final m = MemoryLogStore();
    expect(m.currentPack().seq, 1);
    final s = m.insertSession(charge(0, 1));
    expect(m.epochOfSession(s.id!).owner, (install: 1, binding: 1));
    expect(m.fillPackCalibration({'chemistry': 'flooded'}), isTrue);
    expect(m.fillPackCalibration({'chemistry': 'agm'}), isFalse);
    expect(m.currentPack().calibration, {'chemistry': 'flooded'});
  });
}
