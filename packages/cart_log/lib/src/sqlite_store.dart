import 'dart:convert';
import 'dart:math' as math;

import 'package:sqlite3/sqlite3.dart';
import 'package:vehicle_bus/vehicle_bus.dart';

import 'history.dart';
import 'legacy_log_state.dart';
import 'model.dart';
import 'pack_epoch.dart';
import 'setup_commit.dart';
import 'store.dart';

/// [LogStore] on SQLite (package:sqlite3, synchronous FFI).
///
/// Durability: WAL with `synchronous=NORMAL`, and the recorder writes a few
/// seconds of samples per transaction, so a power cut loses seconds, not a
/// session (WAL keeps every committed transaction across a crash; NORMAL
/// may drop only the last few on a power cut).
///
/// TODO(retention): raw samples grow ~23 k rows per 8 h charge. Thin samples
/// older than N days to one per minute (session metrics are kept forever),
/// e.g. on start-up while no session is open.
class SqliteLogStore implements LogStore {
  SqliteLogStore._(this._db,
      {bool staging = false,
      DateTime Function()? clock,
      LegacyLogState? legacy})
      : _clock = clock ?? DateTime.now {
    try {
      _migrate(staging: staging, legacy: legacy);
    } on Object {
      _db.dispose();
      rethrow;
    }
  }

  /// Opens (or creates) the database at [path]. The app opens its log
  /// through `openCartLog` (log_file.dart), which never touches a file an
  /// older build uses.
  factory SqliteLogStore.open(String path, {DateTime Function()? clock}) =>
      SqliteLogStore._(sqlite3.open(path), clock: clock);

  /// Migrates a staging copy (rollback journal, so the file is complete
  /// on its own when closed: no WAL to publish alongside it).
  factory SqliteLogStore.staging(String path, {LegacyLogState? legacy}) =>
      SqliteLogStore._(sqlite3.open(path), staging: true, legacy: legacy);

  /// A throwaway in-memory database (tests).
  factory SqliteLogStore.memory({DateTime Function()? clock}) =>
      SqliteLogStore._(sqlite3.openInMemory(), clock: clock);

  /// Brings [db] (owned by the caller) to this build's schema: the shape a
  /// published log is checked against.
  static void migrateForShape(Database db) =>
      SqliteLogStore._(db, staging: true);

  /// 5: the separate log file (cart_log2.db): pack epochs, sample
  /// segments, owned replay claims, setup log and saved state.
  ///
  /// Release rule: schema 5 is unreleased while the pack identity work is
  /// on its feature branch (no build with it has been installed on a head
  /// unit). Until the first such install it may still change in place;
  /// from then on, any change takes a new version with a migration.
  static const schemaVersion = 5;

  final DateTime Function() _clock;

  final Database _db;
  final _signalIds = <String, int>{};
  bool _closed = false;

  void _migrate({bool staging = false, LegacyLogState? legacy}) {
    final v = _db.userVersion;
    // A file from a newer build is never migrated down or written.
    if (v > schemaVersion) throw LogTooNewException(v, schemaVersion);
    _db.execute(
        staging ? 'PRAGMA journal_mode=DELETE' : 'PRAGMA journal_mode=WAL');
    _db.execute(
        staging ? 'PRAGMA synchronous=FULL' : 'PRAGMA synchronous=NORMAL');
    _db.execute('PRAGMA foreign_keys=ON');
    if (v < 1) {
      _db.execute('BEGIN');
      _db.execute('''
        CREATE TABLE IF NOT EXISTS signals(
          id INTEGER PRIMARY KEY,
          key TEXT NOT NULL UNIQUE,
          unit TEXT)''');
      // t in epoch ms. No session column: a session is a time span, so a
      // trip and a charge (or a BMS log) can share the same signal stream.
      _db.execute('''
        CREATE TABLE IF NOT EXISTS samples(
          t INTEGER NOT NULL,
          signal INTEGER NOT NULL REFERENCES signals(id),
          value REAL,
          text TEXT)''');
      _db.execute('CREATE INDEX IF NOT EXISTS samples_signal_t '
          'ON samples(signal, t)');
      _db.execute('''
        CREATE TABLE IF NOT EXISTS sessions(
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          type TEXT NOT NULL,
          sim INTEGER NOT NULL DEFAULT 0,
          source TEXT,
          started_at INTEGER NOT NULL,
          start_known INTEGER NOT NULL DEFAULT 0,
          last_seen_at INTEGER NOT NULL,
          ended_at INTEGER,
          end_reason TEXT,
          start_soc REAL)''');
      _db.execute('CREATE INDEX IF NOT EXISTS sessions_type_start '
          'ON sessions(type, sim, started_at)');
      _db.execute('''
        CREATE TABLE IF NOT EXISTS metrics(
          session INTEGER NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
          name TEXT NOT NULL,
          value REAL NOT NULL,
          version INTEGER NOT NULL,
          PRIMARY KEY(session, name))''');
      _db.execute('COMMIT');
      _db.userVersion = 1;
    }
    if (v < 2) {
      _db.execute('BEGIN');
      try {
        _db.execute('''
          CREATE TABLE IF NOT EXISTS charge_outcomes(
          sim INTEGER NOT NULL, outcome_us INTEGER NOT NULL,
          session INTEGER NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
          PRIMARY KEY(sim, outcome_us))''');
        // The outcome the session's current close owns, and the SOC it
        // left (cleared when the session is reopened; the claims above
        // stay, against replays).
        final have = {
          for (final r in _db.select('PRAGMA table_info(sessions)'))
            r['name'] as String
        };
        for (final (name, type) in [
          ('outcome_us', 'INTEGER'),
          ('end_soc', 'REAL'),
        ]) {
          if (!have.contains(name)) {
            _db.execute('ALTER TABLE sessions ADD COLUMN $name $type');
          }
        }
        _db.userVersion = 2;
        _db.execute('COMMIT');
      } on Object {
        _rollback();
        rethrow;
      }
    }
    if (v < 3) {
      _db.execute('BEGIN IMMEDIATE');
      try {
        _db.execute('''
          CREATE TABLE IF NOT EXISTS history_cursors(
            device TEXT NOT NULL, pack TEXT NOT NULL, sim INTEGER NOT NULL,
            cursor TEXT NOT NULL, ignored INTEGER NOT NULL,
            PRIMARY KEY(device, pack, sim))''');
        _db.execute('''
          CREATE TABLE IF NOT EXISTS history_records(
            device TEXT NOT NULL, pack TEXT NOT NULL, sim INTEGER NOT NULL,
            record_id TEXT NOT NULL, device_order INTEGER, outcome TEXT NOT NULL,
            ended_us INTEGER, ended_utc INTEGER, time_kind TEXT NOT NULL, duration_us INTEGER,
            amp_hours REAL, ah_kind TEXT NOT NULL, start_volts REAL, end_volts REAL,
            reason TEXT, raw_json TEXT NOT NULL, imported_us INTEGER NOT NULL,
            imported_utc INTEGER NOT NULL,
            coverage TEXT NOT NULL, disposition TEXT NOT NULL,
            session_id INTEGER REFERENCES sessions(id) ON DELETE SET NULL,
            PRIMARY KEY(device, pack, sim, record_id))''');
        _db.execute('''
          CREATE INDEX IF NOT EXISTS history_pending
          ON history_records(device, pack, sim) WHERE disposition = 'pending' ''');
        _db.execute('''
          CREATE TABLE IF NOT EXISTS history_gaps(
            device TEXT NOT NULL, pack TEXT NOT NULL, sim INTEGER NOT NULL,
            found_us INTEGER NOT NULL, found_utc INTEGER NOT NULL, after_cursor TEXT, after_record_id TEXT)''');
        _db.execute('''
          CREATE TRIGGER IF NOT EXISTS unlink_charge_history
          BEFORE DELETE ON sessions
          BEGIN
            UPDATE history_records SET disposition = 'unresolved', session_id = NULL
            WHERE session_id = OLD.id;
          END''');
        _db.userVersion = 3;
        _db.execute('COMMIT');
      } on Object {
        _rollback();
        rethrow;
      }
    }
    if (v < 4) {
      _db.execute('BEGIN IMMEDIATE');
      try {
        // Evidence of each device's clock (charger clock check design).
        _db.execute('''
          CREATE TABLE IF NOT EXISTS history_clock_checks(
            device TEXT NOT NULL, pack TEXT NOT NULL, sim INTEGER NOT NULL,
            device_us INTEGER NOT NULL, device_utc INTEGER NOT NULL,
            real_us INTEGER NOT NULL, real_utc INTEGER NOT NULL,
            uncertainty_us INTEGER NOT NULL, basis TEXT NOT NULL,
            era TEXT)''');
        final have = {
          for (final r in _db.select('PRAGMA table_info(history_records)'))
            r['name'] as String
        };
        if (!have.contains('era')) {
          _db.execute('ALTER TABLE history_records ADD COLUMN era TEXT');
        }
        final sessionCols = {
          for (final r in _db.select('PRAGMA table_info(sessions)'))
            r['name'] as String
        };
        if (!sessionCols.contains('clock_ok')) {
          _db.execute('ALTER TABLE sessions ADD COLUMN clock_ok INTEGER');
        }
        // Verdicts from before clock evidence are void: back to
        // unresolved until checks and confirmed sessions decide again.
        // Raw records, gaps and cursors stay.
        _db.execute("UPDATE history_records SET disposition = 'unresolved', "
            'session_id = NULL');
        _db.userVersion = 4;
        _db.execute('COMMIT');
      } on Object {
        _rollback();
        rethrow;
      }
    }
    if (v < 5) {
      _db.execute('BEGIN IMMEDIATE');
      try {
        _migrateTo5(fresh: v == 0, legacy: legacy);
        _db.userVersion = 5;
        _db.execute('COMMIT');
      } on Object {
        _rollback();
        rethrow;
      }
    }
  }

