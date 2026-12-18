import 'dart:async';
import 'dart:math' as math;

import 'package:cart_core/cart_core.dart' show Keys;
import 'package:cart_log/cart_log.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart' show LatLng;

import '../dash_controller.dart';
import '../format.dart';
import '../log/session_log.dart';
import '../map/map_tiles.dart';
import '../shell/pane.dart';
import '../time/wall_clock.dart';
import 'charge_views.dart';
import 'map_app.dart' show DashTileLayer;
import 'trip_app.dart' show energyText;

/// Trips recorded from the simulator are listed only while the controller
/// is simulated, real ones only while it is live.
bool tripsSim(DashController dash) => dash.simulated;

/// The trip being recorded, if it belongs to the active source (a
/// simulated trip still open just after switching to the live controller
/// is not "recording" here, and the other way round).
SessionRecord? scopedTrip(DashController dash) {
  final s = dash.sessionLog.currentTrip;
  return s != null && s.sim == tripsSim(dash) ? s : null;
}

const double _mPerMile = 1609.344;

/// "120 yd" under a quarter mile, else "1.4 mi".
String distanceText(double meters) {
  final mi = meters / _mPerMile;
  if (mi < 0.25) return '${(meters / 0.9144 / 10).round() * 10} yd';
  return '${mi.toStringAsFixed(1)} mi';
}

/// Trip chart colours: speed blue, amps amber (draw is not charge-green),
/// volts in the text colour.
Color tripLineColor(PlotSignal s, CartPalette p) => switch (s.key) {
      Keys.speedMph => p.accent,
      Keys.batteryCurrent => p.warn,
      _ => p.text,
    };

/// Which trip chart: speed + amps, or volts + amps (the sag).
enum TripChart { speed, volts }

ChartSpec _spec(TripChart c) =>
    c == TripChart.speed ? ChartSpec.tripSpeed : ChartSpec.tripVolts;

/// Speed · Volts, beside the window picker.
class TripChartPicker extends StatelessWidget {
  const TripChartPicker(
      {super.key, required this.chart, required this.onChanged});
  final TripChart chart;
  final ValueChanged<TripChart> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      for (final (c, label) in const [
        (TripChart.speed, 'Speed'),
        (TripChart.volts, 'Volts')
      ])
        GestureDetector(
          key: Key('trips.chart.${c.name}'),
          behavior: HitTestBehavior.opaque,
          onTap: () => onChanged(c),
          child: Container(
            height: 40,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: c == chart ? p.surfaceHigh : Colors.transparent,
              borderRadius: BorderRadius.circular(20),
            ),
            child: Text(label,
                style: t.caption.copyWith(
                    color: c == chart ? p.text : p.textDim,
                    fontWeight:
                        c == chart ? FontWeight.w700 : FontWeight.w500)),
          ),
        ),
    ]);
  }
}

/// The trip state in one line (Trips › Now): recording (and whether it is
/// kept yet), key off, or no key source.
class TripStatusLine extends StatelessWidget {
  const TripStatusLine({super.key});

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    final log = dash.sessionLog;
    final p = context.palette;
    final t = context.type;
    final open = scopedTrip(dash);
    final keep = distanceText(log.tripKeepMeters);
    final (String text, Color color) = switch (open) {
      final SessionRecord s when log.tripKept => (
          'Recording this trip · since ${displayClock.time(s.startedAt)}'
              '${log.tripDistanceM == null ? '' : ' · ${distanceText(log.tripDistanceM!)}'}',
          p.accent
        ),
      SessionRecord _ => (
          'Recording · kept once past $keep'
              '${log.tripDistanceM == null ? '' : ' (${distanceText(log.tripDistanceM!)} so far)'}',
          p.text
        ),
      null => switch (KeyState.of(dash.backend.bus.latest).on) {
          false => ('Key off · a trip starts at key on', p.textDim),
          true => ('Key on', p.textDim),
          null => (
              'No key state yet: a trip starts when the controller (or the '
                  "head unit's ACC) says key on",
              p.textDim
            ),
        },
    };
    return Text(text,
        key: const Key('trips.status'),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: t.small.copyWith(color: color, fontWeight: FontWeight.w700));
  }
}

/// What the active controller cannot give a trip, as quiet lines.
class TripGapNotes extends StatelessWidget {
  const TripGapNotes({super.key, required this.gaps, this.only});
  final List<TripGap> gaps;

  /// Only these gap ids (null = all).
  final Set<String>? only;

  @override
  Widget build(BuildContext context) {
    final list = [
      for (final g in gaps)
        if (only == null || only!.contains(g.id)) g
    ];
    if (list.isEmpty) return const SizedBox.shrink();
    final p = context.palette;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final g in list)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(Icons.info_outline_rounded, size: 18, color: p.textDim),
            const SizedBox(width: 8),
            Expanded(
              child: Text(g.text,
                  key: Key('trips.gap.${g.id}'),
                  maxLines: 2,
                  style: context.type.caption),
            ),
          ]),
        ),
    ]);
  }
}

/// Trips › Now: the trip being recorded, speed or volts with amps, growing
/// as it goes; between drives, the last kept trip (with [onOpen] to its
/// detail), so the space never holds empty axes. Rebuilt when the log
/// writes, not per bus update.
class LiveTripChart extends StatefulWidget {
  const LiveTripChart({super.key, this.onOpen});

  /// Opens a trip's detail (the last trip's "Details").
  final void Function(TripEntry entry)? onOpen;

  @override
  State<LiveTripChart> createState() => _LiveTripChartState();
}

/// Whether [pts] has a line to draw: two readings with a value, from
/// [from] on, no further apart than the chart's gap rule (a longer
/// silence breaks the line, see [TimeSeriesChart.gapSeconds]).
bool tripDrawable(Iterable<SamplePoint> pts,
    {DateTime? from, Duration gap = const Duration(seconds: 120)}) {
  DateTime? prev;
  for (final p in pts) {
    final v = p.value;
    if (v == null || !v.isFinite) continue;
    if (from != null && p.at.isBefore(from)) continue;
    if (prev != null && p.at.difference(prev) <= gap) return true;
    prev = p.at;
  }
  return false;
}

class _LiveTripChartState extends State<LiveTripChart> {
  Widget? _built;
  (int, CartPalette, TripChart, Duration?, int?)? _builtFor;

  // The last finished trip, per log revision (not per bus update). A
  // failed lookup is not cached: [_retry] tries again shortly, so it
  // recovers with the recorder idle (no log change to rebuild on).
  (int, bool)? _lastFor;
  TripEntry? _last;
  bool _lastFailed = false;
  Timer? _retry;

