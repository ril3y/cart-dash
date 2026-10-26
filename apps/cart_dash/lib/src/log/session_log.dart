import 'dart:async';

import 'package:cart_log/cart_log.dart';
import 'package:flutter/widgets.dart';
import 'package:vehicle_bus/vehicle_bus.dart';

/// A finished (or running) charge with its summary, for lists.
class ChargeEntry {
  const ChargeEntry(this.session, this.metrics);
  final SessionRecord session;
  final Map<String, double> metrics;

  double? get ahIn => chargeAhIn(metrics);
  double? get endVolts => metrics[ChargeMetrics.endV];
}

/// The dash's view of `cart_log`: one [Recorder] for the app's lifetime
/// (attached in the DashController, so a charge is recorded whichever
/// screen is open), the open charge's curve kept in memory for the live
/// chart, and the stored charges for History.
///
/// Notifies when samples are written (every few seconds while charging)
/// and when a session opens or closes, never per bus update.
class SessionLog extends ChangeNotifier {
  SessionLog(this.store,
      {DateTime Function()? clock, List<SessionDetector>? detectors})
      : _now = clock ?? DateTime.now {
    recorder = Recorder(store,
        detectors: detectors, clock: _now, log: (m) => debugPrint(m));
    _sub = recorder.changes.listen(_onChange);
  }

  /// In memory (tests, goldens, and when no database opens).
  factory SessionLog.memory({DateTime Function()? clock}) =>
      SessionLog(MemoryLogStore(), clock: clock);

  final LogStore store;
  final DateTime Function() _now;
  late final Recorder recorder;
  late final StreamSubscription<RecorderChange> _sub;
  bool _disposed = false;

  /// The open charge's samples, per key (the chart's keys).
  final Map<String, List<SamplePoint>> _live = {};
  int? _liveId;
  DateTime? _countsAt;

  static const chart = ChartSpec.charge;

  AppLifecycleListener? _lifecycle;

  /// Follows [bus] (again after a source switch). Also saves when the app
  /// is hidden or paused (the OS may kill it without a dispose).
  void attach(VehicleBus bus) {
    recorder.attach(bus);
    _lifecycle ??=
        AppLifecycleListener(onHide: save, onPause: save, onDetach: save);
  }

  /// Writes buffered samples and the open sessions' last-seen times.
  void save() {
    if (_disposed) return;
    try {
      recorder.flush();
      for (final d in recorder.detectors) {
        d.persist();
      }
    } on Object catch (e) {
      debugPrint('cart_log: save failed: $e');
    }
  }

  /// The charge being recorded now, if any.
  SessionRecord? get currentCharge => recorder.current(SessionTypes.charge);

  /// The open charge's samples of [key] (oldest first; empty when none).
  List<SamplePoint> live(String key) {
    _syncLive();
    return _live[key] ?? const [];
  }

  void _syncLive() {
    final c = currentCharge;
    if (c?.id == _liveId) return;
    _live.clear();
    _liveId = c?.id;
    if (c == null) return;
    try {
      _live.addAll(store.samples(
          chart.keys, c.startedAt, _now().add(const Duration(minutes: 1))));
    } on Object catch (e) {
      debugPrint('cart_log: live load failed: $e');
    }
  }

  /// Bumped on every change (views cache on it).
  int get revision => _revision;
  int _revision = 0;

  void _onChange(RecorderChange ch) {
    if (_disposed) return;
    _revision++;
    if (ch.events.any((e) => e is! SessionUpdated)) {
      _liveId = -1; // reload on next read
      _logCounts(force: true);
    }
    final c = currentCharge;
    if (c != null && c.id == _liveId) {
      for (final r in ch.samples) {
        if (!chart.keys.contains(r.key)) continue;
        (_live[r.key] ??= [])
            .add(SamplePoint(r.at, value: r.value, text: r.text));
      }
    }
    if (ch.samples.isNotEmpty) _logCounts();
    notifyListeners();
  }

  /// Row counts to the log (logcat on the head unit) every 5 minutes while
  /// recording, and at every session event.
  void _logCounts({bool force = false}) {
    final now = _now();
    final at = _countsAt;
    if (!force &&
        at != null &&
        now.difference(at) < const Duration(minutes: 5)) {
      return;
    }
    _countsAt = now;
    try {
      final n = store.counts();
      debugPrint('cart_log: samples=${n.samples} sessions=${n.sessions} '
          'signals=${n.signals} open=${currentCharge?.id}');
    } on Object catch (_) {}
  }

  /// Stored charges, newest first, with their summaries. [sim]: the
  /// simulator's charges (kept apart from real ones).
  List<ChargeEntry> charges({required bool sim, int limit = 100}) {
    try {
      return [
        for (final s
            in store.sessions(SessionTypes.charge, sim: sim, limit: limit))
          ChargeEntry(s, store.metrics(s.id!)),
      ];
    } on Object catch (e) {
      debugPrint('cart_log: charges failed: $e');
      return const [];
    }
  }

  /// A session's samples for [spec] (detail view).
  Map<String, List<SamplePoint>> samplesFor(SessionRecord s,
      {ChartSpec spec = chart}) {
    try {
      return store.samples(spec.keys, s.startedAt, s.endedAt ?? _now());
    } on Object catch (e) {
      debugPrint('cart_log: samples failed: $e');
      return const {};
    }
  }

  /// Summary of an open charge so far (detail view of the running one).
  Map<String, double> summarizeNow(SessionRecord s) {
    const a = ChargeAnalyzer();
    try {
      return a.summarize(s.copyWith(lastSeenAt: _now()),
          store.samples(a.inputs, s.startedAt, _now()));
    } on Object catch (_) {
      return const {};
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _lifecycle?.dispose();
    unawaited(_sub.cancel());
    recorder.dispose();
    super.dispose();
  }
}
