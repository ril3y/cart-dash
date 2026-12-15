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

/// Rows and availability from one read of the charge-history screen.
class ChargeHistoryView {
  List<ChargeEntry> sessions = const [];
  List<StoredCharge> records = const [];
  List<HistoryGap> gaps = const [];
  final unavailable = <String>[];

  /// Each device's clock checks (for imported records' real times).
  Map<HistoryScope, List<DeviceClockCheck>> checks = const {};

  /// The correction for [r]'s device time; null when its time is
  /// unverified (or it has no device time).
  ClockCorrection? clockFor(StoredCharge r) {
    final end = r.charge.endedAt;
    if (r.charge.time != HistoryTime.device || end == null) return null;
    return clockCorrectionFor(end, r.charge.era, checks[r.scope] ?? const []);
  }

  Iterable<StoredCharge> get imported => records.where((r) =>
      r.disposition == HistoryDisposition.missed ||
      r.disposition == HistoryDisposition.unresolved);

  Map<int, StoredCharge> get linked => {
        for (final r in records)
          if (r.sessionId != null &&
              (r.disposition == HistoryDisposition.linked ||
                  r.disposition == HistoryDisposition.partial))
            r.sessionId!: r
      };
}

/// A kept trip (or the one running) with its summary, for lists.
class TripEntry {
  const TripEntry(this.session, this.metrics);
  final SessionRecord session;
  final Map<String, double> metrics;

  double? get miles {
    final m = metrics[TripMetrics.distanceM];
    return m == null ? null : m / 1609.344;
  }

  double? get whPerMile => metrics[TripMetrics.whPerMi];
  double? get minVolts => metrics[TripMetrics.minVLoad];
}

/// The dash's view of `cart_log`: one [Recorder] for the app's lifetime
/// (attached in the DashController, so charges and trips are recorded
/// whichever screen is open), the open charge's curve and the open trip's
/// speed / volts / amps kept in memory for the live charts, and the stored
/// charges and trips for History.
///
/// Notifies when samples are written (every few seconds while charging)
/// and when a session opens or closes, never per bus update.
class SessionLog extends ChangeNotifier {
  /// [invertPackCurrent]: the cart profile's sign for `pack.current`, for
  /// trips recorded before `battery.*` ([LegacyPackMap]; new sessions
  /// record the pack model, signed once at the source).
  SessionLog(this.store,
      {DateTime Function()? clock,
      List<SessionDetector> Function(LeasedLogStore)? detectorsFor,
      bool invertPackCurrent = false,
      bool Function()? clockConfirmed})
      : _detectorsFor = detectorsFor,
        _clockConfirmed = clockConfirmed,
        _now = clock ?? DateTime.now,
        legacy = LegacyPackMap(invertPackCurrent: invertPackCurrent),
        writer = LeasedLogStore(store) {
    tripAnalyzer = TripAnalyzer(legacy: legacy);
    recorder = Recorder(writer,
        // Charges record whether the dash's clock was confirmed while they
        // ran: device history is matched only to those.
        detectors: detectorsFor?.call(writer) ??
            [
              ChargeDetector(writer, clockConfirmed: clockConfirmed),
              TripDetector(writer)
            ],
        analyzers: [ChargeAnalyzer(legacy: legacy), tripAnalyzer],
        clock: _now,
        log: (m) => debugPrint(m));
    _sub = recorder.changes.listen(_onChange);
  }

  /// In memory (tests, goldens, and when no database opens).
  factory SessionLog.memory(
          {DateTime Function()? clock, bool invertPackCurrent = false}) =>
      SessionLog(MemoryLogStore(),
          clock: clock, invertPackCurrent: invertPackCurrent);

  final List<SessionDetector> Function(LeasedLogStore)? _detectorsFor;
  final bool Function()? _clockConfirmed;

