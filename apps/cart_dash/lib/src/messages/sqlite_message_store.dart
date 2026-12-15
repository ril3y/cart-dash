import 'dart:async';

import 'package:cart_core/cart_core.dart'
    show
        Conversation,
        InboxSync,
        MeshMessage,
        MessageDir,
        MessageStore,
        Petname,
        SendState,
        kEveryone;
import 'package:sqlite3/sqlite3.dart';

/// How long history is kept (messages spec §8.7, owner decision 7) ...
const Duration kKeepDms = Duration(days: 365);
const Duration kKeepBroadcasts = Duration(days: 30);

/// ... and at most this many rows (the oldest broadcasts go first).
const int kMaxMessageRows = 20000;

/// The Messages app's [MessageStore] on SQLite (messages spec §8.1-8.2), in
/// its own file (`<support>/messages.db`) so "Clear history" is a file
/// delete and the charge/trip log keeps its own retention. Same approach as
/// cart_log's store: package:sqlite3 (synchronous FFI), WAL with
/// `synchronous=NORMAL`, `user_version` migrations.
///
/// `MeshService` is its only writer; the UI reads it as a `MessageView`.
class SqliteMessageStore implements MessageStore {
  SqliteMessageStore._(this._db, DateTime Function() clock) : _now = clock {
    _migrate();
    prune();
  }

  /// Opens (or creates) the database at [path].
  factory SqliteMessageStore.open(String path, {DateTime Function()? clock}) =>
      SqliteMessageStore._(sqlite3.open(path), clock ?? DateTime.now);

  /// A throwaway in-memory database (tests).
  factory SqliteMessageStore.memory({DateTime Function()? clock}) =>
      SqliteMessageStore._(sqlite3.openInMemory(), clock ?? DateTime.now);

  static const schemaVersion = 2;

  final Database _db;
  final DateTime Function() _now;
  final _changes = StreamController<void>.broadcast(sync: true);
  bool _closed = false;

