import 'dart:async';

import 'package:vehicle_bus/vehicle_bus.dart';

import 'charge_summary.dart';
import 'detector.dart';
import 'model.dart';
import 'setup_commit.dart';
import 'store.dart';
import 'trip_detector.dart';
import 'trip_summary.dart';

/// What one recorder step changed: samples written and session events.
class RecorderChange {
  const RecorderChange({this.samples = const [], this.events = const []});
  final List<SampleRow> samples;
  final List<SessionEvent> events;
}

/// Samples the vehicle bus into the store while a session that wants the
/// signals is open. Read-only toward hardware: it only reads
/// `VehicleBus.latest` (no subscription, so it never changes any rate).
///
/// Every [tickEvery] it runs the detectors, then for each signal of every
/// open session records the latest fresh value when its key's
/// [RecordHint] says so (at least every `every`, sooner on a change past the
/// deadband, never twice for the same measurement). Samples are written in
/// one transaction every [flushEvery] and whenever a session opens or
/// closes; at a close the session's analyzer stores its metrics (a
/// discarded session gets none).
///
/// Sampled on a timer, like the trip meter: the bus only publishes changes,
/// and the timestamps on the latest values say when they were measured.
class Recorder {
  Recorder(
    this.store, {
    List<SessionDetector>? detectors,
    List<SessionAnalyzer>? analyzers,
    DateTime Function()? clock,
    this.tickEvery = const Duration(seconds: 1),
    this.flushEvery = const Duration(seconds: 5),
    void Function(String message)? log,
  })  : detectors = detectors ?? [ChargeDetector(store), TripDetector(store)],
        analyzers = {
          for (final a in analyzers ?? const [ChargeAnalyzer(), TripAnalyzer()])
            a.type: a
        },
        _now = clock ?? DateTime.now,
        _log = log ?? ((_) {});

  final LogStore store;
  final List<SessionDetector> detectors;
  final Map<String, SessionAnalyzer> analyzers;
  final Duration tickEvery;
  final Duration flushEvery;
  final DateTime Function() _now;
  final void Function(String) _log;

  /// Used when a key has no [RecordHint].
  static const defaultHint = RecordHint(every: Duration(seconds: 5));

  /// Two on-change samples of one key are at least this far apart.
  static const minSpacing = Duration(seconds: 1);

  VehicleBus? _bus;
  Timer? _timer;
  bool _started = false;
  bool _disposed = false;

  /// Its lease ended (a setup commit, or a newer recorder took over):
  /// it writes nothing more, for good.
  bool get retired => _retired;
  bool _retired = false;

  /// True (after retiring) when [e] says this recorder's lease ended.
  bool _retireOn(Object e) {
    if (e is! StaleLease) return false;
    if (!_retired) {
      _retired = true;
      _timer?.cancel();
      _timer = null;
      _buffer.clear();
      _log('recorder: retired ($e)');
    }
    return true;
  }

  final _lastAt = <String, DateTime>{};
  final _lastValue = <String, Object?>{};
  final _registered = <String>{};
  final _buffer = <SampleRow>[];

  /// Readings seen but not recorded (newest last), per key; see _closeOut.
  final _held = <String, List<SampleRow>>{};

  /// Per key: the start of a session that just opened (see [_sample]).
  final _notBefore = <String, DateTime>{};
  static const _holdMax = 40;
  DateTime? _flushedAt;

  /// The previous tick's time: a later tick before it by more than
  /// [clockBackTolerance] is the dash clock set back.
  DateTime? _tickAt;
  static const clockBackTolerance = Duration(seconds: 1);
  final _changes = StreamController<RecorderChange>.broadcast(sync: true);

  /// Samples written and session events, as they happen.
  Stream<RecorderChange> get changes => _changes.stream;

  /// The open session of [type], if any.
  SessionRecord? current(String type) {
    for (final d in detectors) {
      if (d.type == type) return d.current;
    }
    return null;
  }

  /// Follows [bus] (again after a source switch) and starts the timer.
  void attach(VehicleBus bus) {
    _bus = bus;
    if (!_started) {
      _started = true;
      final now = _now();
      final events = [for (final d in detectors) ...d.start(now)];
      _handle(events, now);
      finishPending();
    }
    _timer ??= Timer.periodic(tickEvery, (_) => tick());
  }

  /// One step: detectors, sampling, and a flush when due. Never throws (a
  /// store error is logged; recording must never take the dash down).
  void tick([DateTime? at]) {
    final bus = _bus;
    if (bus == null || _disposed || _retired) return;
    final now = at ?? _now();
    try {
      final prev = _tickAt;
      _tickAt = now;
      if (prev != null && now.isBefore(prev.subtract(clockBackTolerance))) {
        _clockWentBack(prev, now);
      }
      final events = <SessionEvent>[];
      for (final d in detectors) {
        events.addAll(d.update(bus.latest, now));
      }
      // A new (or resumed) session gets its first values at once; a close
      // flushes first so its summary sees every sample.
      for (final e in events) {
        if (e is SessionOpened || e is SessionResumed) _forget(e.session);
        if (e is SessionClosed) _closeOut(e.session);
      }
      _sample(bus, now);
      if (events.any((e) => e is! SessionUpdated)) {
        flush(now);
      } else if (_flushedAt == null ||
          now.difference(_flushedAt!) >= flushEvery) {
        flush(now);
      }
      _handle(events, now);
    } on Object catch (e, st) {
      if (!_retireOn(e)) _log('recorder: $e\n$st');
    }
  }