  /// A fresh set of writers on this file after a setup commit. The caller
  /// attaches the replacement to its backend and disposes the old log with
  /// closeStore: false.
  SessionLog replacement({bool? invertPackCurrent}) => SessionLog(store,
      clock: _now,
      detectorsFor: _detectorsFor,
      clockConfirmed: _clockConfirmed,
      invertPackCurrent: invertPackCurrent ?? legacy.invertPackCurrent)
    ..tripKeepMeters = tripKeepMeters;

  late final TripAnalyzer tripAnalyzer;

  /// Reads sessions recorded before `battery.*`.
  final LegacyPackMap legacy;

  final LogStore store;

  /// What this log's recorder, detectors and history reader write
  /// through: one lease, ended by a setup commit that starts a pack epoch
  /// or projection (after which they write nothing and a new log is made).
  final LeasedLogStore writer;
  final DateTime Function() _now;
  late final Recorder recorder;
  late final StreamSubscription<RecorderChange> _sub;
  bool _disposed = false;

  /// The open charge's and the open trip's samples, per key (their
  /// charts' keys).
  late final _charge = _LiveSeries(SessionTypes.charge, chart.keys, legacy);
  late final _trip = _LiveSeries(SessionTypes.trip, tripKeys, legacy);
  DateTime? _countsAt;

  static const chart = ChartSpec.charge;

  /// What the trip charts plot (speed, volts, amps).
  static final List<String> tripKeys =
      {...ChartSpec.tripSpeed.keys, ...ChartSpec.tripVolts.keys}.toList();

  AppLifecycleListener? _lifecycle;

  /// Follows [bus] (again after a source switch), and imports the charges
  /// [history]'s devices recorded while the dash was off. Also saves when
  /// the app is hidden or paused (the OS may kill it without a dispose).
  void attach(VehicleBus bus, {List<ChargeHistorySource> history = const []}) {
    recorder.attach(bus);
    _lifecycle ??=
        AppLifecycleListener(onHide: save, onPause: save, onDetach: save);
    _attachHistory(history);
  }

  /// How often the history import looks for a newly connected device.
  static const historyEvery = Duration(seconds: 5);

  HistorySync? _history;
  StreamSubscription<void>? _historySub;
  Timer? _historyTimer;
  List<ChargeHistorySource> _historySources = const [];

  void _attachHistory(List<ChargeHistorySource> sources) {
    if (_sameSources(sources)) return;
    _stopHistory();
    _historySources = List.of(sources);
    if (sources.isEmpty) return;
    final sync = _history =
        HistorySync(writer, _historySources, log: (m) => debugPrint(m));
    _historySub = sync.changes.listen((_) {
      if (!_disposed) notifyListeners();
    });
    _historyTimer = Timer.periodic(historyEvery, (_) => tickHistory());
  }

  bool _sameSources(List<ChargeHistorySource> s) =>
      s.length == _historySources.length &&
      [for (var i = 0; i < s.length; i++) identical(s[i], _historySources[i])]
          .every((x) => x);

  void _stopHistory() {
    _historyTimer?.cancel();
    _historyTimer = null;
    unawaited(_historySub?.cancel());
    _historySub = null;
    final h = _history;
    _history = null;
    if (h != null) unawaited(h.dispose());
  }

  /// One history import step (the timer's; tests call it directly).
  Future<void> tickHistory() async {
    final h = _history;
    if (h == null || _disposed) return;
    try {
      await h.tick(_now());
    } on Object catch (e) {
      debugPrint('cart_log: history import failed: $e');
    }
  }

  /// Best-effort catch-up on the current binding before a pack replacement.
  /// The caller can still offer replacement after a timeout or a read error.
  Future<HistoryPullResult> syncChargerHistoryNow(
      {Duration timeout = const Duration(seconds: 10)}) async {
    if (_disposed) return HistoryPullResult.retired;
    final sync = _history ??=
        HistorySync(writer, _historySources, log: (m) => debugPrint(m));
    return sync.syncNow(_now, timeout: timeout);
  }