  void _migrate() {
    _db.execute('PRAGMA journal_mode=WAL');
    _db.execute('PRAGMA synchronous=NORMAL');
    final version = _db.userVersion;
    if (version >= schemaVersion) return;
    _db.execute('BEGIN IMMEDIATE');
    try {
      if (version == 0) _createV1();
      _db.execute(
          'ALTER TABLE messages ADD COLUMN heard INTEGER NOT NULL DEFAULT 0');
      _db.userVersion = schemaVersion;
      _db.execute('COMMIT');
    } on Object {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  void _createV1() {
    // Times in epoch ms.
    _db.execute('''
      CREATE TABLE IF NOT EXISTS messages(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        conv TEXT NOT NULL,
        dir TEXT NOT NULL,
        peer TEXT,
        body TEXT NOT NULL,
        at INTEGER NOT NULL,
        at_approx INTEGER NOT NULL DEFAULT 0,
        state TEXT,
        hint TEXT,
        seq INTEGER,
        box TEXT,
        epoch INTEGER NOT NULL DEFAULT 0,
        rec INTEGER)''');
    // A record is stored once per box boot (rec IS NULL rows never clash).
    _db.execute('CREATE UNIQUE INDEX IF NOT EXISTS messages_rec '
        'ON messages(box, epoch, rec)');
    _db.execute(
        'CREATE INDEX IF NOT EXISTS messages_conv_at ON messages(conv, at)');
    _db.execute('''
      CREATE TABLE IF NOT EXISTS conversations(
        conv TEXT PRIMARY KEY,
        last_read_at INTEGER,
        draft TEXT,
        muted INTEGER NOT NULL DEFAULT 0)''');
    _db.execute('''
      CREATE TABLE IF NOT EXISTS petnames(
        node TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        starred INTEGER NOT NULL DEFAULT 0,
        updated_at INTEGER NOT NULL)''');
    _db.execute('''
      CREATE TABLE IF NOT EXISTS sync(
        box TEXT PRIMARY KEY,
        epoch INTEGER NOT NULL,
        cursor INTEGER NOT NULL,
        high_water INTEGER NOT NULL)''');
  }

  /// Drops what is past the retention rules (§8.7): broadcasts after 30
  /// days, DMs after a year, then the oldest rows past [kMaxMessageRows]
  /// (broadcasts first). Run at start-up.
  void prune() {
    final now = _now();
    final bc = now.subtract(kKeepBroadcasts).millisecondsSinceEpoch;
    final dm = now.subtract(kKeepDms).millisecondsSinceEpoch;
    _db.execute(
        'DELETE FROM messages WHERE conv = ? AND at < ?', [kEveryone, bc]);
    _db.execute("DELETE FROM messages WHERE conv LIKE 'dm:%' AND at < ?", [dm]);
    var over = _count() - kMaxMessageRows;
    if (over <= 0) return;
    _db.execute('''
      DELETE FROM messages WHERE id IN (
        SELECT id FROM messages WHERE conv = ? ORDER BY at LIMIT ?)''',
        [kEveryone, over]);
    over = _count() - kMaxMessageRows;
    if (over <= 0) return;
    _db.execute('''
      DELETE FROM messages WHERE id IN (
        SELECT id FROM messages ORDER BY at LIMIT ?)''', [over]);
  }

  int _count() =>
      _db.select('SELECT COUNT(*) AS n FROM messages').first['n'] as int;

  /// Every message row gone ("Clear history"); names and sync stay.
  void clearHistory() {
    _db.execute('DELETE FROM messages');
    _db.execute('UPDATE conversations SET last_read_at = NULL');
    _changed();
  }

  void _changed() {
    if (!_changes.isClosed) _changes.add(null);
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _changes.close();
    _db.dispose();
  }

  // ---- rows ---------------------------------------------------------------

  static int _ms(DateTime t) => t.millisecondsSinceEpoch;
  static DateTime _at(Object? ms) =>
      DateTime.fromMillisecondsSinceEpoch(ms! as int);

  static MeshMessage _row(Row r) => MeshMessage(
        id: r['id'] as int,
        conv: r['conv'] as String,
        dir: MessageDir.values.byName(r['dir'] as String),
        peer: r['peer'] as String?,
        body: r['body'] as String,
        at: _at(r['at']),
        atApprox: r['at_approx'] == 1,
        state: switch (r['state']) {
          final String s => SendState.values.asNameMap()[s],
          _ => null,
        },
        hint: r['hint'] as String?,
        seq: r['seq'] as int?,
        box: r['box'] as String?,
        epoch: r['epoch'] as int,
        rec: r['rec'] as int?,
      );

  @override
  Stream<void> get changes => _changes.stream;

  @override
  InboxSync? sync(String box) {
    final r = _db.select('SELECT * FROM sync WHERE box = ?', [box]);
    if (r.isEmpty) return null;
    final s = r.first;
    return InboxSync(
        box: box,
        epoch: s['epoch'] as int,
        cursor: s['cursor'] as int,
        highWater: s['high_water'] as int);
  }

  @override
  void setSync(InboxSync s) => _db.execute(
      'INSERT OR REPLACE INTO sync(box, epoch, cursor, high_water) '
      'VALUES(?, ?, ?, ?)',
      [s.box, s.epoch, s.cursor, s.highWater]);

  @override
  int add(MeshMessage m) {
    _db.execute(
        'INSERT OR IGNORE INTO messages(conv, dir, peer, body, at, at_approx, '
        'state, hint, seq, box, epoch, rec) '
        'VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
        [
          m.conv,
          m.dir.name,
          m.peer,
          m.body,
          _ms(m.at),
          m.atApprox ? 1 : 0,
          m.state?.name,
          m.hint,
          m.seq,
          m.box,
          m.epoch,
          // Only inbound records are unique per box boot.
          m.dir == MessageDir.inbound ? m.rec : null,
        ]);
    if (_db.updatedRows == 0) return 0;
    final id = _db.lastInsertRowId;
    _changed();
    return id;
  }

  @override
  void update(int id, {SendState? state, int? seq, String? hint}) {
    if (state == null && seq == null && hint == null) return;
    _db.execute(
        'UPDATE messages SET state = COALESCE(?, state), '
        'seq = COALESCE(?, seq), hint = COALESCE(?, hint) WHERE id = ?',
        [state?.name, seq, hint, id]);
    if (_db.updatedRows > 0) _changed();
  }

  @override
  bool hasSimilar(
      {required String conv,
      required String? peer,
      required String body,
      required DateTime around,
      Duration within = const Duration(minutes: 2)}) {
    final r = _db.select(
        'SELECT 1 FROM messages WHERE dir = ? AND conv = ? AND peer IS ? '
        'AND body = ? AND at BETWEEN ? AND ? LIMIT 1',
        [
          MessageDir.inbound.name,
          conv,
          peer,
          body,
          _ms(around.subtract(within)),
          _ms(around.add(within)),
        ]);
    return r.isNotEmpty;
  }

  @override
  List<MeshMessage> outbound({SendState? state}) => [
        for (final r in _db.select(
            'SELECT * FROM messages WHERE dir = ? '
            '${state == null ? '' : 'AND state = ? '}ORDER BY at, id',
            [MessageDir.outbound.name, if (state != null) state.name]))
          _row(r)
      ];

  @override
  MeshMessage? outboundBySeq(String peer, int seq) {
    final r = _db.select(
        'SELECT * FROM messages WHERE dir = ? AND peer = ? AND seq = ? '
        'ORDER BY id DESC LIMIT 1',
        [MessageDir.outbound.name, peer, seq]);
    return r.isEmpty ? null : _row(r.first);
  }

  @override
  void setLastRead(String conv, DateTime through) {
    final was = _conv(conv)?['last_read_at'] as int?;
    if (was != null && _ms(through) <= was) return;
    _db.execute(
        'INSERT INTO conversations(conv, last_read_at) VALUES(?, ?) '
        'ON CONFLICT(conv) DO UPDATE SET last_read_at = excluded.last_read_at',
        [conv, _ms(through)]);
    _changed();
  }

  @override
  void markMessageRead(int id) {
    _db.execute(
        'UPDATE messages SET heard = 1 WHERE id = ? AND dir = ? AND heard = 0',
        [id, MessageDir.inbound.name]);
    if (_db.updatedRows > 0) _changed();
  }

  @override
  bool isUnread(MeshMessage m) => _db.select('''
      SELECT 1 FROM messages m LEFT JOIN conversations c ON c.conv = m.conv
      WHERE m.id = ? AND m.dir = ? AND m.heard = 0
        AND (c.last_read_at IS NULL OR m.at > c.last_read_at)''',
      [m.id, MessageDir.inbound.name]).isNotEmpty;

  @override
  List<MeshMessage> unreadForHear(String conv, {int limit = 5}) {
    if (limit <= 0) return const [];
    final rows = _db.select('''
      SELECT m.* FROM messages m
      LEFT JOIN conversations c ON c.conv = m.conv
      WHERE m.conv = ? AND m.dir = ? AND m.heard = 0
        AND (c.last_read_at IS NULL OR m.at > c.last_read_at)
        AND (m.conv != ? OR EXISTS (
          SELECT 1 FROM petnames p WHERE p.node = UPPER(m.peer)))
      ORDER BY m.at, m.id LIMIT ?''',
        [conv, MessageDir.inbound.name, kEveryone, limit]);
    return [for (final r in rows) _row(r)];
  }

  Row? _conv(String conv) {
    final r = _db.select('SELECT * FROM conversations WHERE conv = ?', [conv]);
    return r.isEmpty ? null : r.first;
  }

  @override
  void setPetname(Petname p) {
    _db.execute(
        'INSERT OR REPLACE INTO petnames(node, name, starred, updated_at) '
        'VALUES(?, ?, ?, ?)',
        [p.node.toUpperCase(), p.name, p.starred ? 1 : 0, _ms(_now())]);
    _changed();
  }

  @override
  void removePetname(String node) {
    _db.execute('DELETE FROM petnames WHERE node = ?', [node.toUpperCase()]);
    if (_db.updatedRows > 0) _changed();
  }

  @override
  void setDraft(String conv, String? draft) {
    final d = draft == null || draft.isEmpty ? null : draft;
    _db.execute(
        'INSERT INTO conversations(conv, draft) VALUES(?, ?) '
        'ON CONFLICT(conv) DO UPDATE SET draft = excluded.draft',
        [conv, d]);
    _changed();
  }

  // ---- reads --------------------------------------------------------------

  int _unread(String conv, int? lastRead) => _db.select(
      'SELECT COUNT(*) AS n FROM messages WHERE conv = ? AND dir = ? '
      'AND heard = 0 AND at > ?',
      [conv, MessageDir.inbound.name, lastRead ?? -1]).first['n'] as int;

  @override
  List<Conversation> conversations() => [
        for (final r in _db.select('''
            SELECT m.conv, MAX(m.at) AS last_at, c.last_read_at, c.draft,
                   COALESCE(c.muted, 0) AS muted
            FROM messages m LEFT JOIN conversations c ON c.conv = m.conv
            GROUP BY m.conv ORDER BY last_at DESC'''))
          Conversation(
              conv: r['conv'] as String,
              lastAt: _at(r['last_at']),
              lastReadAt:
                  r['last_read_at'] == null ? null : _at(r['last_read_at']),
              draft: r['draft'] as String?,
              muted: r['muted'] == 1,
              unread: _unread(r['conv'] as String, r['last_read_at'] as int?)),
      ];

  /// The draft kept for [conv] (also for a conversation with no rows yet).
  String? draft(String conv) => _conv(conv)?['draft'] as String?;

  @override
  List<MeshMessage> thread(String conv, {int? beforeId, int limit = 50}) {
    final rows = _db.select(
        'SELECT * FROM messages WHERE conv = ? '
        '${beforeId == null ? '' : 'AND id < ? '}'
        'ORDER BY at DESC, id DESC LIMIT ?',
        [conv, if (beforeId != null) beforeId, limit]);
    return [for (final r in rows) _row(r)].reversed.toList();
  }

  @override
  MeshMessage? message(int id) {
    final r = _db.select('SELECT * FROM messages WHERE id = ?', [id]);
    return r.isEmpty ? null : _row(r.first);
  }

  int _unreadWhere(String where) => _db.select('''
      SELECT COUNT(*) AS n FROM messages m
      LEFT JOIN conversations c ON c.conv = m.conv
      WHERE m.dir = ? AND m.heard = 0 AND $where AND m.at > COALESCE(c.last_read_at, -1)''',
      [MessageDir.inbound.name]).first['n'] as int;

  @override
  int get unreadDms => _unreadWhere("m.conv LIKE 'dm:%'");

  @override
  int get unreadBroadcast => _unreadWhere("m.conv = '$kEveryone'");

  static Petname _pet(Row r) =>
      Petname(r['node'] as String, r['name'] as String,
          starred: r['starred'] == 1);

  @override
  Petname? petname(String node) {
    final r = _db
        .select('SELECT * FROM petnames WHERE node = ?', [node.toUpperCase()]);
    return r.isEmpty ? null : _pet(r.first);
  }

  @override
  List<Petname> get petnames => [
        for (final r in _db.select('SELECT * FROM petnames ORDER BY name'))
          _pet(r)
      ];
}