  /// The separate log file. Everything already recorded is the first
  /// epoch and segment 1 (read by time, as before: its ambiguity is kept,
  /// not hidden).
  void _migrateTo5({required bool fresh, LegacyLogState? legacy}) {
    void add(String table, String column, String decl) {
      final have = {
        for (final r in _db.select('PRAGMA table_info($table)'))
          r['name'] as String
      };
      if (!have.contains(column)) {
        _db.execute('ALTER TABLE $table ADD COLUMN $column $decl');
      }
    }

    _db.execute('''
      CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY, value TEXT)''');
    _db.execute('''
      CREATE TABLE IF NOT EXISTS pack_epochs(
        seq INTEGER PRIMARY KEY AUTOINCREMENT,
        install INTEGER NOT NULL, rev INTEGER NOT NULL,
        binding INTEGER NOT NULL, history_key TEXT NOT NULL,
        calibration TEXT, setup_rev INTEGER, reason TEXT NOT NULL,
        wall_us INTEGER, wall_trusted INTEGER NOT NULL DEFAULT 0)''');
    _db.execute(
        'INSERT OR IGNORE INTO pack_epochs(seq, install, rev, binding, '
        "history_key, reason) VALUES(1, 1, 0, 1, ?, 'migrated')",
        [mainPack]);
    // A run of logging under one epoch with a wall clock that only goes
    // forward: a new one at every start, epoch change and clock jump back.
    _db.execute('''
      CREATE TABLE IF NOT EXISTS segments(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        epoch_seq INTEGER NOT NULL REFERENCES pack_epochs(seq),
        reason TEXT NOT NULL, started_us INTEGER)''');
    _db.execute('INSERT OR IGNORE INTO segments(id, epoch_seq, reason) '
        "VALUES(1, 1, 'migrated')");
    add('sessions', 'epoch_seq', 'INTEGER NOT NULL DEFAULT 1');
    add('sessions', 'segment', 'INTEGER NOT NULL DEFAULT 1');
    add('samples', 'segment', 'INTEGER NOT NULL DEFAULT 1');
    // The order readings were acquired in (meta 'sample_seq'), not their
    // time: rowids are not kept by VACUUM, times go back with the clock.
    // Migrated readings have none.
    add('samples', 'seq', 'INTEGER');
    // The sessions that own the reading (comma-separated ids; null: none).
    add('samples', 'owners', 'TEXT');
    _db.execute('CREATE INDEX IF NOT EXISTS samples_segment_signal_seq '
        'ON samples(segment, signal, seq)');
    // The readings each session acquired, per segment (a resumed session,
    // or one across a clock set back, spans segments): seq bounds.
    // Migrated sessions have none: read by time in segment 1.
    _db.execute('''
      CREATE TABLE IF NOT EXISTS session_segments(
        session INTEGER NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
        segment INTEGER NOT NULL REFERENCES segments(id),
        first_seq INTEGER NOT NULL, last_seq INTEGER NOT NULL,
        first_t INTEGER NOT NULL, last_t INTEGER NOT NULL,
        PRIMARY KEY(session, segment))''');
    // A migrated session's part in segment 1: its span as the old log left
    // it (fixed now, before a resume moves its end), read by time.
    _db.execute('INSERT OR IGNORE INTO session_segments(session, segment, '
        'first_seq, last_seq, first_t, last_t) SELECT id, 1, 0, 0, '
        'started_at, coalesce(ended_at, last_seen_at) FROM sessions '
        'WHERE segment = 1');
    // Replay claims, owned by the installation and charger binding that
    // produced the outcome (a recalibration keeps both, so a retained
    // outcome stays claimed; another pack or charger is another owner).
    // Sim: owner 0/0.
    _db.execute('''
      CREATE TABLE IF NOT EXISTS charge_claims(
        install INTEGER NOT NULL, binding INTEGER NOT NULL,
        sim INTEGER NOT NULL, outcome_us INTEGER NOT NULL,
        session INTEGER NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
        PRIMARY KEY(install, binding, sim, outcome_us))''');
    final hasOld = _db
        .select('SELECT 1 FROM sqlite_master WHERE type = '
            "'table' AND name = 'charge_outcomes'")
        .isNotEmpty;
    if (hasOld) {
      _db.execute('INSERT OR IGNORE INTO charge_claims(install, binding, sim, '
          'outcome_us, session) SELECT CASE sim WHEN 1 THEN 0 ELSE 1 END, '
          'CASE sim WHEN 1 THEN 0 ELSE 1 END, sim, outcome_us, session '
          'FROM charge_outcomes');
      _db.execute('DROP TABLE charge_outcomes');
    }
    _db.execute('''
      CREATE TABLE IF NOT EXISTS setup_log(
        rev INTEGER PRIMARY KEY AUTOINCREMENT,
        op_id TEXT NOT NULL UNIQUE, kind TEXT NOT NULL,
        request TEXT NOT NULL, base_rev INTEGER NOT NULL,
        setup TEXT NOT NULL, changes TEXT NOT NULL,
        epoch_seq INTEGER NOT NULL REFERENCES pack_epochs(seq),
        projection TEXT NOT NULL, wall_us INTEGER)''');
    // Saved state lives with the log, so a restored snapshot is whole:
    // per pack generation (estimate, trip since charge, Wh/mi, watering)
    // and cart-wide (odometer, lifetime totals).
    _db.execute('''
      CREATE TABLE IF NOT EXISTS pack_state(
        gen TEXT NOT NULL, name TEXT NOT NULL, value TEXT,
        saved_us INTEGER, PRIMARY KEY(gen, name))''');
    _db.execute('''
      CREATE TABLE IF NOT EXISTS cart_state(
        name TEXT PRIMARY KEY, value TEXT, saved_us INTEGER)''');
    _db.execute('''
      CREATE TABLE IF NOT EXISTS cart_state_archive(
        gen TEXT NOT NULL, name TEXT NOT NULL, value TEXT,
        saved_us INTEGER, PRIMARY KEY(gen, name))''');
    // Closed sessions waiting for their summary.
    _db.execute('''
      CREATE TABLE IF NOT EXISTS pending_summaries(
        session INTEGER PRIMARY KEY
          REFERENCES sessions(id) ON DELETE CASCADE,
        queued_us INTEGER NOT NULL)''');
    _db.execute("INSERT OR IGNORE INTO meta(key, value) VALUES('origin', ?)",
        [fresh ? 'fresh' : 'migrated']);
    // The first generation is live even before anyone opens Cart setup.
    // initialize records this same projection; it must not discard a trip
    // or estimate already saved under the bundled configuration.
    _db.execute("INSERT INTO meta(key, value) VALUES('initial_projection', ?)",
        [_token()]);
    _db.execute("INSERT INTO meta(key, value) VALUES('legacy_adoption', ?)",
        [fresh ? 'odometer-only' : 'migrated']);
    if (legacy == null) return;
    if (fresh) {
      final km = legacy.odometerKm;
      if (km != null && km.isFinite && km >= 0) {
        putCartState({
          'total': jsonEncode({'km': km})
        });
      }
    } else {
      putPackState(legacy.pack);
      putCartState(legacy.cart);
    }
  }

