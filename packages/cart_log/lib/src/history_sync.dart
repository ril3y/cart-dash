import 'dart:async';

import 'package:vehicle_bus/vehicle_bus.dart';

import 'history.dart';
import 'lease.dart';
import 'model.dart';
import 'setup_commit.dart';
import 'store.dart';

/// Most recent completed sync and failed read for one device history.
typedef HistorySyncStatus = ({
  DateTime? lastSuccess,
  DateTime? lastFailure,
  bool failed,
});

/// The result of an explicit request to pull every live source through its
/// last page. A timeout may leave a prefix of its pages safely committed.
enum HistoryPullResult { synced, syncedWithGap, timedOut, failed, retired }

enum _PageResult { done, more, disconnected, failed, retired }

class _Connection {
  _Connection(this.source) : _revision = source.revision;

  final ChargeHistorySource source;
  int _revision;
  int _generation = 0;
  int? caughtUpGeneration;

  // Remember every observed change, even if an opaque revision returns to
  // an earlier value while a read is outstanding.
  int observeRevision() {
    final next = source.revision;
    if (next != _revision) {
      _revision = next;
      _generation++;
    }
    return _generation;
  }

  DateTime? retryAt;
  int failures = 0;
  int completions = 0;
  int gaps = 0;
  bool activeHadGap = false;
  Future<_PageResult>? active;
}

/// Reads histories on connection and on device revision changes. All
/// work is driven by recorder ticks, including reconnects and retries.
class HistorySync {
  HistorySync(this.store, this.sources,
      {this.maxPagesPerTick = 4, this.pageSize = 50, this.log})
      : _binding = store.currentPack().historyKey,
        assert(maxPagesPerTick > 0),
        assert(pageSize > 0);

  final LogStore store;
  final String _binding;

  /// Durable history scope for this reader's binding. Sources describe a
  /// physical pack slot; the store supplies the installed binding's key.
  HistoryScope? scopeFor(ChargeHistorySource source) {
    final device = source.device;
    if (device == null) return null;
    return (
      device: device,
      pack:
          !source.simulated && source.pack == mainPack ? _binding : source.pack,
      simulated: source.simulated,
    );
  }

  final Iterable<ChargeHistorySource> sources;
  final int maxPagesPerTick;
  final int pageSize;
  final void Function(String message)? log;

  final _connections = <HistoryScope, _Connection>{};
  final _busyDevices = <String>{};
  final _busySources = Set<ChargeHistorySource>.identity();
  final _changes = StreamController<void>.broadcast();
  final _pendingOpen = <HistoryScope, int>{};
  bool _disposed = false;

  /// Its lease ended (a setup commit, or a newer reader took over): it
  /// reads and writes nothing more, for good.
  bool get retired => _retired;
  bool _retired = false;

  bool _retireOn(Object e) {
    if (e is! StaleLease && e is! RetiredHistoryBinding) return false;
    if (!_retired) {
      _retired = true;
      _stopPulls();
      log?.call('history: retired ($e)');
    }
    return true;
  }

  DateTime? _lastTick;

  final _pulls = <Completer<HistoryPullResult>>{};
  final _status = <HistoryScope, HistorySyncStatus>{};

  /// Absent until a read finishes or fails. Idle ticks never change it.
  HistorySyncStatus? status(HistoryScope scope) => _status[scope];

  void _noteAttempt(HistoryScope scope, {required bool failed}) {
    final old = _status[scope];
    _status[scope] = (
      lastSuccess: failed ? old?.lastSuccess : _lastTick,
      lastFailure: failed ? _lastTick : old?.lastFailure,
      failed: failed,
    );
    _changes.add(null);
  }

  Stream<void> get changes => _changes.stream;

  List<StoredCharge> records({bool? simulated}) =>
      store.historyRecords(simulated: simulated);

  List<HistoryGap> gaps({bool? simulated}) =>
      store.historyGaps(simulated: simulated);

  bool _canRead() {
    if (_disposed || _retired) return false;
    try {
      if (store case final LeasedLogStore leased) {
        leased.checkLease(leased.held);
      }
      if (_binding != store.currentPack().historyKey) {
        throw RetiredHistoryBinding(_binding);
      }
    } on Object catch (error) {
      if (!_retireOn(error)) log?.call('history writer check: $error');
      return false;
    }
    return true;
  }