  void _retrySoon() {
    _retry ??= Timer(const Duration(seconds: 5), () {
      _retry = null;
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _retry?.cancel();
    super.dispose();
  }

  // Its samples, read once per trip; a failed read is retried.
  int? _samplesId;
  Map<String, List<SamplePoint>>? _lastSamples;

  // The owner's picks; kept while the app runs.
  static TripChart _chart = TripChart.speed;
  static Duration? _window;

  TripEntry? _lastClosed(SessionLog log, bool sim) {
    final key = (log.revision, sim);
    if (_lastFor != key) {
      try {
        _last = log.lastClosedTrip(sim: sim);
        _lastFailed = false;
        _lastFor = key;
      } on Object catch (e) {
        debugPrint('trips: last trip lookup failed: $e');
        _last = null;
        _lastFailed = true;
        _lastFor = null;
        _retrySoon();
      }
    }
    return _last;
  }

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    final log = dash.sessionLog;
    final palette = context.palette;
    return ListenableBuilder(
      listenable: log,
      builder: (context, _) {
        final now = dash.now();
        final from = _window == null ? null : now.subtract(_window!);
        bool drawable(TripChart c, {DateTime? from}) =>
            _spec(c).keys.any((k) => tripDrawable(log.liveTrip(k), from: from));
        // The trip being recorded (this source's), once either chart has
        // something to draw over the whole trip: the window does not decide
        // this, so picking a window never takes the pickers away. Until
        // then (key on, not moved yet), the last finished trip.
        final current = scopedTrip(dash);
        final open =
            current != null && TripChart.values.any(drawable) ? current : null;
        final last = open == null ? _lastClosed(log, tripsSim(dash)) : null;
        if (open == null && last == null) {
          if (_lastFailed) {
            return const _NoTripYet(failed: true);
          }
          return _NoTripYet(recording: current != null);
        }
        final what = _chart == TripChart.speed ? 'speed' : 'voltage';
        final window = ChartWindowPicker.choices
            .firstWhere((c) => c.$2 == _window, orElse: () => ('', null))
            .$1;
        final empty = drawable(_chart, from: from)
            ? 'Recording the trip…'
            : drawable(_chart)
                ? 'No $what readings in the last $window'
                : 'No $what readings on this trip yet';
        return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (last != null)
                _LastTripLine(entry: last, onOpen: widget.onOpen),
              Row(children: [
                TripChartPicker(
                    chart: _chart,
                    onChanged: (c) => setState(() => _chart = c)),
                const Spacer(),
                ChartWindowPicker(
                    window: _window,
                    onChanged: (w) => setState(() => _window = w)),
              ]),
              const SizedBox(height: 4),
              Expanded(
                  child: open != null
                      ? _liveChart(log, palette, open, now, empty: empty)
                      : _lastChart(log, palette, last!, now)),
            ]);
      },
    );
  }

  Widget _liveChart(
      SessionLog log, CartPalette palette, SessionRecord open, DateTime now,
      {required String empty}) {
    final key = (log.revision, palette, _chart, _window, open.id);
    if (_builtFor == key && _built != null) return _built!;
    _builtFor = key;
    final spec = _spec(_chart);
    final a = log.aligned(open, now: now);
    return _built = SessionChart(
      chartKey: const Key('trips.chart'),
      spec: spec,
      colors: tripLineColor,
      minWindow: const Duration(minutes: 10),
      session: a,
      samples: {for (final k in spec.keys) k: log.liveTrip(k)},
      end: a.lastSeenAt,
      live: true,
      window: _window,
      emptyText: empty,
    );
  }

  Widget _lastChart(
      SessionLog log, CartPalette palette, TripEntry last, DateTime now) {
    final s = last.session;
    if (_samplesId != s.id || _lastSamples == null) {
      _samplesId = s.id;
      _lastSamples = log.trySamplesFor(s, keys: log.tripAnalyzer.inputs);
      _builtFor = null;
    }
    final samples = _lastSamples;
    final key = (-1, palette, _chart, _window, s.id);
    if (_builtFor == key && _built != null) return _built!;
    // A failed read is not cached: it is tried again shortly.
    _builtFor = samples == null ? null : key;
    if (samples == null) _retrySoon();
    final a = log.aligned(s, now: now);
    return _built = SessionChart(
      chartKey: const Key('trips.chart'),
      spec: _spec(_chart),
      colors: tripLineColor,
      minWindow: const Duration(minutes: 10),
      session: a,
      samples: samples ?? const {},
      end: a.endedAt ?? a.lastSeenAt,
      window: _window,
      emptyText: samples == null
          ? "Could not read this trip's readings"
          : 'Nothing recorded for this chart',
    );
  }
}

/// "Last trip · Dec 7 3:57 · 2.4 mi", and Details.
class _LastTripLine extends StatelessWidget {
  const _LastTripLine({required this.entry, required this.onOpen});
  final TripEntry entry;
  final void Function(TripEntry entry)? onOpen;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final s = entry.session;
    final mi = entry.miles;
    final open = onOpen;
    return SizedBox(
      height: 44,
      child: Row(children: [
        Expanded(
          child: Text.rich(
              TextSpan(children: [
                TextSpan(
                    text: 'Last trip  ',
                    style: t.small.copyWith(
                        color: p.textDim, fontWeight: FontWeight.w700)),
                TextSpan(
                    text: [
                      chargeDateText(s.startedAt, context.dash.now()),
                      if (mi != null) '${mi.toStringAsFixed(1)} mi',
                    ].join(' · '),
                    style: t.small
                        .copyWith(color: p.text, fontWeight: FontWeight.w700)),
              ]),
              key: const Key('trips.last'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis),
        ),
        if (open != null)
          TextButton(
            key: const Key('trips.last.open'),
            style: TextButton.styleFrom(
                foregroundColor: p.accent,
                minimumSize: const Size(48, 44),
                padding: const EdgeInsets.only(left: 12, right: 4)),
            onPressed: () => open(entry),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Text('Details',
                  style: t.small
                      .copyWith(color: p.accent, fontWeight: FontWeight.w700)),
              const Icon(Icons.chevron_right_rounded, size: 24),
            ]),
          ),
      ]),
    );
  }
}

/// Before the first kept trip: what will show here, no empty axes.
class _NoTripYet extends StatelessWidget {
  const _NoTripYet({this.recording = false, this.failed = false});

  /// A trip has started but has no readings to draw yet.
  final bool recording;

  /// The trip history could not be read (it is tried again shortly).
  final bool failed;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    return Center(
      key: const Key('trips.none'),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.route_rounded, size: 40, color: p.textFaint),
          const SizedBox(height: 12),
          Text(
              failed
                  ? 'Could not read the trip history: trying again'
                  : recording
                      ? 'The chart starts with the first readings'
                      : 'Your drive shows here as you go',
              textAlign: TextAlign.center,
              style: t.body.copyWith(fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          Text(
              'Speed, volts and amps from key on to key off, then the route '
              'and figures under History.',
              textAlign: TextAlign.center,
              style: t.small.copyWith(color: p.textDim)),
        ]),
      ),
    );
  }
}

const _weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const _months = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

