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
      log?.call('history: retired ($e)');
    }
    return true;
  }

  DateTime? _lastTick;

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

  Future<void> tick(DateTime now) async {
    if (_disposed || _retired) return;
    try {
      if (store case final LeasedLogStore leased) {
        leased.checkLease(leased.held);
      }
      if (_binding != store.currentPack().historyKey) {
        throw RetiredHistoryBinding(_binding);
      }
    } on Object catch (error) {
      if (!_retireOn(error)) log?.call('history writer check: $error');
      return;
    }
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

    final reads = <Future<void>>[];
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
      _busyDevices.add(origin.device);
      _busySources.add(source);
      reads.add(_read(origin, connection, generation));
    }
    await Future.wait(reads);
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

  Future<void> _read(
      HistoryScope origin, _Connection connection, int generation) async {
    try {
      for (var page = 0; page < maxPagesPerTick; page++) {
        if (!_current(origin, connection)) return;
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
        if (!_current(origin, connection)) return;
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
          return;
        }
        connection.failures = 0;
        connection.retryAt = null;
        if (!batch.more) {
          // A newer revision may have appeared during this read. Only
          // acknowledge the generation that started it.
          connection.caughtUpGeneration = generation;
          _noteAttempt(origin, failed: false);
          break;
        }
      }
    } on Object catch (error) {
      if (_retireOn(error)) return;
      if (_current(origin, connection)) {
        final delay = Duration(seconds: 5 * (1 << connection.failures));
        connection.retryAt = _lastTick!.add(delay);
        if (connection.failures < 4) connection.failures++;
        _noteAttempt(origin, failed: true);
        log?.call('history read for ${origin.device}: $error');
      }
    } finally {
      _busyDevices.remove(origin.device);
      _busySources.remove(connection.source);
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _connections.clear();
    await _changes.close();
  }
}