  int _signal(String key) {
    final cached = _signalIds[key];
    if (cached != null) return cached;
    _db.execute(
        'INSERT OR IGNORE INTO signals(key, unit) VALUES(?, ?)', [key, null]);
    final id =
        _db.select('SELECT id FROM signals WHERE key = ?', [key]).first['id']
            as int;
    return _signalIds[key] = id;
  }

  @override
  void registerSignal(String key, {String? unit}) {
    _signal(key);
    _db.execute('UPDATE signals SET unit = ? WHERE key = ? AND unit IS NULL',
        [unit, key]);
  }

  @override
  void addSamples(List<SampleRow> rows, {DateTime? acquiredAt}) {
    if (rows.isEmpty || _closed) return;
    // Resolve ids before the transaction (an insert may be needed).
    final ids = {for (final r in rows) r.key: _signal(r.key)};
    _tx(() {
      final st = _db.prepare('INSERT INTO samples(t, signal, value, text, '
          'segment, seq, owners) VALUES(?, ?, ?, ?, ?, ?, ?)');
      try {
        final segment = _writeSegment(acquiredAt);
        // Read and advanced in this transaction: shared by every handle.
        final stored = _db
            .select("SELECT value FROM meta WHERE key = 'sample_seq'")
            .firstOrNull?['value'] as String?;
        final base = stored == null ? 0 : int.parse(stored);
        // Per owning session: seq and time bounds of its rows here.
        final bounds = <int, (int, int, int, int)>{};
        for (final (i, r) in rows.indexed) {
          final seq = base + i + 1;
          final t = r.at.millisecondsSinceEpoch;
          st.execute([
            t,
            ids[r.key],
            r.value,
            r.text,
            segment,
            seq,
            r.sessions.isEmpty ? null : r.sessions.join(',')
          ]);
          for (final s in r.sessions) {
            final b = bounds[s];
            bounds[s] = b == null
                ? (seq, seq, t, t)
                : (b.$1, seq, math.min(b.$3, t), math.max(b.$4, t));
          }
        }
        _db.execute(
            "INSERT OR REPLACE INTO meta(key, value) VALUES('sample_seq', ?)",
            ['${base + rows.length}']);
        for (final e in bounds.entries) {
          // A session deleted meanwhile (a short trip) owns nothing.
          final (fs, ls, ft, lt) = e.value;
          _db.execute(
              'INSERT INTO session_segments(session, segment, first_seq, '
              'last_seq, first_t, last_t) SELECT ?, ?, ?, ?, ?, ? WHERE '
              'EXISTS(SELECT 1 FROM sessions WHERE id = ?) '
              'ON CONFLICT(session, segment) DO UPDATE SET '
              'first_seq = min(first_seq, excluded.first_seq), '
              'last_seq = max(last_seq, excluded.last_seq), '
              'first_t = min(first_t, excluded.first_t), '
              'last_t = max(last_t, excluded.last_t)',
              [e.key, segment, fs, ls, ft, lt, e.key]);
        }
      } finally {
        st.dispose();
      }
    });
  }

  /// [body] in a transaction begun with [begin], which may start a
  /// segment. On any failure the run's segment state is put back first (a
  /// segment begun in it was rolled back too: its id is never reused),
  /// then the transaction is rolled back if SQLite has not already ended
  /// it (RAISE(ROLLBACK), a failed COMMIT), and the original error is
  /// rethrown.
  /// Rolls back after a failure, unless SQLite already ended the
  /// transaction (RAISE(ROLLBACK), a failed COMMIT): the caller rethrows
  /// the original error, never a "no transaction is active" in its place.
  void _rollback() {
    if (_db.autocommit) return;
    try {
      _db.execute('ROLLBACK');
    } on SqliteException {
      // Ended meanwhile: the original error is the one to report.
    }
  }

  /// Acquire the startup writer and restore its checkpoints atomically. A
  /// failed restore leaves the previous writer and configuration in force.
  T duringStartup<T>(T Function() prepare) => _tx(prepare);

  int _txDepth = 0;

  /// [body] in a write transaction (BEGIN IMMEDIATE), or a savepoint
  /// inside one already open, so a lease check and the write it guards
  /// commit together. On any failure the run's segment state is put back
  /// (a segment begun in it was rolled back too: its id is never reused),
  /// the transaction or savepoint is rolled back if SQLite has not ended
  /// it already, and the original error is rethrown.
  T _tx<T>(T Function() body) {
    final kept = _segmentState;
    final outer = _db.autocommit;
    final savepoint = 'w${_txDepth++}';
    try {
      _db.execute(outer ? 'BEGIN IMMEDIATE' : 'SAVEPOINT $savepoint');
      try {
        final result = body();
        _db.execute(outer ? 'COMMIT' : 'RELEASE $savepoint');
        return result;
      } on Object {
        _segmentState = kept;
        // A signal id inserted in it is gone too: never reuse the cache.
        _signalIds.clear();
        if (outer) {
          _rollback();
        } else if (!_db.autocommit) {
          try {
            _db.execute('ROLLBACK TO $savepoint');
            _db.execute('RELEASE $savepoint');
          } on SqliteException {
            // Ended meanwhile: the original error is the one to report.
          }
        }
        rethrow;
      }
    } finally {
      _txDepth--;
    }
  }