/// "Today", "Yesterday", "Sun Dec 7" (the owner's zone).
String tripDayText(DateTime at, DateTime now) {
  final a = displayClock.wall(at), n = displayClock.wall(now);
  final days = DateTime.utc(n.year, n.month, n.day)
      .difference(DateTime.utc(a.year, a.month, a.day))
      .inDays;
  if (days == 0) return 'Today';
  if (days == 1) return 'Yesterday';
  return '${_weekdays[a.weekday - 1]} ${_months[a.month - 1]} ${a.day}'
      '${a.year == n.year ? '' : ', ${a.year}'}';
}

/// History's columns: start, time, distance, Wh/mi, lowest volts.
class _HistoryColumns extends StatelessWidget {
  const _HistoryColumns(this.cells);
  final List<Widget> cells;

  static const _flex = [3, 2, 2, 3, 2];

  @override
  Widget build(BuildContext context) => Row(children: [
        for (final (i, c) in cells.indexed)
          Expanded(
              flex: _flex[i],
              child: Align(
                  alignment:
                      i == 0 ? Alignment.centerLeft : Alignment.centerRight,
                  child: c)),
        const SizedBox(width: 40),
      ]);
}

/// Trips › History: every kept trip, newest first, under its day, in
/// columns that line up (start, time, distance, Wh/mi, lowest voltage
/// under load).
class TripHistoryList extends StatelessWidget {
  const TripHistoryList({super.key, required this.onOpen});
  final void Function(TripEntry entry) onOpen;

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    final p = context.palette;
    final t = context.type;
    return ListenableBuilder(
      listenable: dash.sessionLog,
      builder: (context, _) {
        final now = dash.now();
        final list = dash.sessionLog.trips(sim: tripsSim(dash));
        if (list.isEmpty) {
          return HudAvoid(
            child: Padding(
              padding: const EdgeInsets.only(top: 40),
              child: Text(
                'No trips recorded yet.\nEvery drive from key on to key off '
                'is logged once it passes '
                '${distanceText(dash.sessionLog.tripKeepMeters)}.',
                key: const Key('trips.history.empty'),
                style: t.small,
              ),
            ),
          );
        }
        // Day headings between the rows: a String, or the trip's index.
        final items = <Object>[];
        String? day;
        for (final (i, e) in list.indexed) {
          final d = tripDayText(e.session.startedAt, now);
          if (d != day) items.add(day = d);
          items.add(i);
        }
        final head = t.caption.copyWith(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            letterSpacing: 1.4,
            color: p.textFaint);
        final num = t.numberM.copyWith(fontSize: 20);
        final unit = t.caption.copyWith(color: p.textDim);
        Widget figure(String? v, String u, {Color? color}) => Text.rich(
            TextSpan(children: [
              TextSpan(
                  text: v ?? '—',
                  style: num.copyWith(
                      color: v == null ? p.textFaint : (color ?? p.text))),
              TextSpan(text: ' $u', style: unit),
            ]),
            maxLines: 1);
        // Under the HUD, full width (not a strip beside it all the way
        // down).
        return HudAvoid(
            mode: HudAvoidMode.below,
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    height: 28,
                    child: _HistoryColumns([
                      Text('START', style: head),
                      Text('TIME', style: head),
                      Text('DISTANCE', style: head),
                      Text('ENERGY', style: head),
                      Text('LOWEST', style: head),
                    ]),
                  ),
                  Expanded(
                    child: ListView.builder(
                      key: const Key('trips.history'),
                      padding: const EdgeInsets.only(bottom: 16),
                      itemCount: items.length,
                      itemBuilder: (context, k) {
                        final item = items[k];
                        if (item is String) {
                          return Container(
                            height: 44,
                            alignment: Alignment.bottomLeft,
                            padding: const EdgeInsets.only(bottom: 6),
                            decoration: BoxDecoration(
                                border:
                                    Border(bottom: BorderSide(color: p.line))),
                            child: Text(item,
                                style: t.small.copyWith(
                                    color: p.textDim,
                                    fontWeight: FontWeight.w700)),
                          );
                        }
                        final i = item as int;
                        final e = list[i];
                        final s = e.session;
                        final open = s.isOpen;
                        final dur = durationText(
                            dash.sessionLog.elapsed(s, now: now).inMinutes);
                        final mi = e.miles;
                        final w = e.whPerMile;
                        return InkWell(
                          key: Key('trips.history.$i'),
                          onTap: () => onOpen(e),
                          child: Container(
                            height: 60,
                            decoration: BoxDecoration(
                                border:
                                    Border(bottom: BorderSide(color: p.line))),
                            child: Stack(
                                alignment: Alignment.centerRight,
                                children: [
                                  _HistoryColumns([
                                    Column(
                                        mainAxisSize: MainAxisSize.min,
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(displayClock.time(s.startedAt),
                                              maxLines: 1,
                                              style: num.copyWith(
                                                  fontWeight: FontWeight.w700)),
                                          if (open)
                                            Text('Driving now',
                                                maxLines: 1,
                                                style: t.caption.copyWith(
                                                    color: p.accent,
                                                    fontWeight:
                                                        FontWeight.w700)),
                                        ]),
                                    Text(dur ?? '—',
                                        maxLines: 1,
                                        style: num.copyWith(
                                            color: dur == null
                                                ? p.textFaint
                                                : p.text)),
                                    figure(mi?.toStringAsFixed(1), 'mi'),
                                    figure(w?.round().toString(), 'Wh/mi'),
                                    figure(fixed(e.minVolts, 1), 'V'),
                                  ]),
                                  Icon(Icons.chevron_right_rounded,
                                      color: p.textFaint),
                                ]),
                          ),
                        );
                      },
                    ),
                  ),
                ]));
      },
    );
  }
}

/// One trip: route map, speed / volts / amps chart and its summary; what
/// the controller did not record is said, not shown as zero.
class TripDetailView extends StatefulWidget {
  const TripDetailView({super.key, required this.entry, required this.onBack});
  final TripEntry entry;
  final VoidCallback onBack;

  @override
  State<TripDetailView> createState() => _TripDetailViewState();
}

