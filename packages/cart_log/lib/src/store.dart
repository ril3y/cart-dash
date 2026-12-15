import 'dart:convert';

import 'package:vehicle_bus/vehicle_bus.dart';

import 'history.dart';
import 'model.dart';
import 'pack_epoch.dart';
import 'setup_commit.dart';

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

  /// Closes the session and claims its terminal observation atomically. A
  /// replay already claimed by another session only establishes a stop.
  SessionRecord closeWithOutcome(SessionRecord closed, DateTime outcomeAt,
      {double? endSoc});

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

  /// Replaces the session's metrics, and takes it off [pendingSummaries].
  void putMetrics(int session, Map<String, double> metrics,
      {required int version});
  Map<String, double> metrics(int session);

  /// Sessions closed (by a detector, or by a setup commit) and not yet
  /// summarized, oldest first. Queued in the transaction that closes the
  /// session, so a crash or an ended lease loses none.
  List<int> pendingSummaries();

  /// Takes [session] off [pendingSummaries] without metrics (no analyzer
  /// for its type).
  void dropPendingSummary(int session);

  String? historyCursor(HistoryScope scope);
  int historyIgnored(HistoryScope scope);
  List<StoredCharge> historyRecords({HistoryScope? scope, bool? simulated});
  List<HistoryGap> historyGaps({HistoryScope? scope, bool? simulated});
  List<HistoryScope> pendingHistoryScopes();

  /// Compare the expected cursor and commit records, links, coverage and
  /// the next cursor together. A replay or stale reader returns false.
  bool applyHistoryBatch(HistoryScope scope, String? expectedCursor,
      HistoryBatch batch, DateTime now);
  bool reconcileHistory(HistoryScope scope);

  /// [scope]'s device clock checks, oldest first.
  List<DeviceClockCheck> clockChecks(HistoryScope scope);

  /// Keeps [check] (unless it repeats the newest one, [clockCheckIsNew])
  /// and re-plans [scope]'s records with it. True when anything changed.
  bool addClockCheck(HistoryScope scope, DeviceClockCheck check);

  /// Row counts (diagnostics).
  ({int samples, int sessions, int signals}) counts();

  /// The pack epoch in force now (the newest).
  PackEpoch currentPack();

  /// Every pack epoch, oldest first; never empty.
  List<PackEpoch> packEpochs();

  /// The pack epoch session [sessionId] was recorded in.
  PackEpoch epochOfSession(int sessionId);

  /// Records the calibration of the current epoch if none is recorded yet
  /// (the first launch with epochs fills in what the old build ran with).
  /// Returns whether it wrote. Never starts a new epoch.
  bool fillPackCalibration(Map<String, Object?> calibration);

  /// A new lease for a set of writers (a session log, its detectors,
  /// recorder and history reader). Every earlier lease ends.
  LogLease lease();

  /// Runs [write] in one transaction with a check that [lease] is still
  /// current; throws [StaleLease] (writing nothing) when it is not.
  T writeUnder<T>(LogLease lease, T Function() write);

  /// The committed setup, or null before the first commit.
  CommittedSetup? committedSetup();

  /// Commits a setup change, with its pack epoch and carried state, in one
  /// transaction (see [SetupRequest], [SetupEffect]). Idempotent per op id.
  SetupReceipt commitSetup(SetupRequest request, SetupClassifier classify);

  /// Saved state of the current projection generation (estimate, trip
  /// since charge, learned Wh/mi ...), by name.
  Map<String, String?> packState();
  void putPackState(Map<String, String?> values);

  /// Cart-wide saved state (odometer, lifetime totals).
  Map<String, String?> cartState();
  void putCartState(Map<String, String?> values);

  void close();
}