  Future<void> tick(DateTime now) async {
    if (!_canRead()) return;
    final previousTick = _lastTick;
    _lastTick = now;
    if (previousTick != null && now.isBefore(previousTick)) {
      for (final connection in _connections.values) {
        connection.retryAt = null;
      }
    }

    _reconcilePending();
    if (_retired) return;
    final ready = <HistoryScope, ChargeHistorySource>{};
    for (final source in sources) {
      final origin = scopeFor(source);
      if (origin != null && source.ready) {
        ready.putIfAbsent(origin, () => source);
      }
    }
    _connections.removeWhere(
        (origin, connection) => !identical(connection.source, ready[origin]));

    final reads = <Future<_PageResult>>[];
    for (final entry in ready.entries) {
      final origin = entry.key;
      final source = entry.value;
      final connection =
          _connections.putIfAbsent(origin, () => _Connection(source));
      final generation = connection.observeRevision();
      final retryAt = connection.retryAt;
      if (connection.caughtUpGeneration == generation ||
          (retryAt != null && now.isBefore(retryAt)) ||
          _busyDevices.contains(origin.device) ||
          _busySources.contains(source)) {
        continue;
      }
      reads.add(_start(origin, connection, generation));
    }
    await Future.wait(reads);
  }

  Future<_PageResult> _start(
      HistoryScope origin, _Connection connection, int generation,
      {bool Function()? keepReading}) {
    _busyDevices.add(origin.device);
    _busySources.add(connection.source);
    connection.activeHadGap = false;
    return connection.active =
        _read(origin, connection, generation, keepReading)
            .whenComplete(() => connection.active = null);
  }

  /// Force a fresh read, even when the timer has already caught up. Join a
  /// read of the same source that is in flight and drain all remaining pages.
  /// The deadline also bounds waiting for a device that is not connected.
  Future<HistoryPullResult> syncNow(DateTime Function() clock,
      {Duration timeout = const Duration(seconds: 10)}) async {
    if (_disposed || _retired) return HistoryPullResult.retired;
    if (timeout <= Duration.zero) return HistoryPullResult.timedOut;
    final result = Completer<HistoryPullResult>();
    _pulls.add(result);
    Timer? retry;
    final deadline = Timer(timeout, () {
      if (!result.isCompleted) result.complete(HistoryPullResult.timedOut);
    });
    void finish(HistoryPullResult r) {
      if (!result.isCompleted) result.complete(r);
    }

    final targets = Set<ChargeHistorySource>.identity()
      ..addAll(sources.where((s) => !s.simulated));
    final gapCounts = {for (final c in _connections.values) c: c.gaps};
    var sawGap = _connections.values.any((c) =>
        targets.contains(c.source) && c.active != null && c.activeHadGap);
    // Only a completion since this request counts. This also lets overlapping
    // pulls share an immediately completed last page between scheduling turns.
    final before = {for (final c in _connections.values) c: c.completions};
    bool caughtUp(_Connection c) =>
        c.completions > (before[c] ?? 0) &&
        c.caughtUpGeneration == c.observeRevision();
    final identities = Map<ChargeHistorySource, HistoryScope>.identity();

    late final void Function() run;
    Future<void> pull() async {
      if (!result.isCompleted) {
        if (!_canRead()) {
          finish(_retired || _disposed
              ? HistoryPullResult.retired
              : HistoryPullResult.failed);
          return;
        }
        // Keep polling for readiness while the timer is running, even when no
        // live history source was configured on this backend.
        var all = targets.isNotEmpty;
        var advanced = false;
        for (final source in targets) {
          if (result.isCompleted) return;
          final scope = scopeFor(source);
          if (scope == null || !source.ready) {
            all = false;
            final previous = _connections[identities[source]];
            if (previous != null) before[previous] = previous.completions;
            continue;
          }
          if (identities.putIfAbsent(source, () => scope) != scope) {
            finish(HistoryPullResult.failed);
            return;
          }
          final c = _connections[scope];
          if (c != null &&
              !identical(source, c.source) &&
              c.source.ready &&
              scopeFor(c.source) == scope &&
              targets.contains(c.source)) {
            // Two capabilities represent the same device and pack. Only the
            // active connection reads that cursor.
            if (!caughtUp(c)) all = false;
            continue;
          }
          final connection = c != null && identical(c.source, source)
              ? c
              : (_connections[scope] = _Connection(source));
          final generation = connection.observeRevision();
          if (connection.gaps > (gapCounts[connection] ?? 0)) sawGap = true;
          if (caughtUp(connection)) continue;
          all = false;
          var active = connection.active;
          if (active == null) {
            if (_busyDevices.contains(scope.device) ||
                _busySources.contains(source)) {
              continue;
            }
            _lastTick = clock();
            active = _start(scope, connection, generation,
                keepReading: () => !result.isCompleted);
          }
          final page = await active;
          if (result.isCompleted) return;
          if (page == _PageResult.retired || _disposed || _retired) {
            finish(HistoryPullResult.retired);
            return;
          }
          if (page == _PageResult.failed) {
            finish(HistoryPullResult.failed);
            return;
          }
          if (connection.gaps > (gapCounts[connection] ?? 0)) sawGap = true;
          advanced |= page == _PageResult.done || page == _PageResult.more;
        }
        if (all) {
          finish(sawGap
              ? HistoryPullResult.syncedWithGap
              : HistoryPullResult.synced);
          return;
        }
        // Also yield between full pages, so an unbounded or broken source
        // cannot starve the deadline with a chain of completed Futures.
        retry = Timer(
            advanced ? Duration.zero : const Duration(milliseconds: 100), run);
      }
    }

    run = () => unawaited(pull().catchError((Object error) {
          log?.call('history pull: $error');
          finish(HistoryPullResult.failed);
        }));
    run();
    try {
      return await result.future;
    } finally {
      deadline.cancel();
      retry?.cancel();
      _pulls.remove(result);
    }
  }