class _TripDetailViewState extends State<TripDetailView> {
  TripChart _chart = TripChart.speed;
  Duration? _window;
  (int, int)? _loadedFor;
  Map<String, List<SamplePoint>> _samples = const {};

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    final log = dash.sessionLog;
    return ListenableBuilder(
      listenable: log,
      builder: (context, _) {
        final s =
            log.store.session(widget.entry.session.id!) ?? widget.entry.session;
        final open = s.isOpen;
        // An open trip's samples grow; a closed one's are read once.
        final key = (s.id!, open ? log.revision : -1);
        if (_loadedFor != key) {
          _loadedFor = key;
          _samples = log.samplesFor(s, keys: log.tripAnalyzer.inputs);
        }
        final m = open ? log.summarizeNow(s) : log.store.metrics(s.id!);
        return _body(context, dash, s, m);
      },
    );
  }

  Widget _body(BuildContext context, DashController dash, SessionRecord s,
      Map<String, double> m) {
    final p = context.palette;
    final t = context.type;
    final now = dash.now();
    final open = s.isOpen;
    final end = s.endedAt ?? now;
    bool has(String k) => (_samples[k] ?? const []).isNotEmpty;
    final gaps = TripCapabilities.gaps(has);
    final missing = {for (final g in gaps) g.id};
    String? v(String metric, String Function(double) f) {
      final x = m[metric];
      return x == null ? null : f(x);
    }

    final dist = m[TripMetrics.distanceM];
    final soc0 = m[TripMetrics.socStart], soc1 = m[TripMetrics.socEnd];
    final r = m[TripMetrics.rPackMohm];
    const energy = {'current', 'voltage'};
    // (label, value, colour, needs): a figure is listed only when the
    // sources it needs were recorded (see the gaps below the grid).
    final facts = <(String, String?, Color?, Set<String>, String)>[
      (
        'Distance',
        dist == null ? null : distanceText(dist),
        null,
        const {'distance'},
        'Drive'
      ),
      (
        'Duration',
        durationText(dash.sessionLog.elapsed(s, now: now).inSeconds / 60),
        null,
        const {},
        'Drive'
      ),
      (
        'Moving time',
        v(TripMetrics.movingS, (x) => durationText(x / 60)!),
        null,
        const {'speed'},
        'Drive'
      ),
      (
        'Average speed',
        v(TripMetrics.avgMph, (x) => '${x.toStringAsFixed(1)} mph'),
        null,
        const {'speed', 'distance'},
        'Drive'
      ),
      (
        'Top speed',
        v(TripMetrics.maxMph, (x) => '${x.round()} mph'),
        p.accent,
        const {'speed'},
        'Drive'
      ),
      (
        'Wh/mi',
        v(TripMetrics.whPerMi, (x) => '${x.round()}'),
        null,
        const {...energy, 'distance'},
        'Energy'
      ),
      ('Energy used', energyText(m[TripMetrics.whOut]), null, energy, 'Energy'),
      ('Regen', energyText(m[TripMetrics.whRegen]), p.charge, energy, 'Energy'),
      ('Net', energyText(m[TripMetrics.whNet]), null, energy, 'Energy'),
      (
        'Ah out',
        v(TripMetrics.ahOut, (x) => '${x.toStringAsFixed(1)} Ah'),
        null,
        energy,
        'Energy'
      ),
      (
        'Peak current',
        v(TripMetrics.peakA, (x) => '${x.round()} A'),
        p.warn,
        const {'current'},
        'Energy'
      ),
      (
        'Lowest under load',
        v(TripMetrics.minVLoad, (x) => '${x.toStringAsFixed(1)} V'),
        null,
        energy,
        'Battery'
      ),
      (
        'Pack resistance',
        r == null ? null : '≈ ${r.round()} mΩ',
        null,
        energy,
        'Battery'
      ),
      (
        'State of charge',
        soc1 == null
            ? null
            : '${soc0 == null ? '' : '${fixed(soc0)} → '}${fixed(soc1)} %',
        null,
        const {'soc'},
        'Battery'
      ),
      (
        'Motor temp',
        v(TripMetrics.motorTempMax, (x) => '${x.round()} °C max'),
        null,
        const {'temps'},
        'Temperatures'
      ),
      (
        'Controller temp',
        v(TripMetrics.ctrlTempMax, (x) => '${x.round()} °C max'),
        null,
        const {'temps'},
        'Temperatures'
      ),
    ];
    final shown = [
      for (final f in facts)
        if (!f.$4.any(missing.contains)) f
    ];
    final route = routeOf(_samples);
    final spec = _spec(_chart);
    final map = route.length < 2
        ? Container(
            key: const Key('trips.route.none'),
            alignment: Alignment.center,
            decoration: BoxDecoration(
                color: p.surface, borderRadius: BorderRadius.circular(16)),
            child: Text('No route: GPS had no fix on this trip',
                style: t.small.copyWith(color: p.textFaint)),
          )
        : ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: TripRouteMap(route: route, zoomable: true));
    final pickers = Row(children: [
      TripChartPicker(
          chart: _chart, onChanged: (c) => setState(() => _chart = c)),
      const Spacer(),
      ChartWindowPicker(
          window: _window, onChanged: (w) => setState(() => _window = w)),
    ]);
    final aligned = dash.sessionLog.aligned(s, now: now);
    final chart = SessionChart(
        chartKey: const Key('trips.chart'),
        spec: spec,
        colors: tripLineColor,
        minWindow: const Duration(minutes: 10),
        session: aligned,
        samples: _samples,
        end: aligned.endedAt ?? aligned.lastSeenAt,
        live: open,
        window: _window,
        emptyText: 'Nothing recorded for this chart');
    final notes = [
      if (r != null)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(
              'Pack resistance is an estimate from '
              '${m[TripMetrics.rSteps]?.round()} quick current steps '
              '(−ΔV/ΔI): pack, cables and connections. Watch its trend.',
              style: t.caption),
        ),
      if (gaps.isNotEmpty) ...[
        const SizedBox(height: 18),
        const SectionLabel('Not recorded on this trip'),
        TripGapNotes(gaps: gaps),
      ],
    ];
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      PaneHeader(
          key: const Key('trips.detail'),
          title: chargeDateText(s.startedAt, now),
          back: true,
          onBack: widget.onBack),
      HudAvoid(
          child: Text(
              open
                  ? 'Driving now'
                  : '${displayClock.time(s.startedAt)} – ${displayClock.time(end)}'
                      '${dist == null ? '' : ' · ${distanceText(dist)}'}'
                      '${m[TripMetrics.distanceSource] == 2 ? ' (GPS)' : ''}',
              style: t.small.copyWith(color: open ? p.accent : p.textDim))),
      const SizedBox(height: 10),
      Expanded(
        child: LayoutBuilder(builder: (context, box) {
          // Wide (the focus layout): the route over the chart on the left,
          // the figures beside them, all on one screen. Beside the stage
          // they stack and scroll.
          if (box.maxWidth >= kWidePane) {
            return Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: HudAvoid(
                      mode: HudAvoidMode.below,
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Expanded(flex: 5, child: map),
                            if (route.length >= 2) const _SpeedLegend(),
                            const SizedBox(height: 10),
                            pickers,
                            Expanded(flex: 6, child: chart),
                            const SizedBox(height: 8),
                          ]),
                    ),
                  ),
                  const SizedBox(width: 32),
                  SizedBox(
                    width: 360,
                    child: HudAvoid(
                      mode: HudAvoidMode.below,
                      child: ListView(
                          key: const Key('trips.figures'),
                          padding: const EdgeInsets.only(bottom: 16),
                          children: [_TripFigures(shown), ...notes]),
                    ),
                  ),
                ]);
          }
          return HudAvoid(
              child: ListView(padding: EdgeInsets.zero, children: [
            SizedBox(height: 190, child: map),
            if (route.length >= 2) const _SpeedLegend(),
            const SizedBox(height: 8),
            pickers,
            SizedBox(height: 220, child: chart),
            const SizedBox(height: 16),
            _TripFigures(shown),
            ...notes,
            const SizedBox(height: 12),
          ]));
        }),
      ),
    ]);
  }
}