  /// The dash clock went back from [before] to [now]: what was taken
  /// before is written now, as taken by [before] (in the old segment), with
  /// each open session's last held reading; then the sampler starts over,
  /// so readings with times before the old ones are taken again.
  void _clockWentBack(DateTime before, DateTime now) {
    _log('recorder: the clock went back from $before to $now');
    final rows = [..._buffer, ..._terminal()];
    _buffer.clear();
    _held.clear();
    _lastAt.clear();
    _lastValue.clear();
    _notBefore.clear();
    _flushedAt = now;
    if (rows.isEmpty) return;
    try {
      store.addSamples(rows, acquiredAt: before);
    } on Object catch (e) {
      if (!_retireOn(e)) {
        _log('recorder: dropped ${rows.length} samples at a clock change: $e');
      }
      return;
    }
    if (!_changes.isClosed) _changes.add(RecorderChange(samples: rows));
  }

  /// For each open session, the last reading the sampler held back for
  /// each of its keys (as [_closeOut] picks at a close).
  List<SampleRow> _terminal() {
    final out = <SampleRow>[];
    final used = <String>{};
    for (final d in detectors) {
      final s = d.current;
      if (s == null) continue;
      for (final k in d.signals) {
        final held = _held[k];
        if (held == null || used.contains(k)) continue;
        final last = _lastAt[k];
        SampleRow? pick;
        for (final r in held) {
          if (!r.at.isAfter(s.lastSeenAt) &&
              (last == null || r.at.isAfter(last))) {
            pick = r;
          }
        }
        if (pick != null) {
          out.add(pick);
          used.add(k);
        }
      }
    }
    return out;
  }

  /// A closing session's last values: slow signals (Ah, SOC) change less
  /// than their deadband between heartbeats, so the newest reading before
  /// the end may not be recorded yet.
  void _closeOut(SessionRecord s) {
    final end = s.endedAt ?? s.lastSeenAt;
    for (final d in detectors) {
      if (d.type != s.type) continue;
      for (final k in d.signals) {
        final held = _held.remove(k);
        if (held == null) continue;
        final last = _lastAt[k];
        SampleRow? pick;
        for (final r in held) {
          if (!r.at.isAfter(end) && (last == null || r.at.isAfter(last))) {
            pick = r;
          }
        }
        if (pick != null) _buffer.add(pick);
      }
    }
  }

  void _forget(SessionRecord s) {
    for (final d in detectors) {
      if (d.type != s.type) continue;
      for (final k in d.signals) {
        _lastAt.remove(k);
        _lastValue.remove(k);
        _notBefore[k] = s.startedAt;
      }
    }
  }

  void _sample(VehicleBus bus, DateTime now) {
    // Each key, with the open sessions recording it: they own its rows.
    final owners = <String, List<int>>{};
    for (final d in detectors) {
      final c = d.current;
      if (c == null) continue;
      for (final k in d.signals) {
        final list = owners.putIfAbsent(k, () => []);
        if (c.id != null) list.add(c.id!);
      }
    }
    for (final k in owners.keys) {
      final s = bus.latest(k);
      if (s == null || !s.isFresh) continue;
      // Stamped after now: from before the clock was set back (a device
      // not polled since). Not this era's reading; its time would also
      // hold back the newer ones.
      if (s.timestamp.isAfter(now.add(clockBackTolerance))) continue;
      var row = _row(s)?.owned(owners[k]!);
      if (row == null) continue;
      // A value read just before the session opened is its first value: it
      // is stamped at the start so the session's time range holds it.
      final floor = _notBefore[k];
      if (floor != null && row.at.isBefore(floor)) {
        // A retained event (no maxAge: an outcome, a final SOC) belongs to
        // its own time, an earlier session's: not this one's first value.
        if (Keys.spec(k)?.maxAge == null) continue;
        row = SampleRow(k, floor,
            value: row.value, text: row.text, sessions: row.sessions);
      }
      final hint = Keys.spec(k)?.record ?? defaultHint;
      final lastAt = _lastAt[k];
      if (lastAt != null && !s.timestamp.isAfter(lastAt)) continue;
      final due =
          lastAt == null || s.timestamp.difference(lastAt) >= hint.every;
      if (!due &&
          (s.timestamp.difference(lastAt) < minSpacing ||
              !_moved(_lastValue[k], s.value, hint.deadband))) {
        final h = _held.putIfAbsent(k, () => []);
        if (h.isEmpty || h.last.at != row.at) h.add(row);
        if (h.length > _holdMax) h.removeAt(0);
        continue;
      }
      if (_registered.add(k)) store.registerSignal(k, unit: Keys.spec(k)?.unit);
      _held.remove(k);
      _notBefore.remove(k);
      _buffer.add(row);
      _lastAt[k] = s.timestamp;
      _lastValue[k] = s.value;
    }
  }

