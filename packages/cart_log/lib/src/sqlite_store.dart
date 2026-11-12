import 'package:sqlite3/sqlite3.dart';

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

  static const schemaVersion = 1;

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
      _db.userVersion = schemaVersion;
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
      ];

  @override
  SessionRecord insertSession(SessionRecord s) {
    _db.execute(
        'INSERT INTO sessions(type, sim, source, started_at, start_known, '
        'last_seen_at, ended_at, end_reason, start_soc) '
        'VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?)',
        _cols(s));
    return s.copyWith(id: _db.lastInsertRowId);
  }

  @override
  void updateSession(SessionRecord s) {
    if (_closed) return;
    _db.execute(
        'UPDATE sessions SET type = ?, sim = ?, source = ?, started_at = ?, '
        'start_known = ?, last_seen_at = ?, ended_at = ?, end_reason = ?, '
        'start_soc = ? WHERE id = ?',
        [..._cols(s), s.id]);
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