/// A trip's figures under their headings (Drive, Energy, Battery,
/// Temperatures), two or more to a row.
class _TripFigures extends StatelessWidget {
  const _TripFigures(this.facts);
  final List<(String, String?, Color?, Set<String>, String)> facts;

  @override
  Widget build(BuildContext context) {
    final groups = <String, List<(String, String?, Color?)>>{};
    for (final (label, value, color, _, group) in facts) {
      (groups[group] ??= []).add((label, value, color));
    }
    return LayoutBuilder(builder: (context, box) {
      const gap = 16.0;
      final cols = math.max(2, (box.maxWidth / 170).floor());
      final w = (box.maxWidth - gap * (cols - 1)) / cols;
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        for (final (i, g) in groups.entries.indexed) ...[
          if (i > 0) const SizedBox(height: 14),
          SectionLabel(g.key),
          Wrap(spacing: gap, runSpacing: 10, children: [
            for (final (label, value, color) in g.value)
              SizedBox(
                  width: w,
                  child: TripFigure(
                      label: label,
                      value: value,
                      color: color,
                      valueKey: Key('trips.fact.$label'))),
          ]),
        ],
      ]);
    });
  }
}

/// A label over its figure; a missing figure is a faint dash, not zero.
class TripFigure extends StatelessWidget {
  const TripFigure(
      {super.key,
      required this.label,
      required this.value,
      this.color,
      this.valueKey,
      this.large = false});
  final String label;
  final String? value;
  final Color? color;
  final Key? valueKey;

  /// The headline size (Trends).
  final bool large;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final v = value;
    final style = large ? t.numberL : t.numberM;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label,
          maxLines: 1, overflow: TextOverflow.ellipsis, style: t.caption),
      const SizedBox(height: 2),
      FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerLeft,
        child: Text(v ?? '—',
            key: valueKey,
            maxLines: 1,
            style: style.copyWith(
                color: v == null ? p.textFaint : (color ?? p.text))),
      ),
    ]);
  }
}

/// A recorded fix and the speed held at it (null when speed was not
/// recorded).
typedef RoutePoint = ({LatLng at, double? mph});

/// The route from a trip's samples, each fix with the speed of the moment.
List<RoutePoint> routeOf(Map<String, List<SamplePoint>> samples) {
  final speed = [
    for (final p in samples[Keys.speedMph] ?? const <SamplePoint>[])
      if (p.value != null) p
  ];
  var i = 0;
  double? mph;
  return [
    for (final (t, lat, lon) in pairLatLon(samples))
      (
        at: LatLng(lat, lon),
        mph: () {
          while (i < speed.length && !speed[i].at.isAfter(t)) {
            mph = speed[i++].value!.abs();
          }
          return mph;
        }()
      )
  ];
}

/// Speed bands of the route colouring (mph lower bounds).
const List<double> kRouteBands = [0, 4, 9, 14];

Color _bandColor(CartPalette p, int band) => switch (band) {
      0 => p.textDim,
      1 => p.accent.withValues(alpha: .55),
      2 => p.accent,
      _ => p.warn,
    };

int _band(double? mph) {
  if (mph == null) return 2;
  var b = 0;
  for (var i = 0; i < kRouteBands.length; i++) {
    if (mph >= kRouteBands[i]) b = i;
  }
  return b;
}

/// The route on the dash's tiles, coloured by speed (slow grey, cruising
/// blue, fast amber), fitted to the trip. One finger never moves it (the
/// list around it scrolls under a finger); with [zoomable], two fingers
/// pinch-zoom and pan it, a double tap zooms in, and once moved a button
/// fits the whole trip again.
class TripRouteMap extends StatefulWidget {
  const TripRouteMap(
      {super.key,
      required this.route,
      this.pin,
      this.pinColor,
      this.zoomable = false});
  final List<RoutePoint> route;

  /// A spot to mark on the route (Trends: where the lowest voltage under
  /// load was), drawn over the start and end dots in [pinColor].
  final LatLng? pin;
  final Color? pinColor;

  /// Pinch zoom, two-finger pan and double-tap zoom.
  final bool zoomable;

  /// What [zoomable] allows: nothing a single finger drags.
  static const zoomFlags = InteractiveFlag.pinchZoom |
      InteractiveFlag.pinchMove |
      InteractiveFlag.doubleTapZoom;

  @override
  State<TripRouteMap> createState() => _TripRouteMapState();
}

class _TripRouteMapState extends State<TripRouteMap> {
  final _map = MapController();

  /// The user moved the camera off the trip's fit.
  bool _moved = false;

  /// The map's size at the last fit; the map can lay out at one size and
  /// settle at another (trip detail), so an untouched map fits again.
  Size? _fitSize;
  bool _ready = false;

  void _refitFor(Size size, List<LatLng> pts) {
    if (_fitSize == size) return;
    final first = _fitSize == null;
    _fitSize = size;
    if (first || _moved || !_ready) return; // initialCameraFit did it
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_moved) _map.fitCamera(_fit(pts));
    });
  }

  CameraFit _fit(List<LatLng> pts) => CameraFit.coordinates(
      coordinates: pts, padding: const EdgeInsets.all(24), maxZoom: 18);

  @override
  void dispose() {
    _map.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final route = widget.route;
    final dash = context.dash;
    final p = context.palette;
    final lines = <Polyline>[];
    var run = <LatLng>[route.first.at];
    var band = _band(route.first.mph);
    for (final r in route.skip(1)) {
      final b = _band(r.mph);
      run.add(r.at);
      if (b != band) {
        lines.add(
            Polyline(points: run, strokeWidth: 5, color: _bandColor(p, band)));
        run = [r.at];
        band = b;
      }
    }
    if (run.length > 1) {
      lines.add(
          Polyline(points: run, strokeWidth: 5, color: _bandColor(p, band)));
    }
    final pts = [for (final r in route) r.at];
    return LayoutBuilder(builder: (context, box) {
      _refitFor(box.biggest, pts);
      return _stack(context, p, dash, lines, pts);
    });
  }

  Widget _stack(BuildContext context, CartPalette p, DashController dash,
      List<Polyline> lines, List<LatLng> pts) {
    final pin = widget.pin;
    final pinColor = widget.pinColor;
    return Stack(children: [
      FlutterMap(
        key: const Key('trips.route'),
        mapController: _map,
        options: MapOptions(
          initialCameraFit: _fit(pts),
          backgroundColor: p.surface,
          interactionOptions: InteractionOptions(
              flags: widget.zoomable
                  ? TripRouteMap.zoomFlags
                  : InteractiveFlag.none),
          onMapReady: () => _ready = true,
          onPositionChanged: (_, gesture) {
            if (gesture && !_moved) setState(() => _moved = true);
          },
        ),
        children: [
          DashTileLayer(tiles: dash.mapTiles, filter: mapTileFilter(p)),
          PolylineLayer(polylines: lines),
          MarkerLayer(markers: [
            for (final (pt, c) in [(pts.first, p.charge), (pts.last, p.text)])
              Marker(
                point: pt,
                width: 14,
                height: 14,
                child: DecoratedBox(
                    decoration: BoxDecoration(
                        color: c,
                        shape: BoxShape.circle,
                        border: Border.all(color: p.surface, width: 2))),
              ),
            if (pin case final at?)
              Marker(
                key: const Key('trips.route.pin'),
                point: at,
                width: 22,
                height: 22,
                child: DecoratedBox(
                    decoration: BoxDecoration(
                        color: pinColor ?? p.warn,
                        shape: BoxShape.circle,
                        border: Border.all(color: p.surface, width: 3))),
              ),
          ]),
        ],
      ),
      Positioned(
        right: 8,
        bottom: 4,
        child: Text(dash.mapTiles.attribution,
            style: context.type.caption
                .copyWith(fontSize: 11, color: p.textFaint)),
      ),
      if (_moved)
        Positioned(
          top: 6,
          right: 6,
          child: Material(
            color: p.surface.withValues(alpha: .85),
            shape: const CircleBorder(),
            child: IconButton(
              key: const Key('trips.route.fit'),
              tooltip: 'Show the whole trip',
              iconSize: 22,
              color: p.text,
              icon: const Icon(Icons.fit_screen_rounded),
              onPressed: () {
                _map.fitCamera(_fit(pts));
                setState(() => _moved = false);
              },
            ),
          ),
        ),
    ]);
  }
}