  /// Each live source reports its own most recent attempt. A successful
  /// empty page is a sync; waiting for a connection or a retry is not.
  Iterable<({String? device, HistorySyncStatus? status})>
      get historyStatus sync* {
    for (final s in _historySources) {
      if (s.simulated) continue;
      final sync = _history;
      final scope = sync?.scopeFor(s);
      yield (
        device: s.device,
        status: scope == null ? null : sync!.status(scope)
      );
    }
  }

  final _chargeViews = <bool, ChargeHistoryView>{};

  /// Read each independent group once. A failing query keeps its last
  /// rows while the other groups continue updating.
  ChargeHistoryView chargeHistory({required bool sim}) {
    final v = _chargeViews.putIfAbsent(sim, ChargeHistoryView.new);
    v.unavailable.clear();
    void read(String label, void Function() load) {
      try {
        load();
      } on Object catch (e) {
        if (!v.unavailable.contains(label)) v.unavailable.add(label);
        debugPrint('cart_log: $label unavailable: $e');
      }
    }

    read('Recorded charges', () {
      final previous = {for (final e in v.sessions) e.session.id: e.metrics};
      final rows = <ChargeEntry>[];
      for (final s
          in store.sessions(SessionTypes.charge, sim: sim, limit: 100)) {
        var metrics = previous[s.id] ?? const <String, double>{};
        read('Charge summaries', () => metrics = store.metrics(s.id!));
        rows.add(ChargeEntry(s, metrics));
      }
      v.sessions = rows;
    });
    if (!sim) {
      read('Device records',
          () => v.records = store.historyRecords(simulated: false));
      read('History gaps', () => v.gaps = store.historyGaps(simulated: false));
      read(
          'Clock checks',
          () => v.checks = {
                for (final scope in {for (final r in v.records) r.scope})
                  scope: store.clockChecks(scope)
              });
    }
    return v;
  }

  /// What a device's own history says about charge [sessionId] (the dash
  /// recorded it too): linked (the same charge) or partial (the dash saw
  /// part of it). Null when none.
  StoredCharge? deviceRecordFor(int? sessionId) {
    if (sessionId == null) return null;
    try {
      for (final r in store.historyRecords(simulated: false)) {
        if (r.sessionId == sessionId &&
            (r.disposition == HistoryDisposition.linked ||
                r.disposition == HistoryDisposition.partial)) {
          return r;
        }
      }
    } on Object catch (e) {
      debugPrint('cart_log: history read failed: $e');
    }
    return null;
  }

  /// Where a device's history lost records (reset, overwritten), newest
  /// first, live only.
  List<HistoryGap> historyGaps() {
    try {
      return store.historyGaps(simulated: false);
    } on Object catch (e) {
      debugPrint('cart_log: history read failed: $e');
      return const [];
    }
  }

  /// Charges the cart's devices recorded themselves (newest first), live
  /// only: missed ones, and unresolved ones (could not be matched for
  /// sure). Linked or partial ones belong to a charge the dash recorded and
  /// are not shown again; pending ones wait for the open charge to end.
  List<StoredCharge> pastCharges() {
    try {
      return [
        for (final r in store.historyRecords(simulated: false))
          if (r.disposition == HistoryDisposition.missed ||
              r.disposition == HistoryDisposition.unresolved)
            r
      ];
    } on Object catch (e) {
      debugPrint('cart_log: history read failed: $e');
      return const [];
    }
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
  List<SamplePoint> live(String key) =>
      _charge.read(key, currentCharge, store, _now);

  /// The trip being recorded now (kept or not yet), if any.
  SessionRecord? get currentTrip => recorder.current(SessionTypes.trip);

  TripDetector? get _tripDetector {
    for (final d in recorder.detectors) {
      if (d is TripDetector) return d;
    }
    return null;
  }

  /// Metres the open trip has gone so far (null: no distance source).
  double? get tripDistanceM => _tripDetector?.distanceM;

  /// The open trip has gone far enough to be kept.
  bool get tripKept => _tripDetector?.kept ?? false;

  /// How far a trip must go to be kept (Settings › Trips).
  double get tripKeepMeters => _tripDetector?.keepMeters ?? kTripKeepMeters;
  set tripKeepMeters(double m) {
    final d = _tripDetector;
    if (d == null || d.keepMeters == m) return;
    d.keepMeters = m;
    notifyListeners();
  }

  /// The open trip's samples of [key] (speed, volts, amps).
  List<SamplePoint> liveTrip(String key) =>
      _trip.read(key, currentTrip, store, _now);

  /// Bumped on every change (views cache on it).
  int get revision => _revision;
  int _revision = 0;

  void _onChange(RecorderChange ch) {
    if (_disposed) return;
    _revision++;
    if (ch.events.any((e) => e is! SessionUpdated)) {
      _charge.reset();
      _trip.reset();
      _logCounts(force: true);
    }
    _charge.append(currentCharge, ch.samples);
    _trip.append(currentTrip, ch.samples);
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
          'signals=${n.signals} charge=${currentCharge?.id} '
          'trip=${currentTrip?.id}');
    } on Object catch (e) {
      debugPrint('cart_log: counts failed: $e');
    }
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