  // A pending record may become linkable when a charge closes while the
  // device is offline. While that same session stays open its final
  // duration and metrics are still unavailable.
  void _reconcilePending() {
    try {
      final scopes = store.pendingHistoryScopes().toSet();
      _pendingOpen.removeWhere((scope, _) => !scopes.contains(scope));
      for (final scope in scopes) {
        final open =
            store.openSession(SessionTypes.charge, sim: scope.simulated);
        final id = open?.id;
        if (id != null && _pendingOpen[scope] == id) continue;
        if (store.reconcileHistory(scope)) _changes.add(null);
        if (id == null) {
          _pendingOpen.remove(scope);
        } else {
          _pendingOpen[scope] = id;
        }
      }
    } on Object catch (error) {
      if (!_retireOn(error)) log?.call('history reconciliation: $error');
    }
  }

  bool _current(HistoryScope origin, _Connection connection) {
    final source = connection.source;
    return !_disposed &&
        !_retired &&
        identical(_connections[origin], connection) &&
        source.ready &&
        scopeFor(source) == origin;
  }

  Future<_PageResult> _read(HistoryScope origin, _Connection connection,
      int generation, bool Function()? keepReading) async {
    try {
      for (var page = 0; page < maxPagesPerTick; page++) {
        if (!_current(origin, connection) || !(keepReading?.call() ?? true)) {
          return _PageResult.disconnected;
        }
        final cursor = store.historyCursor(origin);
        final source = connection.source;
        final needsBaseline = !origin.simulated &&
            origin.pack == _binding &&
            _binding != mainPack &&
            cursor == null;
        final HistoryBatch batch;
        if (needsBaseline) {
          if (source is! CutoverHistorySource) {
            throw UnsupportedError(
                'Device cannot baseline history after a cutover');
          }
          final baseline = await source.baselineAfterCutover();
          batch = baseline.batch;
          if (batch.coverage != HistoryCoverage.baseline ||
              batch.records.isNotEmpty ||
              batch.more ||
              !baseline.stillCurrent()) {
            throw StateError(
                'Device history baseline is incomplete or changed');
          }
        } else {
          batch = await source.read(cursor, max: pageSize);
        }
        // A source can disconnect or change identity while its read is in flight.
        if (!_current(origin, connection) || !(keepReading?.call() ?? true)) {
          return _PageResult.disconnected;
        }
        if (batch.more && batch.nextCursor == cursor) {
          throw StateError(
              'history source returned more without advancing its cursor');
        }
        if (batch.records.any((record) => record.device != origin.device)) {
          throw StateError(
              'history batch contains a record from a different device');
        }
        final now = _lastTick!;
        // Clock evidence often comes on a read with no new records (the
        // cursor stays), so it is kept on its own, before the records.
        final check = batch.clockCheck;
        if (check != null && store.addClockCheck(origin, check)) {
          _changes.add(null);
        }
        if (store.applyHistoryBatch(origin, cursor, batch, now)) {
          _changes.add(null);
        } else if (store.historyCursor(origin) != batch.nextCursor) {
          // A different reader advanced the persisted cursor during this
          // read. Resume from its committed position on the next tick.
          return _PageResult.more;
        }
        if (batch.coverage == HistoryCoverage.gap) {
          connection.gaps++;
          connection.activeHadGap = true;
        }
        connection.failures = 0;
        connection.retryAt = null;
        if (!batch.more) {
          // A newer revision may have appeared during this read. Only
          // acknowledge the generation that started it.
          connection.completions++;
          connection.caughtUpGeneration = generation;
          _noteAttempt(origin, failed: false);
          return _PageResult.done;
        }
      }
      return _PageResult.more;
    } on Object catch (error) {
      if (_retireOn(error)) return _PageResult.retired;
      if (_current(origin, connection)) {
        final delay = Duration(seconds: 5 * (1 << connection.failures));
        connection.retryAt = _lastTick!.add(delay);
        if (connection.failures < 4) connection.failures++;
        _noteAttempt(origin, failed: true);
        log?.call('history read for ${origin.device}: $error');
      }
      return _PageResult.failed;
    } finally {
      _busyDevices.remove(origin.device);
      _busySources.remove(connection.source);
    }
  }

  void _stopPulls() {
    for (final pull in _pulls) {
      if (!pull.isCompleted) pull.complete(HistoryPullResult.retired);
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _stopPulls();
    _connections.clear();
    await _changes.close();
  }
}