class _SpeedLegend extends StatelessWidget {
  const _SpeedLegend();

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type.caption.copyWith(fontSize: 13);
    String label(int i) => i + 1 < kRouteBands.length
        ? '${kRouteBands[i].round()}–${kRouteBands[i + 1].round()}'
        : '${kRouteBands[i].round()}+ mph';
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(children: [
        for (var i = 0; i < kRouteBands.length; i++) ...[
          Container(
              width: 16,
              height: 5,
              decoration: BoxDecoration(
                  color: _bandColor(p, i),
                  borderRadius: BorderRadius.circular(3))),
          const SizedBox(width: 5),
          Text(label(i), style: t),
          const SizedBox(width: 14),
        ],
      ]),
    );
  }
}

double _sec(DateTime t) => t.millisecondsSinceEpoch / 1000;

/// Trends date ticks from [a] to [b] (epoch seconds), on the owner's
/// calendar ([displayClock]): midnights, every 1, 2, 7, 14, 28 … days so
/// there are at most [maxTicks]; under two days, whole hours instead
/// (every 1, 2, 3, 6 or 12), so trips on one day still get an axis. Each
/// tick is built from its calendar date, so DST changes cannot shift it.
List<double> tripDayTicks(double a, double b, {int maxTicks = 24}) {
  if (!(b > a)) return const [];
  DateTime at(double t) =>
      DateTime.fromMillisecondsSinceEpoch((t * 1000).round());
  final w0 = displayClock.wall(at(a));
  final span = b - a;
  if (span < 2 * 86400) {
    final step = [1, 2, 3, 6, 12]
        .firstWhere((h) => span / (h * 3600) <= maxTicks, orElse: () => 24);
    final out = <double>[];
    for (var h = 0;; h += step) {
      final t = _sec(displayClock.instantOf(w0.year, w0.month, w0.day, h));
      if (t > b) break;
      if (t >= a) out.add(t);
    }
    return out;
  }
  var stride = 1;
  for (final d in [1, 2, 7, 14]) {
    stride = d;
    if (span / (d * 86400) <= maxTicks) break;
    stride = 28;
  }
  while (span / (stride * 86400) > maxTicks) {
    stride *= 2;
  }
  final out = <double>[];
  for (var d = 0;; d += stride) {
    final t = _sec(displayClock.instantOf(w0.year, w0.month, w0.day + d));
    if (t > b) break;
    if (t >= a) out.add(t);
  }
  return out;
}

/// A Trends tick's label: the date at midnight ("Oct 16"), else the time.
String tripTickText(double t) {
  final at = DateTime.fromMillisecondsSinceEpoch((t * 1000).round());
  final w = displayClock.wall(at);
  if (w.hour == 0 && w.minute == 0) return '${_months[w.month - 1]} ${w.day}';
  return displayClock.time(at);
}

/// The median of [sorted] (the mean of the middle two for an even count).
double? medianOf(List<double> sorted) {
  if (sorted.isEmpty) return null;
  final n = sorted.length;
  return n.isOdd ? sorted[n ~/ 2] : (sorted[n ~/ 2 - 1] + sorted[n ~/ 2]) / 2;
}

/// Trips › Trends: Wh/mi and the lowest voltage under load per trip (the
/// start of the battery-health story: a pack that sags lower for the same
/// driving is ageing), and the resistance estimate's median. One chart
/// per figure, on one date axis: each keeps its own scale with nothing to
/// match up, and each trip is a dot (no curve between trips). The figures
/// show whatever was measured; each chart says on its own when it has
/// nothing yet, or only one trip.
///
/// Tapping a dot picks that trip: both charts ring its dots and the left
/// column shows its route with a pin where the lowest voltage under load
/// was (when GPS had a fix), its figures, and a way into the trip.
class TripTrendsView extends StatefulWidget {
  const TripTrendsView({super.key, this.onOpen});

  /// Opens a trip's detail (the Trips pane's detail view).
  final void Function(TripEntry entry)? onOpen;

  /// Trips on the chart (the newest finished ones).
  static const count = 30;

  @override
  State<TripTrendsView> createState() => _TripTrendsViewState();
}

class _TripTrendsViewState extends State<TripTrendsView> {
  int? _selectedId;