  /// Stored trips, newest first, with their summaries; the running one on
  /// top once it is kept (a trip too short to keep is not listed). [sim]:
  /// the simulator's trips (kept apart from real ones).
  List<TripEntry> trips({required bool sim, int limit = 100}) {
    try {
      final open = currentTrip;
      return [
        for (final s
            in store.sessions(SessionTypes.trip, sim: sim, limit: limit))
          if (!s.isOpen || (s.id == open?.id && tripKept))
            TripEntry(s, s.isOpen ? summarizeNow(s) : store.metrics(s.id!)),
      ];
    } on Object catch (e) {
      debugPrint('cart_log: trips failed: $e');
      return const [];
    }
  }

  /// The newest finished trip with its stored summary, or null when there
  /// is none. Throws when the store fails, so a caller can tell a failure
  /// from an empty history and try again. Cheaper than [trips]: never
  /// summarizes the running trip.
  TripEntry? lastClosedTrip({required bool sim}) {
    for (final s in store.sessions(SessionTypes.trip, sim: sim, limit: 2)) {
      if (!s.isOpen) return TripEntry(s, store.metrics(s.id!));
    }
    return null;
  }

  /// A session's samples for [spec] (detail view); [keys] instead of the
  /// spec's when given. A session recorded before `battery.*` has those
  /// series filled from the keys it did record ([LegacyPackMap]).
  Map<String, List<SamplePoint>> samplesFor(SessionRecord s,
          {ChartSpec spec = chart, Iterable<String>? keys}) =>
      trySamplesFor(s, spec: spec, keys: keys) ?? const {};

  /// [samplesFor], but null when the store failed (logged), so a caller
  /// can retry instead of showing "nothing recorded".
  Map<String, List<SamplePoint>>? trySamplesFor(SessionRecord s,
      {ChartSpec spec = chart, Iterable<String>? keys}) {
    try {
      final load = LegacyPackMap.withSources(s.type, keys ?? spec.keys);
      return legacy.resolve(s.type, store.sessionSamples(s, load).byKey);
    } on Object catch (e) {
      debugPrint('cart_log: samples failed: $e');
      return null;
    }
  }

  /// Shifts of closed sessions (fixed once closed).
  final _shifts = <int, Duration>{};

  /// [s] on its readings' timeline ([SessionSamples]): when the clock went
  /// back while it was open, its end moved forward as its readings were,
  /// so charts end after their last point. An open session ends at [now].
  /// Clock labels keep the observed wall times; this is for charts and
  /// elapsed time.
  SessionRecord aligned(SessionRecord s, {DateTime? now}) {
    final at = s.isOpen ? s.copyWith(lastSeenAt: now ?? _now()) : s;
    final id = s.id;
    if (id == null) return at;
    var shift = s.isOpen ? null : _shifts[id];
    if (shift == null) {
      try {
        shift = store.sessionSamples(s, const []).shift;
      } on Object catch (e) {
        debugPrint('cart_log: timeline of session $id failed: $e');
        shift = Duration.zero;
      }
      if (!s.isOpen) _shifts[id] = shift;
    }
    return SessionSamples(const {}, shift: shift).align(at);
  }

