import 'model.dart';

/// Where samples, sessions and metrics live. Synchronous: SQLite through
/// FFI is synchronous, writes are a few rows every few seconds, and a
/// synchronous API keeps the recorder's ordering trivial.
///
/// Tables (SQLite): `signals` (key, unit), `samples` (t, signal, value,
/// text), `sessions`, `metrics` (session, name, value, version).
abstract interface class LogStore {
  /// Makes sure [key] is in `signals`, with its [unit] (from the bus
  /// registry) the first time.
  void registerSignal(String key, {String? unit});

  /// Appends samples in one transaction.
  void addSamples(List<SampleRow> rows);

  /// Inserts [s] and returns it with its id.
  SessionRecord insertSession(SessionRecord s);
  void updateSession(SessionRecord s);

  /// Removes a session and its metrics (a trip too short to keep). Its
  /// samples stay: they are a time span of shared signals, not owned rows.
  void deleteSession(int id);
  SessionRecord? session(int id);

  /// The newest session of [type] still open (to resume after a restart).
  SessionRecord? openSession(String type, {required bool sim});

  /// The newest session of [type], open or closed.
  SessionRecord? latestSession(String type, {required bool sim});

  /// Newest first.
  List<SessionRecord> sessions(String type,
      {required bool sim, int limit = 200});

  /// Samples of [keys] in [from]..[to] (inclusive), oldest first.
  Map<String, List<SamplePoint>> samples(
      Iterable<String> keys, DateTime from, DateTime to);

  /// Replaces the session's metrics.
  void putMetrics(int session, Map<String, double> metrics,
      {required int version});
  Map<String, double> metrics(int session);

  /// Row counts (diagnostics).
  ({int samples, int sessions, int signals}) counts();

  void close();
}

/// In memory (tests, goldens, and the fallback when no database opens).
class MemoryLogStore implements LogStore {
  final _samples = <SampleRow>[];
  final _sessions = <int, SessionRecord>{};
  final _metrics = <int, Map<String, double>>{};
  int _nextId = 1;
  final units = <String, String?>{};

  @override
  void registerSignal(String key, {String? unit}) =>
      units.putIfAbsent(key, () => unit);

  @override
  void addSamples(List<SampleRow> rows) => _samples.addAll(rows);

  @override
  SessionRecord insertSession(SessionRecord s) {
    final r = s.copyWith(id: _nextId++);
    _sessions[r.id!] = r;
    return r;
  }

  @override
  void updateSession(SessionRecord s) => _sessions[s.id!] = s;

  @override
  void deleteSession(int id) {
    _sessions.remove(id);
    _metrics.remove(id);
  }

  @override
  SessionRecord? session(int id) => _sessions[id];

  Iterable<SessionRecord> _of(String type, bool sim) {
    final l =
        _sessions.values.where((s) => s.type == type && s.sim == sim).toList()
          ..sort((a, b) {
            final c = b.startedAt.compareTo(a.startedAt);
            return c != 0 ? c : b.id!.compareTo(a.id!);
          });
    return l;
  }

  @override
  SessionRecord? openSession(String type, {required bool sim}) {
    for (final s in _of(type, sim)) {
      if (s.isOpen) return s;
    }
    return null;
  }

  @override
  SessionRecord? latestSession(String type, {required bool sim}) {
    final l = _of(type, sim);
    return l.isEmpty ? null : l.first;
  }

  @override
  List<SessionRecord> sessions(String type,
          {required bool sim, int limit = 200}) =>
      _of(type, sim).take(limit).toList();

  @override
  Map<String, List<SamplePoint>> samples(
      Iterable<String> keys, DateTime from, DateTime to) {
    final want = keys.toSet();
    final out = {for (final k in want) k: <SamplePoint>[]};
    final sorted = [
      for (final r in _samples)
        if (want.contains(r.key) && !r.at.isBefore(from) && !r.at.isAfter(to)) r
    ]..sort((a, b) => a.at.compareTo(b.at));
    for (final r in sorted) {
      out[r.key]!.add(SamplePoint(r.at, value: r.value, text: r.text));
    }
    return out;
  }

  @override
  void putMetrics(int session, Map<String, double> metrics,
          {required int version}) =>
      _metrics[session] = Map.of(metrics);

  @override
  Map<String, double> metrics(int session) => Map.of(_metrics[session] ?? {});

  @override
  ({int samples, int sessions, int signals}) counts() => (
        samples: _samples.length,
        sessions: _sessions.length,
        signals: _samples.map((s) => s.key).toSet().length
      );

  @override
  void close() {}
}