  /// The stacked layout's list: a picked trip's card is at its top, so
  /// picking one scrolls up to it.
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const count = TripTrendsView.count;
    final dash = context.dash;
    final p = context.palette;
    final t = context.type;
    return ListenableBuilder(
      listenable: dash.sessionLog,
      builder: (context, _) {
        // One more than [count]: the running trip may be the newest.
        final closed = [
          for (final e
              in dash.sessionLog.trips(sim: tripsSim(dash), limit: count + 1))
            if (!e.session.isOpen) e
        ];
        final trips = closed.take(count).toList().reversed.toList();
        double sec(TripEntry e) => _sec(e.session.startedAt);
        final selected =
            trips.where((e) => e.session.id == _selectedId).firstOrNull;
        // Dots carry their trip's session id: two trips may share a start
        // time (a clock reset), never an id.
        void pick(ChartPoint p) {
          final id = p.id;
          if (id is! int) return;
          setState(() => _selectedId = id == _selectedId ? null : id);
          if (_selectedId != null && _scroll.hasClients) {
            if (MediaQuery.disableAnimationsOf(context)) {
              _scroll.jumpTo(0);
            } else {
              _scroll.animateTo(0,
                  duration: const Duration(milliseconds: 250),
                  curve: Curves.easeOut);
            }
          }
        }

        final whmi = [
          for (final e in trips)
            if (e.whPerMile != null)
              ChartPoint(sec(e), e.whPerMile!, id: e.session.id)
        ];
        final volts = [
          for (final e in trips)
            if (e.minVolts != null)
              ChartPoint(sec(e), e.minVolts!, id: e.session.id)
        ];
        final rs = [
          for (final e in trips)
            if (e.metrics[TripMetrics.rPackMohm] != null)
              e.metrics[TripMetrics.rPackMohm]!
        ]..sort();
        if (trips.isEmpty) {
          return HudAvoid(
            child: Padding(
              padding: const EdgeInsets.only(top: 40),
              child: Text(
                  'No finished trips yet. Each trip adds its Wh/mi and its '
                  'lowest voltage under load here.',
                  key: const Key('trips.trends.empty'),
                  style: t.small.copyWith(color: p.textDim)),
            ),
          );
        }
        double? avg(List<ChartPoint> l) => l.isEmpty
            ? null
            : l.map((x) => x.v).reduce((a, b) => a + b) / l.length;
        final minX = sec(trips.first);
        final maxX = math.max(sec(trips.last), minX + 1);
        final pad = (maxX - minX) * .04 + 1800;
        Widget chart(String id, ChartLine line, String none,
            {bool dates = true}) {
          if (line.points.isEmpty) {
            return Container(
              key: Key('trips.trends.$id.none'),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                  border: Border.all(color: p.line),
                  borderRadius: BorderRadius.circular(12)),
              child: Text(none,
                  textAlign: TextAlign.center,
                  style: t.small.copyWith(color: p.textFaint)),
            );
          }
          return TimeSeriesChart(
            key: Key('trips.trends.$id'),
            lines: [line],
            minX: minX - pad,
            maxX: maxX + pad,
            gapSeconds: double.infinity,
            xTicks: tripDayTicks,
            xLabel: dates ? tripTickText : (_) => '',
            onDotTap: pick,
            selectedId: _selectedId,
          );
        }

        // The unit rides on the title line, not on a line of its own
        // above the axis. The one-trip hint wraps under it when the pane
        // is narrow; the title and its unit stay together.
        Widget title(String text, String unit, Color c, int n) => Padding(
              padding: const EdgeInsets.only(bottom: 2),
              child: Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 10,
                  runSpacing: 2,
                  children: [
                    Row(mainAxisSize: MainAxisSize.min, children: [
                      Container(
                          width: 10,
                          height: 10,
                          decoration:
                              BoxDecoration(color: c, shape: BoxShape.circle)),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(text,
                            style:
                                t.small.copyWith(fontWeight: FontWeight.w700)),
                      ),
                      const SizedBox(width: 8),
                      Text(unit,
                          key: Key('trips.trends.unit.$unit'),
                          style: t.small
                              .copyWith(color: c, fontWeight: FontWeight.w700)),
                    ]),
                    if (n == 1)
                      Text('1 trip so far: a trend needs two',
                          style: t.caption.copyWith(color: p.textDim)),
                  ]),
            );
        final energy = chart(
            'whmi',
            ChartLine(
                label: 'Wh/mi',
                color: p.accent,
                minSpan: 40,
                dots: true,
                points: whmi),
            'No trip has Wh/mi yet: it needs pack current and distance',
            dates: volts.isEmpty);
        final sag = chart(
            'volts',
            ChartLine(
                label: 'Low V',
                color: p.warn,
                minSpan: 2,
                decimals: 1,
                dots: true,
                points: volts),
            'No trip has a voltage under load yet: it needs pack voltage '
                'and current');
        final lowest = volts.isEmpty
            ? null
            : '${volts.map((x) => x.v).reduce(math.min).toStringAsFixed(1)} V';
        final r = medianOf(rs);
        final figures = [
          TripFigure(
              label: 'Average energy use',
              value: avg(whmi) == null ? null : '${avg(whmi)!.round()} Wh/mi',
              color: p.accent,
              large: true,
              valueKey: const Key('trips.trend.Average Wh/mi')),
          TripFigure(
              label: 'Lowest under load',
              value: lowest,
              color: p.warn,
              large: true,
              valueKey: const Key('trips.trend.Lowest under load')),
          TripFigure(
              label: 'Pack resistance',
              value: r == null ? null : '≈ ${r.round()} mΩ',
              large: true,
              valueKey: const Key('trips.trend.Pack resistance')),
        ];
        final note = Text(
            'For the same kind of driving, rising Wh/mi or a lower voltage '
            'under load points at the pack (or tyres, brakes). The '
            "resistance is the median of the trips' estimates.",
            style: t.caption);
        final span =
            trips.length == 1 ? 'Last trip' : 'Last ${trips.length} trips';
        final card = selected == null
            ? null
            : TrendTripCard(
                key: ValueKey('trips.trends.card.${selected.session.id}'),
                entry: selected,
                onOpen: widget.onOpen,
                onClose: () => setState(() => _selectedId = null));
        final hint = Text('Tap a dot to see that trip on the map',
            key: const Key('trips.trends.hint'),
            style: t.caption.copyWith(color: p.textDim));
        final energyTitle =
            title('Energy use per trip', 'Wh/mi', p.accent, whmi.length);
        final sagTitle = title(
            'Lowest voltage under load per trip', 'V', p.warn, volts.length);
        return LayoutBuilder(builder: (context, box) {
          if (box.maxWidth >= kWidePane) {
            return Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    width: 250,
                    child: HudAvoid(
                      mode: HudAvoidMode.below,
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(span,
                                style: t.small.copyWith(color: p.textDim)),
                            // A picked trip's card takes the column; closing
                            // it brings the figures back.
                            if (card != null) ...[
                              const SizedBox(height: 10),
                              Expanded(child: card),
                            ] else ...[
                              for (final f in figures) ...[
                                const SizedBox(height: 22),
                                f,
                              ],
                              const Spacer(),
                              hint,
                              const SizedBox(height: 6),
                              note,
                            ],
                            const SizedBox(height: 12),
                          ]),
                    ),
                  ),
                  const SizedBox(width: 32),
                  Expanded(
                    child: HudAvoid(
                      mode: HudAvoidMode.below,
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            energyTitle,
                            Expanded(child: energy),
                            const SizedBox(height: 10),
                            sagTitle,
                            Expanded(child: sag),
                            const SizedBox(height: 6),
                          ]),
                    ),
                  ),
                ]);
          }
          return HudAvoid(
              child: ListView(
                  controller: _scroll,
                  padding: EdgeInsets.zero,
                  children: [
                Text(span, style: t.small.copyWith(color: p.textDim)),
                const SizedBox(height: 10),
                // A picked trip's card takes the figures' place, on top.
                if (card != null)
                  SizedBox(height: 280, child: card)
                else
                  Row(children: [for (final f in figures) Expanded(child: f)]),
                const SizedBox(height: 18),
                energyTitle,
                SizedBox(height: 180, child: energy),
                const SizedBox(height: 10),
                sagTitle,
                SizedBox(height: 200, child: sag),
                const SizedBox(height: 12),
                if (card == null) hint,
                const SizedBox(height: 12),
                note,
                const SizedBox(height: 12),
              ]));
        });
      },
    );
  }
}

