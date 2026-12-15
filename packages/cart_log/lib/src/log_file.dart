// The app's log file, kept apart from the one older builds use.
//
// Builds before pack identities log to `cart_log.db`. This build logs to
// `cart_log2.db`, which no older build opens: an older build put back on
// the head unit keeps its own file and cannot change this one. On the
// first start of this build the old file is copied (read-only, a
// consistent snapshot including its WAL), migrated in a staging file with
// a rollback journal, checked from a fresh connection, synced and then
// renamed into place: the rename is the commit. The old file is never
// written, migrated or deleted.
//
// Downgrade, then upgrade again: what the older build recorded in the
// meantime stays in `cart_log.db` (readable for a manual export); it is
// not merged back.
//
// Power loss: the staged file is synced before the rename, but Dart has no
// directory sync, so the rename itself is durable only once the file
// system commits its metadata (not measured here). A power cut in that
// window after the very first start can undo the publish: the next start
// copies the legacy file again, and what was logged since is
// lost. A process kill does not: the rename is atomic.
import 'dart:io';

import 'package:sqlite3/sqlite3.dart';

import 'legacy_log_state.dart';
import 'sqlite_store.dart';

/// The log file this build owns.
const cartLogFile = 'cart_log2.db';

/// The log file of builds before pack identities (read once, never
/// written).
const legacyLogFile = 'cart_log.db';

/// The oldest and newest legacy schemas a first copy accepts.
const legacyVersions = (min: 1, max: 4);

/// Tables a published log must have (schema 5).
const _required = [
  'signals',
  'samples',
  'sessions',
  'metrics',
  'history_cursors',
  'history_records',
  'history_gaps',
  'history_clock_checks',
  'meta',
  'pack_epochs',
  'segments',
  'session_segments',
  'charge_claims',
  'setup_log',
  'pack_state',
  'cart_state',
  'cart_state_archive',
  'pending_summaries',
];

enum LogOrigin {
  /// [cartLogFile] was already there.
  existing,

  /// Made now from [legacyLogFile].
  migrated,

  /// Made now, empty (no legacy file, or one this build cannot import:
  /// [OpenedLog.note] says which).
  fresh,
}

class OpenedLog {
  const OpenedLog(this.store, this.origin, {this.note});
  final SqliteLogStore store;
  final LogOrigin origin;
  final String? note;
}

/// The log file exists but this build must not use it: written by a newer
/// build, not this build's log, or damaged. Its bytes are left as they
/// are and nothing is imported over it. Startup can then ask for recovery
/// before opening any hardware from a different default setup.
class LogRecoveryNeeded implements Exception {
  const LogRecoveryNeeded(this.path, this.reason);
  final String path;
  final String reason;

  @override
  String toString() => 'Log $path needs recovery: $reason';
}

/// A file could not be read just now (busy, locked, an I/O error, no
/// space): nothing was published; try again at the next start.
class LogUnavailable implements Exception {
  const LogUnavailable(this.path, this.reason);
  final String path;
  final String reason;

  @override
  String toString() => 'Log $path unavailable for now: $reason';
}

/// How long a read waits for another connection's lock by default.
const defaultBusyWait = Duration(seconds: 5);

/// Opens the app's log in [dir], making it on the first start.
///
/// One creator at a time, across processes and isolates: an exclusive
/// SQLite transaction on `<name>.init` (SQLite's own locks, which it
/// shares between connections in one process as well as across them). A
/// staging file left by a crash is discarded and redone. Any failure
/// before the rename leaves no published file and throws. [readLegacy] is
/// called only when creating the file, under that same creator lock.
/// With [requireReadableLegacy], an unreadable/unsupported legacy log or
/// an orphaned SQLite journal requires recovery instead of a fresh log.
OpenedLog openCartLog(String dir,
    {String name = cartLogFile,
    String legacy = legacyLogFile,
    DateTime Function()? clock,
    LegacyLogState Function()? readLegacy,
    bool requireReadableLegacy = false,
    Duration busyWait = defaultBusyWait}) {
  final path = '$dir/$name';
  final wait = busyWait.inMilliseconds;
  final guard = sqlite3.open('$path.init');
  try {
    final creatorWait = requireReadableLegacy
        ? wait
        : const Duration(minutes: 2).inMilliseconds;
    guard.execute('PRAGMA busy_timeout = $creatorWait');
    guard.execute('BEGIN EXCLUSIVE');
    try {
      if (File(path).existsSync()) {
        return OpenedLog(_openPublished(path, clock, wait), LogOrigin.existing);
      }
      final source = '$dir/$legacy';
      if (requireReadableLegacy) {
        // Recheck under the publication mutex: another startup may have
        // finished installing the log while this caller waited.
        _checkAbsentLog(path);
        if (!File(source).existsSync()) _checkAbsentLog(source);
      }
      return _create(
          path, source, legacy, clock, wait, readLegacy, requireReadableLegacy);
    } finally {
      guard.execute('ROLLBACK');
    }
  } finally {
    guard.dispose();
  }
}