/// In memory (tests, goldens, and the fallback when no database opens).
class MemoryLogStore implements LogStore {
  final _samples = <SampleRow>[];
  final _sessions = <int, SessionRecord>{};
  final _sessionEpoch = <int, int>{};
  final _outcomes = <(int, int, bool, int), int>{};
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
    _sessionEpoch[r.id!] = currentPack().seq;
    return r;
  }

  @override
  void updateSession(SessionRecord s) {
    final was = _sessions[s.id!];
    if (was != null && was.isOpen && !s.isOpen) _pending.add(s.id!);
    _sessions[s.id!] = s;
  }

  final _pending = <int>{};

  @override
  List<int> pendingSummaries() => List.of(_pending);

  @override
  void dropPendingSummary(int session) => _pending.remove(session);

  @override
  SessionRecord closeWithOutcome(SessionRecord closed, DateTime outcomeAt,
      {double? endSoc}) {
    final own = closed.sim
        ? (install: 0, binding: 0)
        : epochOfSession(closed.id!).owner;
    final key = (
      own.install,
      own.binding,
      closed.sim,
      outcomeAt.microsecondsSinceEpoch
    );
    final owner = _outcomes.putIfAbsent(key, () => closed.id!);
    final result = owner == closed.id
        ? closed.copyWith(outcomeAt: outcomeAt, endSoc: endSoc)
        : closed.copyWith(endReason: EndReasons.stopped);
    updateSession(result);
    return result;
  }

  @override
  void deleteSession(int id) {
    _sessions.remove(id);
    _history.updateAll((_, r) =>
        r.sessionId == id ? r.classified(HistoryDisposition.unresolved) : r);
    _outcomes.removeWhere((_, owner) => owner == id);
    _metrics.remove(id);
    _pending.remove(id);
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
      {required int version}) {
    _metrics[session] = Map.of(metrics);
    _pending.remove(session);
  }

  @override
  Map<String, double> metrics(int session) => Map.of(_metrics[session] ?? {});

  final _history = <(HistoryScope, String), StoredCharge>{};
  final _cursors = <HistoryScope, String>{};
  final _ignored = <HistoryScope, int>{};
  final _gaps = <HistoryGap>[];

  @override
  String? historyCursor(HistoryScope scope) => _cursors[scope];

  @override
  int historyIgnored(HistoryScope scope) => _ignored[scope] ?? 0;

  @override
  List<StoredCharge> historyRecords({HistoryScope? scope, bool? simulated}) =>
      sortedHistory(_history.values.toList().reversed.where((r) =>
          (scope == null || scope == r.scope) &&
          (simulated == null || r.scope.simulated == simulated)));

  @override
  List<HistoryGap> historyGaps({HistoryScope? scope, bool? simulated}) =>
      _gaps.reversed
          .where((g) =>
              (scope == null || scope == g.scope) &&
              (simulated == null || g.scope.simulated == simulated))
          .toList();

  @override
  List<HistoryScope> pendingHistoryScopes() => {
        for (final r in _history.values)
          if (r.disposition == HistoryDisposition.pending) r.scope
      }.toList();

  @override
  bool applyHistoryBatch(HistoryScope scope, String? expectedCursor,
      HistoryBatch batch, DateTime now) {
    if (_cursors[scope] != expectedCursor ||
        expectedCursor == batch.nextCursor) {
      return false;
    }
    final existing = historyRecords(scope: scope);
    final seen = {for (final r in existing) r.charge.recordId};
    final additions = <StoredCharge>[];
    for (final c in batch.records) {
      if (c.device != scope.device) {
        throw ArgumentError('Unexpected history device ${c.device}');
      }
      if (!seen.add(c.recordId)) continue;
      // Validate and snapshot the raw JSON before mutating any store state.
      final raw = jsonDecode(jsonEncode(c.raw),
          reviver: (_, value) => switch (value) {
                final Map<String, dynamic> m =>
                  Map<String, Object?>.unmodifiable(m),
                final List<dynamic> l => List<Object?>.unmodifiable(l),
                _ => value,
              }) as Map<String, Object?>;
      final charge = PastCharge(
          device: c.device,
          recordId: c.recordId,
          order: c.order,
          outcome: c.outcome,
          endedAt: c.endedAt,
          time: c.time,
          duration: c.duration,
          ampHours: c.ampHours,
          ah: c.ah,
          startVolts: c.startVolts,
          endVolts: c.endVolts,
          reason: c.reason,
          raw: raw,
          era: c.era);
      additions.add(StoredCharge(
          scope: scope,
          charge: charge,
          importedAt: now,
          coverage: batch.coverage,
          disposition: HistoryDisposition.unresolved));
    }
    final changes = planHistory(this, scope, existing, additions);
    if (batch.coverage == HistoryCoverage.gap) {
      final prior = _history.values.where((r) => r.scope == scope).lastOrNull;
      _gaps.add(HistoryGap(
          scope: scope,
          detectedAt: now,
          afterCursor: expectedCursor,
          afterRecordId: prior?.charge.recordId));
    }
    for (final row in changes) {
      _history[(scope, row.charge.recordId)] = row;
    }
    _cursors[scope] = batch.nextCursor;
    _ignored[scope] = historyIgnored(scope) + batch.ignored;
    return true;
  }

  final _checks = <HistoryScope, List<DeviceClockCheck>>{};

  @override
  List<DeviceClockCheck> clockChecks(HistoryScope scope) =>
      List.unmodifiable(_checks[scope] ?? const []);

  @override
  bool addClockCheck(HistoryScope scope, DeviceClockCheck check) {
    final list = _checks.putIfAbsent(scope, () => []);
    if (!clockCheckIsNew(list.lastOrNull, check)) return false;
    list.add(check);
    if (list.length > kMaxClockChecks) list.removeAt(0);
    reconcileHistory(scope);
    return true;
  }

  @override
  bool reconcileHistory(HistoryScope scope) {
    final changes = planHistory(this, scope, historyRecords(scope: scope), []);
    for (final row in changes) {
      _history[(scope, row.charge.recordId)] = row;
    }
    return changes.isNotEmpty;
  }

  @override
  ({int samples, int sessions, int signals}) counts() => (
        samples: _samples.length,
        sessions: _sessions.length,
        signals: _samples.map((s) => s.key).toSet().length
      );

  final _epochs = <PackEpoch>[PackEpoch.first];

  @override
  PackEpoch currentPack() => _epochs.last;

  @override
  List<PackEpoch> packEpochs() => List.unmodifiable(_epochs);

  @override
  PackEpoch epochOfSession(int sessionId) {
    final seq = _sessionEpoch[sessionId];
    if (seq == null) throw ArgumentError('No session $sessionId');
    return _epochs.firstWhere((e) => e.seq == seq);
  }

  @override
  bool fillPackCalibration(Map<String, Object?> calibration) {
    if (_epochs.last.calibration != null) return false;
    _epochs[_epochs.length - 1] =
        _epochs.last.copyWith(calibration: Map.unmodifiable(calibration));
    return true;
  }

  int _leaseGen = 0;

  @override
  LogLease lease() => LogLease(++_leaseGen, currentPack().seq, null);

  @override
  T writeUnder<T>(LogLease lease, T Function() write) {
    if (lease.gen != _leaseGen) throw StaleLease(lease, _leaseGen);
    return write();
  }

  /// A log in memory keeps no setup: changes that need the log file wait
  /// for it.
  @override
  CommittedSetup? committedSetup() => null;

  @override
  SetupReceipt commitSetup(SetupRequest request, SetupClassifier classify) =>
      throw const SetupBlocked('the log file is not available');

  final _packState = <String, String?>{};
  final _cartState = <String, String?>{};

  @override
  Map<String, String?> packState() => Map.of(_packState);

  @override
  void putPackState(Map<String, String?> values) => _packState.addAll(values);

  @override
  Map<String, String?> cartState() => Map.of(_cartState);

  @override
  void putCartState(Map<String, String?> values) => _cartState.addAll(values);

  @override
  void close() {}
}