/// The trip picked on Trends: when it was, a small route map with a pin
/// where the lowest voltage under load was (when GPS had a fix), its Wh/mi
/// and lowest voltage, and a way into the trip.
class TrendTripCard extends StatefulWidget {
  const TrendTripCard(
      {super.key, required this.entry, required this.onClose, this.onOpen});
  final TripEntry entry;
  final VoidCallback onClose;
  final void Function(TripEntry entry)? onOpen;

  @override
  State<TrendTripCard> createState() => _TrendTripCardState();
}

class _TrendTripCardState extends State<TrendTripCard> {
  /// Read once when the trip is picked (and on Retry). Null: the store
  /// failed to read it, which is not the same as "no GPS".
  ({List<RoutePoint> route, LatLng? pin})? _read;
  bool _loaded = false;

  /// What the card needs (and their v1 aliases, added by the log): far
  /// fewer rows than the detail's full set.
  static const _keys = [
    Keys.speedMph,
    Keys.batteryVoltage,
    Keys.batteryCurrent,
    Keys.gpsLat,
    Keys.gpsLon,
  ];

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_loaded) _load();
  }

  void _load() {
    _loaded = true;
    final log = context.dash.sessionLog;
    final samples = log.trySamplesFor(widget.entry.session, keys: _keys);
    _read = samples == null
        ? null
        : (
            route: routeOf(samples),
            pin: lowestLoadSpot(samples, log.tripAnalyzer)
          );
  }

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    final p = context.palette;
    final t = context.type;
    final e = widget.entry;
    final read = _read;
    final route = read?.route ?? const <RoutePoint>[];
    final mapShown = route.length >= 2;
    final pin = mapShown ? read?.pin : null;
    final open = widget.onOpen;
    Widget box(Key key, String text, {Widget? action}) => Container(
          key: key,
          alignment: Alignment.center,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
              border: Border.all(color: p.line),
              borderRadius: BorderRadius.circular(12)),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(text,
                textAlign: TextAlign.center,
                style: t.caption.copyWith(color: p.textFaint)),
            if (action != null) action,
          ]),
        );
    final facts = [
      if (e.whPerMile case final w?) '${w.round()} Wh/mi',
      if (e.minVolts case final v?) 'lowest ${v.toStringAsFixed(1)} V',
      if (e.miles case final m?) '${m.toStringAsFixed(1)} mi',
    ].join(' · ');
    return Column(
        key: const Key('trips.trends.card'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: [
            Expanded(
              child: Text(chargeDateText(e.session.startedAt, dash.now()),
                  key: const Key('trips.trends.card.when'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.small.copyWith(fontWeight: FontWeight.w700)),
            ),
            IconButton(
              key: const Key('trips.trends.card.close'),
              tooltip: 'Close',
              visualDensity: VisualDensity.compact,
              onPressed: widget.onClose,
              icon: Icon(Icons.close_rounded, color: p.textDim),
            ),
          ]),
          const SizedBox(height: 6),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: read == null
                  ? box(const Key('trips.trends.card.failed'),
                      "Couldn't read this trip's recording",
                      action: TextButton(
                          key: const Key('trips.trends.card.retry'),
                          onPressed: () => setState(_load),
                          child: Text('Retry',
                              style: t.small.copyWith(
                                  color: p.accent,
                                  fontWeight: FontWeight.w700))))
                  : !mapShown
                      ? box(
                          const Key('trips.trends.card.nomap'),
                          route.isEmpty
                              ? 'No route: GPS had no fix on this trip'
                              : 'No route: GPS had only one fix on this trip')
                      : TripRouteMap(
                          route: route,
                          pin: pin,
                          pinColor: p.warn,
                          zoomable: true),
            ),
          ),
          const SizedBox(height: 8),
          if (facts.isNotEmpty)
            Text(facts,
                key: const Key('trips.trends.card.facts'),
                style: t.caption.copyWith(color: p.text)),
          if (pin != null) ...[
            const SizedBox(height: 4),
            Row(children: [
              Container(
                  width: 10,
                  height: 10,
                  decoration:
                      BoxDecoration(color: p.warn, shape: BoxShape.circle)),
              const SizedBox(width: 6),
              Text('Lowest voltage under load',
                  style: t.caption.copyWith(color: p.textDim)),
            ]),
          ],
          if (open != null)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                key: const Key('trips.trends.card.open'),
                style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    minimumSize: const Size(0, 44)),
                onPressed: () => open(e),
                child: Text('Open trip ›',
                    style: t.small.copyWith(
                        color: p.accent, fontWeight: FontWeight.w700)),
              ),
            ),
        ]);
  }
}

/// Where the lowest voltage under load was. Positions are rebuilt in
/// time order inside that moment's recording part, each axis held until
/// its next reading and every reading at one instant applied together, so
/// a position is only ever a latitude and longitude that stood together. A position counts when both of its readings are
/// within [within] of the moment; the one whose older reading is nearest
/// wins. Null without GPS, load, or a fresh enough position.
LatLng? lowestLoadSpot(
    Map<String, List<SamplePoint>> samples, TripAnalyzer analyzer,
    {Duration within = const Duration(minutes: 1)}) {
  final low = analyzer.minVLoadAt(samples);
  if (low == null) return null;
  final events = [
    for (final (axis, key) in [(0, Keys.gpsLat), (1, Keys.gpsLon)])
      for (final p in samples[key] ?? const <SamplePoint>[])
        if (p.value != null && p.part == low.part) (axis, p),
  ]..sort((a, b) => a.$2.at.compareTo(b.$2.at));
  SamplePoint? lat, lon;
  (Duration, LatLng)? best;
  for (var i = 0; i < events.length; i++) {
    // Every reading at one instant first: a fix that updates both axes
    // together is one position, never half of it.
    final now = events[i].$2.at;
    for (; i < events.length && events[i].$2.at == now; i++) {
      final (axis, p) = events[i];
      if (axis == 0) {
        lat = p;
      } else {
        lon = p;
      }
    }
    i--;
    final la = lat, lo = lon;
    if (la == null || lo == null) continue;
    final dLat = la.at.difference(low.at).abs();
    final dLon = lo.at.difference(low.at).abs();
    if (dLat > within || dLon > within) continue;
    final d = dLat > dLon ? dLat : dLon;
    if (best == null || d < best.$1) {
      best = (d, LatLng(la.value!, lo.value!));
    }
  }
  return best?.$2;
}