/// A missing main file can still have a SQLite journal with recoverable
/// data. Refuse publication over it, or over a directory/dangling link.
void _checkAbsentLog(String path) {
  if (FileSystemEntity.typeSync(path, followLinks: false) !=
      FileSystemEntityType.notFound) {
    throw LogRecoveryNeeded(path, 'the log is not a readable file');
  }
  for (final suffix in ['-wal', '-shm', '-journal']) {
    if (FileSystemEntity.typeSync('$path$suffix', followLinks: false) !=
        FileSystemEntityType.notFound) {
      throw LogRecoveryNeeded(
          path, 'the log is missing but its SQLite journal remains');
    }
  }
}

OpenedLog _create(
    String path,
    String source,
    String legacyName,
    DateTime Function()? clock,
    int wait,
    LegacyLogState Function()? readLegacy,
    bool requireReadableLegacy) {
  final staging = '$path.staging';
  _remove(staging);
  var origin = LogOrigin.fresh;
  String? note;
  try {
    if (File(source).existsSync()) {
      switch (_probe(source, wait)) {
        case _Readable(:final version)
            when version >= legacyVersions.min && version <= legacyVersions.max:
          _copy(source, staging, wait);
          origin = LogOrigin.migrated;
        case _Readable(:final version):
          note = '$legacyName has schema $version, which this build does '
              'not import';
        case _Unreadable(:final reason):
          note = '$legacyName is not a readable log ($reason); not imported';
      }
    }
    if (requireReadableLegacy && note != null) {
      throw LogRecoveryNeeded(source, note);
    }
    SqliteLogStore.staging(staging, legacy: readLegacy?.call()).close();
    _verifyStaged(staging, wait);
    _sync(staging);
    File(staging).renameSync(path);
  } on Object {
    _remove(staging);
    rethrow;
  }
  return OpenedLog(_openPublished(path, clock, wait), origin, note: note);
}

/// Validates the published file without writing it, then opens it.
SqliteLogStore _openPublished(
    String path, DateTime Function()? clock, int wait) {
  final problem = _checkLog(path, wait);
  if (problem != null) throw LogRecoveryNeeded(path, problem);
  return SqliteLogStore.open(path, clock: clock);
}

/// What is wrong with [path] as this build's log, or null. Read-only.
/// A transient failure throws [LogUnavailable] instead.
String? _checkLog(String path, int wait) {
  final f = File(path);
  if (f.lengthSync() < 100) return 'empty or truncated file';
  final head = f.openSync()..setPositionSync(0);
  final magic = head.readSync(16);
  head.closeSync();
  if (String.fromCharCodes(magic) != 'SQLite format 3\u0000') {
    return 'not an SQLite file';
  }
  return _read(path, wait, (db) {
    final ok = db.select('PRAGMA quick_check').first.values.first;
    if (ok != 'ok') return 'damaged ($ok)';
    final v = db.userVersion;
    if (v > SqliteLogStore.schemaVersion) {
      return 'written by a newer build (schema $v, this build reads up to '
          '${SqliteLogStore.schemaVersion})';
    }
    if (v < 5) return "not this build's log (schema $v)";
    final tables = {
      for (final r
          in db.select("SELECT name FROM sqlite_master WHERE type = 'table'"))
        r['name'] as String
    };
    final missing = [
      for (final t in _required)
        if (!tables.contains(t)) t
    ];
    if (missing.isNotEmpty) return 'missing ${missing.join(', ')}';
    final shape = _shapeProblem(db);
    if (shape != null) return shape;
    if (db.select('SELECT 1 FROM pack_epochs WHERE seq = 1').isEmpty) {
      return 'no first pack epoch';
    }
    if (db.select("SELECT 1 FROM meta WHERE key = 'origin'").isEmpty) {
      return 'no origin';
    }
    for (final key in ['legacy_adoption', 'initial_projection']) {
      if (db.select('SELECT 1 FROM meta WHERE key = ? AND value IS NOT NULL',
          [key]).isEmpty) {
        return 'missing $key';
      }
    }
    return null;
  }, onUnreadable: (reason) => 'unreadable ($reason)');
}

/// Each table's columns as this build creates them: name, declared type,
/// NOT NULL and primary-key position. Taken from a fresh in-memory log,
/// so it follows the schema without a second copy to keep in step.
Map<String, Set<String>> _expectedShape() {
  final mem = sqlite3.openInMemory();
  try {
    SqliteLogStore.migrateForShape(mem);
    return {for (final t in _required) t: _columns(mem, t)};
  } finally {
    mem.dispose();
  }
}