  /// How long [s] ran (so far, at [now], when open): on its readings'
  /// timeline, so never negative after a clock set back.
  Duration elapsed(SessionRecord s, {DateTime? now}) {
    final a = aligned(s, now: now);
    return (a.endedAt ?? a.lastSeenAt).difference(a.startedAt);
  }

  /// Summary of an open session so far (detail view of the running one).
  Map<String, double> summarizeNow(SessionRecord s) {
    final a = recorder.analyzers[s.type];
    if (a == null) return const {};
    try {
      final series = store.sessionSamples(s, a.inputs);
      return a.summarize(
          series.align(s.copyWith(lastSeenAt: _now())), series.byKey);
    } on Object catch (e) {
      debugPrint('cart_log: summary of session ${s.id} failed: $e');
      return const {};
    }
  }

  /// Writes what the recorder holds now. Call it in the same synchronous
  /// step as a setup commit: its samples belong to the lease the commit
  /// ends.
  void flushForSetupCommit() => recorder.flushForCommit();

  /// Stops this log's writers. [closeStore]: false when a new log takes
  /// over the same store (a setup commit), so only the last owner closes
  /// the file.
  @override
  void dispose({bool closeStore = true}) {
    _disposed = true;
    _stopHistory();
    _lifecycle?.dispose();
    unawaited(_sub.cancel());
    recorder.dispose();
    if (closeStore) store.close();
    super.dispose();
  }
}

/// One open session's samples of a few keys, loaded from the store when the
/// session changes and appended as the recorder writes.
class _LiveSeries {
  _LiveSeries(this.type, List<String> keys, this.legacy)
      : keys = LegacyPackMap.withSources(type, keys);
  final String type;
  final List<String> keys;
  final LegacyPackMap legacy;
  final Map<String, List<SamplePoint>> _by = {};

  /// The session the samples belong to; -1 = reload on the next read.
  int? _id;

  /// How far the store moved the session's current part on its timeline
  /// (the clock went back while it was open): new rows move with it.
  Duration _shift = Duration.zero;

  void reset() => _id = -1;

  List<SamplePoint> read(String key, SessionRecord? open, LogStore store,
      DateTime Function() now) {
    _sync(open, store, now);
    // A session opened before `battery.*` was recorded.
    return legacy.resolve(type, _by)[key] ?? const [];
  }

  void _sync(SessionRecord? open, LogStore store, DateTime Function() now) {
    if (open?.id == _id) return;
    _by.clear();
    _shift = Duration.zero;
    _id = open?.id;
    if (open == null) return;
    try {
      final series = store.sessionSamples(open, keys);
      _by.addAll(series.byKey);
      _shift = series.shift;
    } on Object catch (e) {
      debugPrint('cart_log: live load failed: $e');
    }
  }

  void append(SessionRecord? open, List<SampleRow> rows) {
    if (open == null || open.id != _id) return;
    for (final r in rows) {
      if (!keys.contains(r.key)) continue;
      // Tagged rows belong to the sessions named.
      if (r.sessions.isNotEmpty && !r.sessions.contains(open.id)) continue;
      final list = _by[r.key] ??= [];
      final at = r.at.add(_shift);
      // The clock went back: the store lays the parts end to end; load
      // its timeline again instead of appending backwards (the rows are
      // written before they are announced).
      if (list.isNotEmpty &&
          at.isBefore(list.last.at.subtract(const Duration(seconds: 1)))) {
        _id = -1;
        return;
      }
      list.add(SamplePoint(at, value: r.value, text: r.text));
    }
  }
}
