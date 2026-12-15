import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';
import 'package:vehicle_bus/vehicle_bus.dart';

import 'history.dart';
import 'model.dart';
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
  SqliteLogStore._(this._db) {
    _migrate();
  }

  /// Opens (or creates) the database at [path].
  factory SqliteLogStore.open(String path) =>
      SqliteLogStore._(sqlite3.open(path));

  /// A throwaway in-memory database (tests).
  factory SqliteLogStore.memory() => SqliteLogStore._(sqlite3.openInMemory());

  static const schemaVersion = 4;

  final Database _db;
  final _signalIds = <String, int>{};
  bool _closed = false;

  void _migrate() {
    _db.execute('PRAGMA journal_mode=WAL');
    _db.execute('PRAGMA synchronous=NORMAL');
    _db.execute('PRAGMA foreign_keys=ON');
    final v = _db.userVersion;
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
        _db.execute('ROLLBACK');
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
        _db.execute('ROLLBACK');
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
        _db.execute('ROLLBACK');
        rethrow;
      }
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
  void addSamples(List<SampleRow> rows) {
    if (rows.isEmpty || _closed) return;
    // Resolve ids before the transaction (an insert may be needed).
    final ids = {for (final r in rows) r.key: _signal(r.key)};
    _db.execute('BEGIN');
    final st = _db.prepare(
        'INSERT INTO samples(t, signal, value, text) VALUES(?, ?, ?, ?)');
    try {
      for (final r in rows) {
        st.execute([r.at.millisecondsSinceEpoch, ids[r.key], r.value, r.text]);
      }
      _db.execute('COMMIT');
    } on Object {
      _db.execute('ROLLBACK');
      rethrow;
    } finally {
      st.dispose();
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
  SessionRecord insertSession(SessionRecord s) {
    _db.execute(
        'INSERT INTO sessions(type, sim, source, started_at, start_known, '
        'last_seen_at, ended_at, end_reason, start_soc, outcome_us, end_soc, '
        'clock_ok) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
        _cols(s));
    return s.copyWith(id: _db.lastInsertRowId);
  }

  @override
  void updateSession(SessionRecord s) {
    if (_closed) return;
    _db.execute(
        'UPDATE sessions SET type = ?, sim = ?, source = ?, started_at = ?, '
        'start_known = ?, last_seen_at = ?, ended_at = ?, end_reason = ?, '
        'start_soc = ?, outcome_us = ?, end_soc = ?, clock_ok = ? '
        'WHERE id = ?',
        [..._cols(s), s.id]);
  }

  @override
  SessionRecord closeWithOutcome(SessionRecord closed, DateTime outcomeAt,
      {double? endSoc}) {
    final key = [closed.sim ? 1 : 0, outcomeAt.microsecondsSinceEpoch];
    _db.execute('BEGIN IMMEDIATE');
    try {
      _db.execute(
          'INSERT OR IGNORE INTO charge_outcomes '
          '(sim, outcome_us, session) VALUES (?, ?, ?)',
          [...key, closed.id]);
      final owner = _db
          .select(
              'SELECT session FROM charge_outcomes '
              'WHERE sim = ? AND outcome_us = ?',
              key)
          .single['session'];
      final result = owner == closed.id
          ? closed.copyWith(outcomeAt: outcomeAt, endSoc: endSoc)
          : closed.copyWith(endReason: EndReasons.stopped);
      updateSession(result);
      _db.execute('COMMIT');
      return result;
    } on Object {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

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
  void putMetrics(int session, Map<String, double> metrics,
      {required int version}) {
    _db.execute('BEGIN');
    try {
      _db.execute('DELETE FROM metrics WHERE session = ?', [session]);
      final st = _db.prepare('INSERT INTO metrics(session, name, value, '
          'version) VALUES(?, ?, ?, ?)');
      for (final e in metrics.entries) {
        if (e.value.isFinite) st.execute([session, e.key, e.value, version]);
      }
      st.dispose();
      _db.execute('COMMIT');
    } on Object {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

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

  T _historyWrite<T>(T Function() action) {
    _db.execute('BEGIN IMMEDIATE');
    try {
      final result = action();
      _db.execute('COMMIT');
      return result;
    } on Object {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  @override
  bool applyHistoryBatch(HistoryScope scope, String? expectedCursor,
          HistoryBatch batch, DateTime now) =>
      _historyWrite(() {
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
        final changes =
            planHistory(this, scope, historyRecords(scope: scope), []);
        for (final entry in changes) {
          _saveHistory(entry);
        }
        return changes.isNotEmpty;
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

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    _db.dispose();
  }
}