  static int? _ms(DateTime? t) => t?.millisecondsSinceEpoch;
  static DateTime? _t(Object? ms) =>
      ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms as int);

  List<Object?> _cols(SessionRecord s) => [
        s.type,
        s.sim ? 1 : 0,
        s.source,
        _ms(s.startedAt),
        s.startKnown ? 1 : 0,
        _ms(s.lastSeenAt),
        _ms(s.endedAt),
        s.endReason,
        s.startSoc,
        s.outcomeAt?.microsecondsSinceEpoch,
        s.endSoc,
        switch (s.clockConfirmed) { null => null, true => 1, false => 0 },
      ];

  @override
  SessionRecord insertSession(SessionRecord s) => _tx(() {
        final segment = _writeSegment();
        _db.execute(
            'INSERT INTO sessions(type, sim, source, started_at, start_known, '
            'last_seen_at, ended_at, end_reason, start_soc, outcome_us, '
            'end_soc, clock_ok, epoch_seq, segment) '
            'VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
            [..._cols(s), currentPack().seq, segment]);
        return s.copyWith(id: _db.lastInsertRowId);
      });

  @override
  void updateSession(SessionRecord s) {
    if (_closed) return;
    _tx(() {
      // Closing it now: it waits for its summary in the same transaction.
      if (!s.isOpen &&
          _db.select(
              'SELECT 1 FROM sessions WHERE id = ? AND ended_at IS '
              'NULL',
              [s.id]).isNotEmpty) {
        _db.execute(
            'INSERT OR IGNORE INTO pending_summaries(session, queued_us) '
            'VALUES(?, ?)',
            [s.id, _clock().microsecondsSinceEpoch]);
      }
      _db.execute(
          'UPDATE sessions SET type = ?, sim = ?, source = ?, started_at = ?, '
          'start_known = ?, last_seen_at = ?, ended_at = ?, end_reason = ?, '
          'start_soc = ?, outcome_us = ?, end_soc = ?, clock_ok = ? '
          'WHERE id = ?',
          [..._cols(s), s.id]);
    });
  }

  @override
  List<int> pendingSummaries() => [
        for (final r in _db.select(
            'SELECT session FROM pending_summaries ORDER BY queued_us, session'))
          r['session'] as int
      ];

  @override
  void dropPendingSummary(int session) => _tx(() => _db
      .execute('DELETE FROM pending_summaries WHERE session = ?', [session]));

  @override
  SessionRecord closeWithOutcome(SessionRecord closed, DateTime outcomeAt,
          {double? endSoc}) =>
      _tx(() {
        // Owned by the installation and binding the session was recorded on.
        final own = closed.sim
            ? (install: 0, binding: 0)
            : epochOfSession(closed.id!).owner;
        final key = [
          own.install,
          own.binding,
          closed.sim ? 1 : 0,
          outcomeAt.microsecondsSinceEpoch
        ];
        _db.execute(
            'INSERT OR IGNORE INTO charge_claims '
            '(install, binding, sim, outcome_us, session) '
            'VALUES (?, ?, ?, ?, ?)',
            [...key, closed.id]);
        final owner = _db
            .select(
                'SELECT session FROM charge_claims WHERE install = ? AND '
                'binding = ? AND sim = ? AND outcome_us = ?',
                key)
            .single['session'];
        final result = owner == closed.id
            ? closed.copyWith(outcomeAt: outcomeAt, endSoc: endSoc)
            : closed.copyWith(endReason: EndReasons.stopped);
        updateSession(result);
        return result;
      });

  @override
  void deleteSession(int id) {
    if (_closed) return;
    // Metrics go with it (ON DELETE CASCADE).
    _db.execute('DELETE FROM sessions WHERE id = ?', [id]);
  }

  static SessionRecord _row(Row r) => SessionRecord(
        id: r['id'] as int,
        type: r['type'] as String,
        sim: r['sim'] == 1,
        source: r['source'] as String?,
        startedAt: _t(r['started_at'])!,
        startKnown: r['start_known'] == 1,
        lastSeenAt: _t(r['last_seen_at'])!,
        endedAt: _t(r['ended_at']),
        endReason: r['end_reason'] as String?,
        startSoc: (r['start_soc'] as num?)?.toDouble(),
        outcomeAt: switch (r['outcome_us']) {
          final int us => DateTime.fromMicrosecondsSinceEpoch(us),
          _ => null,
        },
        endSoc: (r['end_soc'] as num?)?.toDouble(),
        clockConfirmed: switch (r['clock_ok']) {
          1 => true,
          0 => false,
          _ => null,
        },
      );

  @override
  SessionRecord? session(int id) {
    final rs = _db.select('SELECT * FROM sessions WHERE id = ?', [id]);
    return rs.isEmpty ? null : _row(rs.first);
  }

  List<SessionRecord> _query(String type, bool sim,
      {bool openOnly = false, int limit = 200}) {
    final rs = _db.select(
        'SELECT * FROM sessions WHERE type = ? AND sim = ? '
        '${openOnly ? 'AND ended_at IS NULL ' : ''}'
        'ORDER BY started_at DESC, id DESC LIMIT ?',
        [type, sim ? 1 : 0, limit]);
    return [for (final r in rs) _row(r)];
  }

  @override
  SessionRecord? openSession(String type, {required bool sim}) =>
      _query(type, sim, openOnly: true, limit: 1).firstOrNull;

  @override
  SessionRecord? latestSession(String type, {required bool sim}) =>
      _query(type, sim, limit: 1).firstOrNull;

  @override
  List<SessionRecord> sessions(String type,
          {required bool sim, int limit = 200}) =>
      _query(type, sim, limit: limit);

  @override
  Map<String, List<SamplePoint>> samples(
      Iterable<String> keys, DateTime from, DateTime to) {
    final out = <String, List<SamplePoint>>{};
    for (final k in keys.toSet()) {
      final id = _signalIds[k] ??
          _db.select('SELECT id FROM signals WHERE key = ?', [k]).firstOrNull?[
              'id'] as int?;
      if (id == null) {
        out[k] = [];
        continue;
      }
      _signalIds[k] = id;
      final rs = _db.select(
          'SELECT t, value, text FROM samples '
          'WHERE signal = ? AND t >= ? AND t <= ? ORDER BY t',
          [id, _ms(from), _ms(to)]);
      out[k] = [
        for (final r in rs)
          SamplePoint(_t(r['t'])!,
              value: (r['value'] as num?)?.toDouble(),
              text: r['text'] as String?)
      ];
    }
    return out;
  }

  @override
  SessionSamples sessionSamples(SessionRecord s, Iterable<String> keys) {
    final want = keys.toSet();
    final id = s.id;
    if (id == null) return SessionSamples.join(want, const []);
    final signals = {
      for (final k in want)
        k: _db.select(
                'SELECT id FROM signals WHERE key = ?', [k]).firstOrNull?['id']
            as int?
    };
    final parts = <SamplePart>[];
    // Recorded before the new file: by time, in the migrated segment, over
    // the span fixed at migration (the same whatever keys are read).
    final legacy = _db.select(
        'SELECT first_t, last_t FROM session_segments '
        'WHERE session = ? AND segment = 1',
        [id]).firstOrNull;
    if (legacy != null) {
      final from = legacy['first_t'] as int, to = legacy['last_t'] as int;
      parts.add((
        byKey: {
          for (final e in signals.entries)
            e.key: e.value == null
                ? <SamplePoint>[]
                : _db
                    .select(
                        'SELECT t, value, text FROM samples WHERE '
                        'segment = 1 AND signal = ? AND t >= ? AND t <= ? '
                        'ORDER BY t',
                        [e.value, from, to])
                    .map(_point)
                    .toList()
        },
        first: _t(from),
        last: _t(to),
      ));
    }
    // Recorded here: the rows tagged with it, part by part.
    final owner = '%,$id,%';
    for (final p in _db.select(
        'SELECT segment, first_seq, last_seq, first_t, last_t FROM '
        'session_segments WHERE session = ? AND segment != 1 '
        'ORDER BY first_seq',
        [id])) {
      parts.add((
        byKey: {
          for (final e in signals.entries)
            e.key: e.value == null
                ? <SamplePoint>[]
                : _db
                    .select(
                        'SELECT t, value, text FROM samples WHERE '
                        'segment = ? AND signal = ? AND seq BETWEEN ? AND ? '
                        "AND (',' || owners || ',') LIKE ? ORDER BY t, seq",
                        [
                          p['segment'],
                          e.value,
                          p['first_seq'],
                          p['last_seq'],
                          owner
                        ])
                    .map(_point)
                    .toList()
        },
        first: _t(p['first_t']),
        last: _t(p['last_t']),
      ));
    }
    return SessionSamples.join(want, parts);
  }

  static SamplePoint _point(Row r) => SamplePoint(_t(r['t'])!,
      value: (r['value'] as num?)?.toDouble(), text: r['text'] as String?);

  @override
  void putMetrics(int session, Map<String, double> metrics,
          {required int version}) =>
      _tx(() {
        _db.execute(
            'DELETE FROM pending_summaries WHERE session = ?', [session]);
        _db.execute('DELETE FROM metrics WHERE session = ?', [session]);
        final st = _db.prepare('INSERT INTO metrics(session, name, value, '
            'version) VALUES(?, ?, ?, ?)');
        for (final e in metrics.entries) {
          if (e.value.isFinite) st.execute([session, e.key, e.value, version]);
        }
        st.dispose();
      });

  @override
  Map<String, double> metrics(int session) => {
        for (final r in _db.select(
            'SELECT name, value FROM metrics WHERE session = ?', [session]))
          r['name'] as String: (r['value'] as num).toDouble()
      };

  static const _historyWhere = 'device = ? AND pack = ? AND sim = ?';
  static List<Object> _scopeArgs(HistoryScope scope) =>
      [scope.device, scope.pack, scope.simulated ? 1 : 0];
  static HistoryScope _scope(Row row) => (
        device: row['device'] as String,
        pack: row['pack'] as String,
        simulated: row['sim'] == 1
      );
  static DateTime _historyTime(Row row, String field) =>
      DateTime.fromMicrosecondsSinceEpoch(row['${field}_us'] as int,
          isUtc: row['${field}_utc'] == 1);

  @override
  String? historyCursor(HistoryScope scope) => _db
      .select('SELECT cursor FROM history_cursors WHERE $_historyWhere',
          _scopeArgs(scope))
      .firstOrNull?['cursor'] as String?;

  @override
  int historyIgnored(HistoryScope scope) =>
      _db
          .select('SELECT ignored FROM history_cursors WHERE $_historyWhere',
              _scopeArgs(scope))
          .firstOrNull?['ignored'] as int? ??
      0;

  ResultSet _historyQuery(String table, HistoryScope? scope, bool? simulated) {
    if (scope != null) {
      return _db.select(
          'SELECT * FROM $table WHERE $_historyWhere ORDER BY rowid DESC',
          _scopeArgs(scope));
    }
    if (simulated != null) {
      return _db.select(
          'SELECT * FROM $table WHERE sim = ? ORDER BY rowid DESC',
          [simulated ? 1 : 0]);
    }
    return _db.select('SELECT * FROM $table ORDER BY rowid DESC');
  }

  static StoredCharge _historyRecord(Row row) {
    final scope = _scope(row);
    final record = PastCharge(
        device: scope.device,
        recordId: row['record_id'] as String,
        order: row['device_order'] as int?,
        outcome: row['outcome'] as String,
        endedAt: row['ended_us'] == null ? null : _historyTime(row, 'ended'),
        time: HistoryTime.values.byName(row['time_kind'] as String),
        duration: row['duration_us'] == null
            ? null
            : Duration(microseconds: row['duration_us'] as int),
        ampHours: (row['amp_hours'] as num?)?.toDouble(),
        ah: HistoryAh.values.byName(row['ah_kind'] as String),
        startVolts: (row['start_volts'] as num?)?.toDouble(),
        endVolts: (row['end_volts'] as num?)?.toDouble(),
        reason: row['reason'] as String?,
        raw: jsonDecode(row['raw_json'] as String) as Map<String, dynamic>,
        era: row['era'] as String?);
    return StoredCharge(
        scope: scope,
        charge: record,
        importedAt: _historyTime(row, 'imported'),
        coverage: HistoryCoverage.values.byName(row['coverage'] as String),
        disposition:
            HistoryDisposition.values.byName(row['disposition'] as String),
        sessionId: row['session_id'] as int?);
  }

  @override
  List<StoredCharge> historyRecords({HistoryScope? scope, bool? simulated}) {
    if (scope != null && simulated != null && simulated != scope.simulated) {
      return [];
    }
    return sortedHistory(
        _historyQuery('history_records', scope, simulated).map(_historyRecord));
  }

  @override
  List<HistoryGap> historyGaps({HistoryScope? scope, bool? simulated}) {
    if (scope != null && simulated != null && simulated != scope.simulated) {
      return [];
    }
    return [
      for (final row in _historyQuery('history_gaps', scope, simulated))
        HistoryGap(
            scope: _scope(row),
            detectedAt: _historyTime(row, 'found'),
            afterCursor: row['after_cursor'] as String?,
            afterRecordId: row['after_record_id'] as String?)
    ];
  }

  @override
  List<SessionRecord> historySessions(HistoryScope scope) {
    if (scope.simulated) {
      return scope.pack == mainPack
          ? sessions(SessionTypes.charge, sim: true, limit: 2147483647)
          : [];
    }
    return _db
        .select(
            'SELECT s.* FROM sessions s JOIN pack_epochs e ON e.seq = s.epoch_seq '
            'WHERE s.type = ? AND s.sim = 0 AND e.history_key = ?',
            [SessionTypes.charge, scope.pack])
        .map(_row)
        .toList();
  }

  bool _retired(HistoryScope scope) =>
      !scope.simulated &&
      scope.pack != currentPack().historyKey &&
      _db.select('SELECT 1 FROM pack_epochs WHERE history_key = ? LIMIT 1',
          [scope.pack]).isNotEmpty;

  void _requireActive(HistoryScope scope) {
    if (_retired(scope)) throw RetiredHistoryBinding(scope.pack);
  }

  @override
  List<HistoryScope> pendingHistoryScopes() => _db
      .select('SELECT DISTINCT device, pack, sim FROM history_records '
          "WHERE disposition = 'pending'")
      .map(_scope)
      .toList();

  void _saveHistory(StoredCharge entry) {
    final r = entry.charge;
    _db.execute(
        '''
      INSERT INTO history_records(device, pack, sim, record_id, device_order,
        outcome, ended_us, ended_utc, time_kind, duration_us, amp_hours, ah_kind, start_volts,
        end_volts, reason, raw_json, imported_us, imported_utc, coverage, disposition, session_id,
        era)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(device, pack, sim, record_id) DO UPDATE SET
        disposition = excluded.disposition, session_id = excluded.session_id''',
        [
          ..._scopeArgs(entry.scope),
          r.recordId,
          r.order,
          r.outcome,
          r.endedAt?.microsecondsSinceEpoch,
          (r.endedAt?.isUtc ?? false) ? 1 : 0,
          r.time.name,
          r.duration?.inMicroseconds,
          r.ampHours,
          r.ah.name,
          r.startVolts,
          r.endVolts,
          r.reason,
          jsonEncode(r.raw),
          entry.importedAt.microsecondsSinceEpoch,
          entry.importedAt.isUtc ? 1 : 0,
          entry.coverage.name,
          entry.disposition.name,
          entry.sessionId,
          r.era
        ]);
  }

  T _historyWrite<T>(T Function() action) => _tx(action);

  @override
  bool applyHistoryBatch(HistoryScope scope, String? expectedCursor,
          HistoryBatch batch, DateTime now) =>
      _historyWrite(() {
        _requireActive(scope);
        if (!scope.simulated &&
            scope.pack != mainPack &&
            scope.pack == currentPack().historyKey &&
            expectedCursor == null &&
            (batch.coverage != HistoryCoverage.baseline ||
                batch.more ||
                batch.records.isNotEmpty)) {
          throw StateError('A new binding requires an empty baseline');
        }
        if (historyCursor(scope) != expectedCursor ||
            expectedCursor == batch.nextCursor) {
          return false;
        }
        final existing = historyRecords(scope: scope);
        final ids = {for (final entry in existing) entry.charge.recordId};
        final additions = <StoredCharge>[];
        for (final charge in batch.records) {
          if (charge.device != scope.device) {
            throw ArgumentError(
                'History from ${charge.device} in ${scope.device} batch');
          }
          if (ids.add(charge.recordId)) {
            additions.add(StoredCharge(
                scope: scope,
                charge: charge,
                importedAt: now,
                coverage: batch.coverage,
                disposition: HistoryDisposition.unresolved));
          }
        }
        if (batch.coverage == HistoryCoverage.gap) {
          final prior = _db
              .select(
                  'SELECT record_id FROM history_records WHERE '
                  '$_historyWhere ORDER BY rowid DESC LIMIT 1',
                  _scopeArgs(scope))
              .firstOrNull;
          _db.execute(
              'INSERT INTO history_gaps(device, pack, sim, found_us, found_utc, '
              'after_cursor, after_record_id) VALUES (?, ?, ?, ?, ?, ?, ?)',
              [
                ..._scopeArgs(scope),
                now.microsecondsSinceEpoch,
                now.isUtc ? 1 : 0,
                expectedCursor,
                prior?['record_id']
              ]);
        }
        for (final entry in planHistory(this, scope, existing, additions)) {
          _saveHistory(entry);
        }
        _db.execute('''
      INSERT INTO history_cursors(device, pack, sim, cursor, ignored)
      VALUES (?, ?, ?, ?, ?)
      ON CONFLICT(device, pack, sim) DO UPDATE SET
        cursor = excluded.cursor, ignored = history_cursors.ignored + excluded.ignored''',
            [..._scopeArgs(scope), batch.nextCursor, batch.ignored]);
        return true;
      });

  @override
  List<DeviceClockCheck> clockChecks(HistoryScope scope) => [
        for (final row in _db.select(
            'SELECT * FROM history_clock_checks WHERE $_historyWhere '
            'ORDER BY rowid',
            _scopeArgs(scope)))
          DeviceClockCheck(
              deviceAt: _historyTime(row, 'device'),
              realAt: _historyTime(row, 'real'),
              uncertainty: Duration(microseconds: row['uncertainty_us'] as int),
              basis: row['basis'] as String,
              era: row['era'] as String?)
      ];

  @override
  bool addClockCheck(HistoryScope scope, DeviceClockCheck check) =>
      _historyWrite(() {
        _requireActive(scope);
        if (!clockCheckIsNew(clockChecks(scope).lastOrNull, check)) {
          return false;
        }
        _db.execute(
            'INSERT INTO history_clock_checks(device, pack, sim, device_us, '
            'device_utc, real_us, real_utc, uncertainty_us, basis, era) '
            'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
            [
              ..._scopeArgs(scope),
              check.deviceAt.microsecondsSinceEpoch,
              check.deviceAt.isUtc ? 1 : 0,
              check.realAt.microsecondsSinceEpoch,
              check.realAt.isUtc ? 1 : 0,
              check.uncertainty.inMicroseconds,
              check.basis,
              check.era,
            ]);
        _db.execute(
            'DELETE FROM history_clock_checks WHERE $_historyWhere AND rowid '
            'NOT IN (SELECT rowid FROM history_clock_checks WHERE '
            '$_historyWhere ORDER BY rowid DESC LIMIT $kMaxClockChecks)',
            [..._scopeArgs(scope), ..._scopeArgs(scope)]);
        for (final entry
            in planHistory(this, scope, historyRecords(scope: scope), [])) {
          _saveHistory(entry);
        }
        return true;
      });

  @override
  bool reconcileHistory(HistoryScope scope) => _historyWrite(() {
        _requireActive(scope);
        return _reconcile(scope);
      });

  bool _reconcile(HistoryScope scope) {
    final changes = planHistory(this, scope, historyRecords(scope: scope), []);
    for (final entry in changes) {
      _saveHistory(entry);
    }
    return changes.isNotEmpty;
  }

  /// A repair can only reclassify existing evidence for this one retired
  /// scope. It shares the current writer generation without replacing it.
  RetiredHistoryMaintenance maintenanceLease(HistoryScope scope) => _tx(() {
        if (!_retired(scope)) {
          throw StateError('Maintenance requires a retired history binding');
        }
        final lease = LogLease(
            _leaseGen(), currentPack().seq, committedSetup()?.projection);
        return RetiredHistoryMaintenance._(
            () => writeUnder(lease, () => _reconcile(scope)));
      });

  @override
  ({int samples, int sessions, int signals}) counts() {
    int n(String t) =>
        _db.select('SELECT COUNT(*) AS n FROM $t').first['n'] as int;
    return (
      samples: n('samples'),
      sessions: n('sessions'),
      signals: n('signals')
    );
  }

  PackEpoch _epochRow(Row r) => PackEpoch(
        seq: r['seq'] as int,
        install: r['install'] as int,
        rev: r['rev'] as int,
        binding: r['binding'] as int,
        historyKey: r['history_key'] as String,
        calibration: decodeJsonOrNull(r['calibration']),
        setupRev: r['setup_rev'] as int?,
        reason: PackEpochReason.parse(r['reason'] as String),
        wallAt: switch (r['wall_us']) {
          final int us => DateTime.fromMicrosecondsSinceEpoch(us, isUtc: true),
          _ => null,
        },
        wallTrusted: r['wall_trusted'] == 1,
      );

  @override
  List<PackEpoch> packEpochs() => _db
      .select('SELECT * FROM pack_epochs ORDER BY seq')
      .map(_epochRow)
      .toList();

  @override
  PackEpoch currentPack() => _epochRow(
      _db.select('SELECT * FROM pack_epochs ORDER BY seq DESC LIMIT 1').first);

  @override
  PackEpoch epochOfSession(int sessionId) {
    final rows = _db.select(
        'SELECT e.* FROM sessions s JOIN pack_epochs e ON e.seq = s.epoch_seq '
        'WHERE s.id = ?',
        [sessionId]);
    if (rows.isEmpty) throw ArgumentError('No session $sessionId');
    return _epochRow(rows.first);
  }

  @override
  bool fillPackCalibration(Map<String, Object?> calibration) {
    _db.execute(
        'UPDATE pack_epochs SET calibration = ? WHERE calibration IS NULL '
        'AND seq = (SELECT MAX(seq) FROM pack_epochs)',
        [jsonEncode(calibration)]);
    return _db.updatedRows == 1;
  }

  // ---- leases --------------------------------------------------------

  int _leaseGen() =>
      int.tryParse(_db
              .select("SELECT value FROM meta WHERE key = 'lease_gen'")
              .firstOrNull?['value'] as String? ??
          '') ??
      0;

  void _bumpLease() => _db.execute(
      "INSERT INTO meta(key, value) VALUES('lease_gen', ?) "
      'ON CONFLICT(key) DO UPDATE SET value = excluded.value',
      ['${_leaseGen() + 1}']);

  @override
  LogLease lease() => _tx(() {
        _bumpLease();
        return LogLease(_leaseGen(), currentPack().seq, _projection());
      });

  @override
  void checkLease(LogLease lease) {
    final now = _leaseGen();
    if (now != lease.gen) throw StaleLease(lease, now);
  }

  @override
  T writeUnder<T>(LogLease lease, T Function() write) => _tx(() {
        checkLease(lease);
        return write();
      });

  // ---- setup ---------------------------------------------------------

  @override
  CommittedSetup? committedSetup() {
    final r = _db
        .select('SELECT rev, setup, projection, epoch_seq, kind FROM setup_log '
            'ORDER BY rev DESC LIMIT 1')
        .firstOrNull;
    if (r == null) return null;
    return CommittedSetup(
        r['rev'] as int,
        jsonDecode(r['setup'] as String) as Map<String, Object?>,
        r['projection'] as String,
        r['epoch_seq'] as int,
        kind: SetupCommitKind.values.byName(r['kind'] as String));
  }

  @override
  ({bool edited, Set<String> fields}) setupEditHistory() {
    final rows = _db.select(
        "SELECT changes,json_extract(request,'\$.explicitFields') AS explicit "
        "FROM setup_log WHERE kind != 'initialize' AND "
        "coalesce(json_extract(request,'\$.profileDefault'),0) = 0");
    final fields = <String>{};
    for (final row in rows) {
      for (final key in ['changes', 'explicit']) {
        if (row[key] case final String text) {
          fields.addAll((jsonDecode(text) as List).cast<String>());
        }
      }
    }
    return (edited: rows.isNotEmpty, fields: fields);
  }

  static final _random = math.Random.secure();

  static String _token() => [
        for (var i = 0; i < 16; i++)
          _random.nextInt(256).toRadixString(16).padLeft(2, '0')
      ].join();

  @override
  SetupReceipt? preflightSetup(SetupRequest request) {
    // One read snapshot, even when another handle commits this op at the
    // same time. A prior receipt wins over any later base revision.
    final row = _db.select(
        'SELECT head.current_rev, op.rev, op.request, op.epoch_seq, '
        'op.projection, op.changes FROM '
        '(SELECT coalesce(max(rev), 0) AS current_rev FROM setup_log) head '
        'LEFT JOIN setup_log op ON op.op_id = ?',
        [request.opId]).single;
    if (row['rev'] != null) {
      if (row['request'] != request.canonical) throw OpIdReused(request.opId);
      return SetupReceipt(
          rev: row['rev'] as int,
          epochSeq: row['epoch_seq'] as int,
          projection: row['projection'] as String,
          changes:
              (jsonDecode(row['changes'] as String) as List).cast<String>(),
          replayed: true);
    }
    final revision = row['current_rev'] as int;
    if (request.baseRev != revision) {
      throw SetupConflict(request.baseRev, revision);
    }
    final initial = request.kind == SetupCommitKind.initialize;
    if (initial != (revision == 0)) {
      throw SetupBlocked(initial
          ? 'a setup is already recorded: edit it'
          : 'record the setup the log runs with first');
    }
    return null;
  }

  @override
  SetupReceipt commitSetup(SetupRequest request, SetupClassifier classify) =>
      _tx(() {
        final receipt = preflightSetup(request);
        if (receipt != null) return receipt;
        final committed = committedSetup();
        final initial = request.kind == SetupCommitKind.initialize;
        final effect = classify(request.kind, committed?.setup, request.setup);
        final replace = request.kind == SetupCommitKind.replacePack;
        // The first commit records the setup the log already ran with.
        final newEpoch = replace || (!initial && effect.startsEpoch);
        final ends = replace || effect.recalibrates || effect.signChanged;
        if (newEpoch && _openLive(SessionTypes.charge) != null) {
          throw const SetupBlocked(
              'a charge is being recorded: finish or stop it first');
        }
        if (newEpoch && ends) {
          final trip = _openLive(SessionTypes.trip);
          if (trip != null) {
            updateSession(trip.copyWith(
                endedAt: trip.lastSeenAt, endReason: EndReasons.setupChanged));
          }
        }
        final before = currentPack();
        var epoch = before;
        if (newEpoch) {
          final maxOf = _db
              .select('SELECT MAX(install) AS i, MAX(binding) AS b FROM '
                  'pack_epochs')
              .first;
          final seq = (_db
                      .select('SELECT seq FROM sqlite_sequence WHERE name = '
                          "'pack_epochs'")
                      .firstOrNull?['seq'] as int? ??
                  before.seq) +
              1;
          final rebind = replace || effect.rebinds;
          _db.execute(
              'INSERT INTO pack_epochs(seq, install, rev, binding, history_key, '
              'calibration, reason, wall_us, wall_trusted) '
              'VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?)',
              [
                seq,
                replace ? (maxOf['i'] as int) + 1 : before.install,
                replace
                    ? 0
                    : effect.recalibrates
                        ? before.rev + 1
                        : before.rev,
                rebind ? (maxOf['b'] as int) + 1 : before.binding,
                rebind ? '$mainPack#$seq' : before.historyKey,
                encodeJsonOrNull(request.calibration ?? before.calibration),
                (replace
                        ? PackEpochReason.replaced
                        : effect.recalibrates
                            ? PackEpochReason.calibrated
                            : PackEpochReason.chargerRebound)
                    .name,
                request.wallAt?.microsecondsSinceEpoch,
                request.wallTrusted ? 1 : 0,
              ]);
          epoch = currentPack();
          if (rebind) {
            // The old scope and its final, verified upper bound both exist
            // inside this transaction, before any other writer sees retirement.
            final scopes = _db.select(
                'SELECT DISTINCT device, pack, sim FROM history_records '
                'WHERE pack = ? AND sim = 0',
                [before.historyKey]);
            for (final row in scopes) {
              _reconcile(_scope(row));
            }
          }
        } else if (request.calibration != null) {
          fillPackCalibration(request.calibration!);
        }
        final previous = committed?.projection ?? _projection();
        final projection =
            !initial && (newEpoch || effect.reprojects) ? _token() : previous;
        if (projection != previous && effect.carry.isNotEmpty) {
          final names = effect.carry.toList();
          _db.execute(
              'INSERT OR REPLACE INTO pack_state(gen, name, value, saved_us) '
              'SELECT ?, name, value, saved_us FROM pack_state WHERE gen = ? '
              'AND name IN (${List.filled(names.length, '?').join(', ')})',
              [projection, previous, ...names]);
        }
        final transform = effect.transformCartState;
        if (transform != null && projection != previous) {
          final updates = transform(cartState());
          for (final name in updates.keys) {
            _db.execute(
                'INSERT INTO cart_state_archive(gen, name, value, saved_us) '
                'SELECT ?, name, value, saved_us FROM cart_state WHERE name = ?',
                [previous, name]);
          }
          putCartState(updates);
        }
        _db.execute(
            'INSERT INTO setup_log(op_id, kind, request, base_rev, setup, '
            'changes, epoch_seq, projection, wall_us) '
            'VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?)',
            [
              request.opId,
              request.kind.name,
              request.canonical,
              request.baseRev,
              jsonEncode(request.setup),
              jsonEncode(effect.changes),
              epoch.seq,
              projection,
              request.wallAt?.microsecondsSinceEpoch,
            ]);
        final rev = _db.lastInsertRowId;
        if (newEpoch) {
          _db.execute('UPDATE pack_epochs SET setup_rev = ? WHERE seq = ?',
              [rev, epoch.seq]);
        }
        // Every writer from before an epoch or projection change is done.
        if (newEpoch || projection != previous) _bumpLease();
        return SetupReceipt(
            rev: rev,
            epochSeq: epoch.seq,
            projection: projection,
            changes: effect.changes);
      });

  SessionRecord? _openLive(String type) {
    final r = _db.select(
        'SELECT * FROM sessions WHERE type = ? AND sim = 0 AND ended_at IS '
        'NULL ORDER BY id DESC LIMIT 1',
        [type]).firstOrNull;
    return r == null ? null : _row(r);
  }

  // ---- saved state ---------------------------------------------------

  String _projection() => _db
      .select(
          'SELECT coalesce((SELECT projection FROM setup_log ORDER BY rev DESC LIMIT 1), '
          "(SELECT value FROM meta WHERE key = 'initial_projection')) AS gen")
      .first['gen'] as String;

  @override
  Map<String, String?> packState() {
    final gen = _projection();
    return {
      for (final r in _db
          .select('SELECT name, value FROM pack_state WHERE gen = ?', [gen]))
        r['name'] as String: r['value'] as String?
    };
  }

  @override
  void putPackState(Map<String, String?> values) => _tx(() {
        final gen = _projection();
        for (final e in values.entries) {
          _db.execute(
              'INSERT OR REPLACE INTO pack_state(gen, name, value, saved_us) '
              'VALUES(?, ?, ?, ?)',
              [gen, e.key, e.value, _clock().microsecondsSinceEpoch]);
        }
      });

  @override
  Map<String, String?> cartState() => {
        for (final r in _db.select('SELECT name, value FROM cart_state'))
          r['name'] as String: r['value'] as String?
      };

  @override
  void putCartState(Map<String, String?> values) => _tx(() {
        for (final e in values.entries) {
          _db.execute(
              'INSERT OR REPLACE INTO cart_state(name, value, saved_us) '
              'VALUES(?, ?, ?)',
              [e.key, e.value, _clock().microsecondsSinceEpoch]);
        }
      });

  /// Where the log came from ('migrated' or 'fresh').
  String? get origin => _db
      .select("SELECT value FROM meta WHERE key = 'origin'")
      .firstOrNull?['value'] as String?;

  int? _segment;
  int? _lastWriteUs;

  /// The epoch and lease generation [_segment] was begun under: a segment
  /// belongs to one epoch and one set of writers.
  int? _segmentEpoch;
  int? _segmentGen;

  /// The run's segment and last write time, kept back by a write and put
  /// back if its transaction rolls back.
  (int?, int?, int?, int?) get _segmentState =>
      (_segment, _lastWriteUs, _segmentEpoch, _segmentGen);
  set _segmentState((int?, int?, int?, int?) v) {
    _segment = v.$1;
    _lastWriteUs = v.$2;
    _segmentEpoch = v.$3;
    _segmentGen = v.$4;
  }

  /// How far the dash clock may step back between writes before it counts
  /// as a jump (sample rows carry device times, which need not be in
  /// order: the dash clock at write time is what is checked).
  static const clockBackTolerance = Duration(seconds: 1);

  /// The segment for a write now: this run's (begun on the first write; a
  /// store opened only to read starts none), or a new one when the dash
  /// clock has gone back since the last write, so no time range in a
  /// segment spans two clock eras.
  int _writeSegment([DateTime? acquiredAt]) {
    final now = (acquiredAt ?? _clock()).microsecondsSinceEpoch;
    final last = _lastWriteUs;
    _lastWriteUs = now;
    final current = _segment;
    if (current == null) return _startSegment('start');
    // Read from the file each time: another handle may have committed an
    // epoch or taken a lease since.
    if (_segmentEpoch != currentPack().seq) return _startSegment('epoch');
    if (_segmentGen != _leaseGen()) return _startSegment('writer');
    if (last != null && now < last - clockBackTolerance.inMicroseconds) {
      return _startSegment('clock_back');
    }
    return current;
  }

  int _startSegment(String reason) {
    final epoch = currentPack().seq;
    _db.execute(
        'INSERT INTO segments(epoch_seq, reason, started_us) VALUES(?, ?, ?)',
        [epoch, reason, _clock().microsecondsSinceEpoch]);
    _segmentEpoch = epoch;
    _segmentGen = _leaseGen();
    return _segment = _db.lastInsertRowId;
  }

  /// The segment samples are being written to now (tests, diagnostics).
  int? get currentSegment => _segment;

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    _db.dispose();
  }
}

/// The file is from a newer build: it is never migrated down or written.
class LogTooNewException implements Exception {
  const LogTooNewException(this.version, this.supported);
  final int version;
  final int supported;

  @override
  String toString() =>
      'Log schema $version is newer than this build reads ($supported)';
}

/// Narrow authority to re-plan an archived scope until the writer generation changes.
class RetiredHistoryMaintenance {
  const RetiredHistoryMaintenance._(this._repair);
  final bool Function() _repair;
  bool reconcile() => _repair();
}
