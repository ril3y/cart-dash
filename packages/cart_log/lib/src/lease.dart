import 'package:vehicle_bus/vehicle_bus.dart';

import 'history.dart';
import 'model.dart';
import 'pack_epoch.dart';
import 'setup_commit.dart';
import 'store.dart';

/// [inner] as one set of writers sees it: every write runs under [held],
/// checked in its own transaction, and throws [StaleLease] (writing
/// nothing) once a setup commit or a newer lease has ended it. Reads pass
/// through. The signal dictionary is cart-wide and not leased.
class LeasedLogStore implements LogStore {
  LeasedLogStore(this.inner) : held = inner.lease();

  final LogStore inner;

  /// The lease these writes run under.
  final LogLease held;

  T _w<T>(T Function() write) => inner.writeUnder(held, write);

  // ---- leased writes -------------------------------------------------

  @override
  void addSamples(List<SampleRow> rows, {DateTime? acquiredAt}) =>
      _w(() => inner.addSamples(rows, acquiredAt: acquiredAt));

  @override
  SessionRecord insertSession(SessionRecord s) =>
      _w(() => inner.insertSession(s));

  @override
  void updateSession(SessionRecord s) => _w(() => inner.updateSession(s));

  @override
  SessionRecord closeWithOutcome(SessionRecord closed, DateTime outcomeAt,
          {double? endSoc}) =>
      _w(() => inner.closeWithOutcome(closed, outcomeAt, endSoc: endSoc));

  @override
  void deleteSession(int id) => _w(() => inner.deleteSession(id));

  @override
  void putMetrics(int session, Map<String, double> metrics,
          {required int version}) =>
      _w(() => inner.putMetrics(session, metrics, version: version));

  @override
  void dropPendingSummary(int session) =>
      _w(() => inner.dropPendingSummary(session));

  @override
  List<int> pendingSummaries() => inner.pendingSummaries();

  @override
  bool applyHistoryBatch(HistoryScope scope, String? expectedCursor,
          HistoryBatch batch, DateTime now) =>
      _w(() => inner.applyHistoryBatch(scope, expectedCursor, batch, now));

  @override
  bool reconcileHistory(HistoryScope scope) =>
      _w(() => inner.reconcileHistory(scope));

  @override
  bool addClockCheck(HistoryScope scope, DeviceClockCheck check) =>
      _w(() => inner.addClockCheck(scope, check));

  @override
  bool fillPackCalibration(Map<String, Object?> calibration) =>
      _w(() => inner.fillPackCalibration(calibration));

  @override
  void putPackState(Map<String, String?> values) =>
      _w(() => inner.putPackState(values));

  @override
  void putCartState(Map<String, String?> values) =>
      _w(() => inner.putCartState(values));

  // ---- not for leased writers ------------------------------------------

  /// A setup is committed by the setup editor on the store itself, never
  /// by a leased writer.
  @override
  SetupReceipt commitSetup(SetupRequest request, SetupClassifier classify) =>
      throw UnsupportedError('Commit a setup on the store, not a lease');

  // ---- pass-through ----------------------------------------------------

  @override
  void registerSignal(String key, {String? unit}) =>
      inner.registerSignal(key, unit: unit);

  @override
  SessionRecord? session(int id) => inner.session(id);

  @override
  SessionRecord? openSession(String type, {required bool sim}) =>
      inner.openSession(type, sim: sim);

  @override
  SessionRecord? latestSession(String type, {required bool sim}) =>
      inner.latestSession(type, sim: sim);

  @override
  List<SessionRecord> sessions(String type,
          {required bool sim, int limit = 200}) =>
      inner.sessions(type, sim: sim, limit: limit);

  @override
  SessionSamples sessionSamples(SessionRecord s, Iterable<String> keys) =>
      inner.sessionSamples(s, keys);

  @override
  Map<String, List<SamplePoint>> samples(
          Iterable<String> keys, DateTime from, DateTime to) =>
      inner.samples(keys, from, to);

  @override
  Map<String, double> metrics(int session) => inner.metrics(session);

  @override
  String? historyCursor(HistoryScope scope) => inner.historyCursor(scope);

  @override
  int historyIgnored(HistoryScope scope) => inner.historyIgnored(scope);

  @override
  List<StoredCharge> historyRecords({HistoryScope? scope, bool? simulated}) =>
      inner.historyRecords(scope: scope, simulated: simulated);

  @override
  List<HistoryGap> historyGaps({HistoryScope? scope, bool? simulated}) =>
      inner.historyGaps(scope: scope, simulated: simulated);

  @override
  List<SessionRecord> historySessions(HistoryScope scope) =>
      inner.historySessions(scope);

  @override
  List<HistoryScope> pendingHistoryScopes() => inner.pendingHistoryScopes();

  @override
  List<DeviceClockCheck> clockChecks(HistoryScope scope) =>
      inner.clockChecks(scope);

  @override
  ({int samples, int sessions, int signals}) counts() => inner.counts();

  @override
  PackEpoch currentPack() => inner.currentPack();

  @override
  List<PackEpoch> packEpochs() => inner.packEpochs();

  @override
  PackEpoch epochOfSession(int sessionId) => inner.epochOfSession(sessionId);

  @override
  CommittedSetup? committedSetup() => inner.committedSetup();

  @override
  ({bool edited, Set<String> fields}) setupEditHistory() =>
      inner.setupEditHistory();

  @override
  SetupReceipt? preflightSetup(SetupRequest request) =>
      inner.preflightSetup(request);

  @override
  Map<String, String?> packState() => inner.packState();

  @override
  Map<String, String?> cartState() => inner.cartState();

  /// A lease of its own would end this one: ask the store.
  @override
  LogLease lease() =>
      throw UnsupportedError('Take a new lease from the store itself');

  @override
  void checkLease(LogLease lease) => inner.checkLease(lease);

  @override
  T writeUnder<T>(LogLease lease, T Function() write) =>
      inner.writeUnder(lease, write);

  /// The store outlives its writers: closing a lease closes nothing.
  @override
  void close() {}
}