Set<String> _columns(Database db, String table) {
  String column(Row r) {
    final type = (r['type'] as String).toUpperCase();
    return '${r['name']} $type notnull=${r['notnull']} pk=${r['pk']}';
  }

  return {for (final r in db.select('PRAGMA table_info($table)')) column(r)};
}

/// A table whose columns are not exactly this build's (name, type, NOT
/// NULL, key). The schema is private and versioned: an unexpected column
/// (one the store's inserts would not fill, say) is as wrong as a missing
/// one.
String? _shapeProblem(Database db) {
  for (final MapEntry(key: table, value: want) in _expectedShape().entries) {
    final have = _columns(db, table);
    final missing = want.difference(have), extra = have.difference(want);
    if (missing.isNotEmpty || extra.isNotEmpty) {
      return '$table differs from this build: '
          '${[
        for (final c in missing) 'missing $c',
        for (final c in extra) 'unexpected $c'
      ].join('; ')}';
    }
  }
  return null;
}

sealed class _Probe {}

class _Readable extends _Probe {
  _Readable(this.version);
  final int version;
}

class _Unreadable extends _Probe {
  _Unreadable(this.reason);
  final String reason;
}

/// The legacy file's schema, or why it cannot be read at all (not a
/// database, damaged). Busy, locked and I/O failures throw
/// [LogUnavailable]: they say nothing about the file.
_Probe _probe(String path, int wait) => _read<_Probe>(path, wait, (db) {
      final ok = db.select('PRAGMA quick_check').first.values.first;
      if (ok != 'ok') return _Unreadable('damaged: $ok');
      return _Readable(db.userVersion);
    }, onUnreadable: _Unreadable.new);

/// Runs [body] on a read-only connection. A file SQLite says is not a
/// database (or is corrupt) goes to [onUnreadable]; anything else it
/// cannot do now (busy, locked, I/O, no space, cannot open) throws
/// [LogUnavailable].
T _read<T>(String path, int wait, T Function(Database db) body,
    {required T Function(String reason) onUnreadable}) {
  Database? db;
  try {
    db = sqlite3.open(path, mode: OpenMode.readOnly);
    db.execute('PRAGMA busy_timeout = $wait');
    return body(db);
  } on SqliteException catch (e) {
    if (_isNotADatabase(e)) return onUnreadable(e.message);
    throw LogUnavailable(path, e.toString());
  } finally {
    db?.dispose();
  }
}

/// SQLITE_CORRUPT (11) and SQLITE_NOTADB (26): the bytes are not a usable
/// database. Every other failure may pass.
bool _isNotADatabase(SqliteException e) =>
    e.resultCode == 11 || e.resultCode == 26;

/// A consistent snapshot of [source] (its committed WAL included) into
/// [to], through a read-only connection.
void _copy(String source, String to, int wait) {
  final db = sqlite3.open(source, mode: OpenMode.readOnly);
  try {
    db.execute('PRAGMA busy_timeout = $wait');
    db.execute("VACUUM INTO '${to.replaceAll("'", "''")}'");
  } on SqliteException catch (e) {
    throw LogUnavailable(source, 'copy failed: $e');
  } finally {
    db.dispose();
  }
}

/// Checked from a fresh connection: everything [_checkLog] checks, foreign
/// keys and the whole-file integrity check, and a single file (rollback
/// journal, nothing beside it).
void _verifyStaged(String path, int wait) {
  final problem = _checkLog(path, wait);
  if (problem != null) throw StateError('Staged log: $problem');
  _read<void>(path, wait, (db) {
    final ok = db.select('PRAGMA integrity_check').first.values.first;
    if (ok != 'ok') throw StateError('Staged log failed integrity: $ok');
    final fk = db.select('PRAGMA foreign_key_check');
    if (fk.isNotEmpty) {
      throw StateError('Staged log has ${fk.length} foreign key violations');
    }
    final mode = db.select('PRAGMA journal_mode').first.values.first;
    if (mode != 'delete') throw StateError('Staged log is in $mode mode');
  }, onUnreadable: (reason) => throw StateError('Staged log: $reason'));
  for (final side in ['-wal', '-journal']) {
    if (File('$path$side').existsSync()) {
      throw StateError('Staged log left $path$side');
    }
  }
}

void _sync(String path) {
  final f = File(path).openSync(mode: FileMode.append);
  try {
    f.flushSync();
  } finally {
    f.closeSync();
  }
}

void _remove(String path) {
  for (final side in ['', '-journal', '-wal', '-shm']) {
    final f = File('$path$side');
    if (f.existsSync()) f.deleteSync();
  }
}