  static bool _moved(Object? a, Object? b, double deadband) {
    if (a is num && b is num) {
      final d = (a - b).abs();
      return deadband <= 0 ? d > 0 : d >= deadband;
    }
    return a != b;
  }

  static SampleRow? _row(Signal s) => switch (s.value) {
        final num v => SampleRow(s.key, s.timestamp, value: v.toDouble()),
        final bool b => SampleRow(s.key, s.timestamp, value: b ? 1 : 0),
        final String t => SampleRow(s.key, s.timestamp, text: t),
        _ => null,
      };

  /// Writes buffered samples now (one transaction).
  void flush([DateTime? at]) {
    _flushedAt = at ?? _now();
    if (_buffer.isEmpty || _retired) return;
    final rows = List.of(_buffer);
    _buffer.clear();
    try {
      store.addSamples(rows, acquiredAt: _flushedAt);
    } on Object catch (e) {
      if (!_retireOn(e)) _log('recorder: dropped ${rows.length} samples: $e');
      return;
    }
    if (!_changes.isClosed) _changes.add(RecorderChange(samples: rows));
  }

  void _handle(List<SessionEvent> events, DateTime now) {
    if (events.isEmpty) return;
    for (final e in events) {
      if (e is! SessionUpdated) _log('recorder: ${e.runtimeType} ${e.session}');
      if (e is SessionClosed) summarize(e.session);
    }
    if (!_changes.isClosed) _changes.add(RecorderChange(events: events));
  }

  /// Summarizes the sessions the store has queued as closed and not yet
  /// summarized ([LogStore.pendingSummaries]): one a setup commit closed
  /// without this recorder seeing it, or whose summary a crash or an ended
  /// lease cut short. A summary that fails stays queued for the next
  /// start; a failing one does not hold up the others.
  void finishPending() {
    if (_retired) return;
    final List<int> pending;
    try {
      pending = store.pendingSummaries();
    } on Object catch (e) {
      _log('recorder: pending summaries: $e');
      return;
    }
    for (final id in pending) {
      if (_retired) return;
      try {
        final s = store.session(id);
        if (s == null || s.isOpen || analyzers[s.type] == null) {
          store.dropPendingSummary(id);
          continue;
        }
        summarize(s);
      } on Object catch (e) {
        if (!_retireOn(e)) _log('recorder: pending summary $id: $e');
      }
    }
  }

  /// Runs [s]'s analyzer over its stored samples and stores the metrics.
  Map<String, double>? summarize(SessionRecord s) {
    final a = analyzers[s.type];
    final id = s.id;
    if (a == null || id == null) return null;
    try {
      final series = store.sessionSamples(s, a.inputs);
      final m = a.summarize(series.align(s), series.byKey);
      store.putMetrics(id, m, version: a.version);
      return m;
    } on Object catch (e) {
      if (!_retireOn(e)) _log('recorder: summary of $s failed: $e');
      return null;
    }
  }

  /// Before a setup commit, in the same synchronous step: writes the
  /// buffered samples, plus for each open session the last reading the
  /// sampler held back (as when a session closes), then the sessions'
  /// last-seen times. A session the commit closes then ends at the last
  /// moment recorded with every reading it saw.
  ///
  /// Strict, unlike [flush]: nothing is let go until it is written, and a
  /// failure (an ended lease included) is thrown, so the caller does not
  /// commit. A retry writes the same rows once.
  void flushForCommit() {
    if (_disposed || _retired) {
      throw StateError('recorder: no longer writing (retired or disposed)');
    }
    final terminal = _terminal();
    final rows = [..._buffer, ...terminal];
    try {
      if (rows.isNotEmpty) store.addSamples(rows, acquiredAt: _now());
    } on Object catch (e) {
      _retireOn(e);
      rethrow;
    }
    _buffer.removeRange(0, rows.length - terminal.length);
    for (final r in terminal) {
      _held.remove(r.key);
      _lastAt[r.key] = r.at;
      _lastValue[r.key] = r.value ?? r.text;
    }
    _flushedAt = _now();
    try {
      for (final d in detectors) {
        d.persist();
      }
    } on Object catch (e) {
      _retireOn(e);
      rethrow;
    }
    if (rows.isNotEmpty && !_changes.isClosed) {
      _changes.add(RecorderChange(samples: rows));
    }
  }

  /// Stops following the bus (samples flushed, sessions kept open).
  void detach() {
    _timer?.cancel();
    _timer = null;
    flush();
    _bus = null;
  }

  /// Flushes, saves the open sessions' last-seen times, and closes the
  /// store it was given (a [LeasedLogStore] closes nothing: its owner
  /// closes the file). Open sessions stay open: the next run resumes them.
  void dispose() {
    if (_disposed) return;
    _timer?.cancel();
    _timer = null;
    try {
      flush();
      for (final d in detectors) {
        d.persist();
      }
    } on Object catch (e) {
      _log('recorder: dispose: $e');
    }
    _disposed = true;
    _bus = null;
    unawaited(_changes.close());
    store.close();
  }
}
