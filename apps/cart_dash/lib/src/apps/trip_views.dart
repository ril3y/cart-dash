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
    final open = log.currentTrip;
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
/// as it goes. Rebuilt when the log writes, not per bus update.
class LiveTripChart extends StatefulWidget {
  const LiveTripChart({super.key});

  @override
  State<LiveTripChart> createState() => _LiveTripChartState();
}

class _LiveTripChartState extends State<LiveTripChart> {
  Widget? _built;
  (int, CartPalette, TripChart, Duration?)? _builtFor;

  // The owner's picks; kept while the app runs.
  static TripChart _chart = TripChart.speed;
  static Duration? _window;

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    final log = dash.sessionLog;
    final palette = context.palette;
    return Column(children: [
      Row(children: [
        TripChartPicker(
            chart: _chart, onChanged: (c) => setState(() => _chart = c)),
        const Spacer(),
        ChartWindowPicker(
            window: _window, onChanged: (w) => setState(() => _window = w)),
      ]),
      const SizedBox(height: 4),
      Expanded(
        child: ListenableBuilder(
          listenable: log,
          builder: (context, _) {
            final key = (log.revision, palette, _chart, _window);
            if (_builtFor == key && _built != null) return _built!;
            _builtFor = key;
            final now = dash.now();
            final spec = _spec(_chart);
            final open = log.currentTrip;
            return _built = SessionChart(
              chartKey: const Key('trips.chart'),
              spec: spec,
              colors: tripLineColor,
              minWindow: const Duration(minutes: 10),
              session: open ??
                  SessionRecord(
                      type: SessionTypes.trip,
                      sim: false,
                      startedAt: now,
                      lastSeenAt: now),
              samples: open == null
                  ? const {}
                  : {for (final k in spec.keys) k: log.liveTrip(k)},
              end: now,
              live: open != null,
              window: _window,
              emptyText: open == null
                  ? 'The trip shows here while driving'
                  : 'Recording the trip…',
            );
          },
        ),
      ),
    ]);
  }
}

/// Trips › History: every kept trip, newest first.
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
          return Padding(
            padding: const EdgeInsets.only(top: 40),
            child: Text(
              'No trips recorded yet.\nEvery drive from key on to key off is '
              'logged once it passes '
              '${distanceText(dash.sessionLog.tripKeepMeters)}.',
              key: const Key('trips.history.empty'),
              style: t.small,
            ),
          );
        }
        return HudAvoid(
            child: ListView.separated(
          key: const Key('trips.history'),
          padding: EdgeInsets.zero,
          itemCount: list.length,
          separatorBuilder: (_, __) => Divider(height: 1, color: p.line),
          itemBuilder: (context, i) {
            final e = list[i];
            final s = e.session;
            final open = s.isOpen;
            final dur = durationText(
                (open ? now : s.endedAt!).difference(s.startedAt).inMinutes);
            final mi = e.miles;
            final w = e.whPerMile;
            return InkWell(
              key: Key('trips.history.$i'),
              onTap: () => onOpen(e),
              child: SizedBox(
                height: 76,
                child: Row(children: [
                  Container(
                    width: 6,
                    height: 44,
                    decoration: BoxDecoration(
                      color: open ? p.accent : p.accent.withValues(alpha: .35),
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(chargeDateText(s.startedAt, now),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style:
                                t.body.copyWith(fontWeight: FontWeight.w700)),
                        Text(
                            [
                              if (open) 'Driving now',
                              dur ?? '—',
                              if (mi != null) '${mi.toStringAsFixed(1)} mi',
                            ].join(' · '),
                            maxLines: 1,
                            style: t.small
                                .copyWith(color: open ? p.accent : p.textDim)),
                      ],
                    ),
                  ),
                  Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(w == null ? '— Wh/mi' : '${w.round()} Wh/mi',
                          style: t.numberM.copyWith(
                              color: w == null ? p.textFaint : p.text)),
                      Text(
                          e.minVolts == null
                              ? ''
                              : 'low ${fixed(e.minVolts, 1)} V',
                          style: t.caption),
                    ],
                  ),
                  const SizedBox(width: 6),
                  Icon(Icons.chevron_right_rounded, color: p.textFaint),
                ]),
              ),
            );
          },
        ));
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
    final facts = <(String, String?, Color?, Set<String>)>[
      (
        'Distance',
        dist == null ? null : distanceText(dist),
        null,
        const {'distance'}
      ),
      (
        'Duration',
        durationText(end.difference(s.startedAt).inSeconds / 60),
        null,
        const {}
      ),
      (
        'Moving time',
        v(TripMetrics.movingS, (x) => durationText(x / 60)!),
        null,
        const {'speed'}
      ),
      (
        'Average speed',
        v(TripMetrics.avgMph, (x) => '${x.toStringAsFixed(1)} mph'),
        null,
        const {'speed', 'distance'}
      ),
      (
        'Top speed',
        v(TripMetrics.maxMph, (x) => '${x.round()} mph'),
        p.accent,
        const {'speed'}
      ),
      (
        'Wh/mi',
        v(TripMetrics.whPerMi, (x) => '${x.round()}'),
        null,
        const {...energy, 'distance'}
      ),
      ('Energy used', energyText(m[TripMetrics.whOut]), null, energy),
      ('Regen', energyText(m[TripMetrics.whRegen]), p.charge, energy),
      ('Net', energyText(m[TripMetrics.whNet]), null, energy),
      (
        'Ah out',
        v(TripMetrics.ahOut, (x) => '${x.toStringAsFixed(1)} Ah'),
        null,
        energy
      ),
      (
        'Peak current',
        v(TripMetrics.peakA, (x) => '${x.round()} A'),
        p.warn,
        const {'current'}
      ),
      (
        'Lowest under load',
        v(TripMetrics.minVLoad, (x) => '${x.toStringAsFixed(1)} V'),
        null,
        energy
      ),
      ('Pack resistance', r == null ? null : '≈ ${r.round()} mΩ', null, energy),
      (
        'State of charge',
        soc1 == null
            ? null
            : '${soc0 == null ? '' : '${fixed(soc0)} → '}${fixed(soc1)} %',
        null,
        const {'soc'}
      ),
      (
        'Motor temp',
        v(TripMetrics.motorTempMax, (x) => '${x.round()} °C max'),
        null,
        const {'temps'}
      ),
      (
        'Controller temp',
        v(TripMetrics.ctrlTempMax, (x) => '${x.round()} °C max'),
        null,
        const {'temps'}
      ),
    ];
    final shown = [
      for (final f in facts)
        if (!f.$4.any(missing.contains)) f
    ];
    final route = routeOf(_samples);
    final spec = _spec(_chart);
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
      const SizedBox(height: 8),
      Expanded(
        // The route, the chart and the figures scroll under the HUD: they
        // keep beside it.
        child: HudAvoid(
            child: ListView(padding: EdgeInsets.zero, children: [
          SizedBox(
            height: 190,
            child: route.length < 2
                ? Container(
                    key: const Key('trips.route.none'),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                        color: p.surface,
                        borderRadius: BorderRadius.circular(16)),
                    child: Text('No route: GPS had no fix on this trip',
                        style: t.small.copyWith(color: p.textFaint)),
                  )
                : ClipRRect(
                    borderRadius: BorderRadius.circular(16),
                    child: TripRouteMap(route: route)),
          ),
          if (route.length >= 2) const _SpeedLegend(),
          const SizedBox(height: 8),
          Row(children: [
            TripChartPicker(
                chart: _chart, onChanged: (c) => setState(() => _chart = c)),
            const Spacer(),
            ChartWindowPicker(
                window: _window, onChanged: (w) => setState(() => _window = w)),
          ]),
          SizedBox(
            height: 220,
            child: SessionChart(
                chartKey: const Key('trips.chart'),
                spec: spec,
                colors: tripLineColor,
                minWindow: const Duration(minutes: 10),
                session: s,
                samples: _samples,
                end: end,
                live: open,
                window: _window,
                emptyText: 'Nothing recorded for this chart'),
          ),
          const SizedBox(height: 12),
          Wrap(runSpacing: 14, children: [
            for (final (label, value, color, _) in shown)
              SizedBox(
                width: 170,
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(label, style: t.caption),
                      Text(value ?? '—',
                          key: Key('trips.fact.$label'),
                          maxLines: 1,
                          style: t.numberM.copyWith(
                              color: value == null
                                  ? p.textFaint
                                  : (color ?? p.text))),
                    ]),
              ),
          ]),
          if (r != null)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(
                  'Pack resistance is an estimate from '
                  '${m[TripMetrics.rSteps]?.round()} quick current steps '
                  '(−ΔV/ΔI): pack, cables and connections. Watch its trend.',
                  style: t.caption),
            ),
          if (gaps.isNotEmpty) ...[
            const SizedBox(height: 14),
            const SectionLabel('Not recorded on this trip'),
            TripGapNotes(gaps: gaps),
          ],
          const SizedBox(height: 12),
        ])),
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
/// blue, fast amber), fitted to the trip; not draggable (the detail list
/// scrolls under a finger).
class TripRouteMap extends StatelessWidget {
  const TripRouteMap({super.key, required this.route});
  final List<RoutePoint> route;

  @override
  Widget build(BuildContext context) {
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
    return Stack(children: [
      FlutterMap(
        key: const Key('trips.route'),
        options: MapOptions(
          initialCameraFit: CameraFit.coordinates(
              coordinates: pts, padding: const EdgeInsets.all(24), maxZoom: 18),
          backgroundColor: p.surface,
          interactionOptions:
              const InteractionOptions(flags: InteractiveFlag.none),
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

/// Trips › Trends: Wh/mi and the lowest voltage under load per trip (the
/// start of the battery-health story: a pack that sags lower for the same
/// driving is ageing), and the resistance estimate's median.
class TripTrendsView extends StatelessWidget {
  const TripTrendsView({super.key});

  /// Trips on the chart (newest).
  static const count = 30;

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    final p = context.palette;
    final t = context.type;
    return ListenableBuilder(
      listenable: dash.sessionLog,
      builder: (context, _) {
        final trips = [
          for (final e in dash.sessionLog
              .trips(sim: tripsSim(dash), limit: count)
              .reversed)
            if (!e.session.isOpen) e
        ];
        double sec(TripEntry e) =>
            e.session.startedAt.millisecondsSinceEpoch / 1000;
        final whmi = [
          for (final e in trips)
            if (e.whPerMile != null) ChartPoint(sec(e), e.whPerMile!)
        ];
        final volts = [
          for (final e in trips)
            if (e.minVolts != null) ChartPoint(sec(e), e.minVolts!)
        ];
        final rs = [
          for (final e in trips)
            if (e.metrics[TripMetrics.rPackMohm] != null)
              e.metrics[TripMetrics.rPackMohm]!
        ]..sort();
        double? avg(List<ChartPoint> l) => l.isEmpty
            ? null
            : l.map((x) => x.v).reduce((a, b) => a + b) / l.length;
        final minX = trips.isEmpty ? 0.0 : sec(trips.first);
        final maxX = trips.isEmpty ? 1.0 : math.max(sec(trips.last), minX + 1);
        final pad = (maxX - minX) * .04 + 1;
        return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                  trips.isEmpty
                      ? 'Trends need a few trips'
                      : 'Last ${trips.length} trip${trips.length == 1 ? '' : 's'}',
                  style: t.small.copyWith(color: p.textDim)),
              const SizedBox(height: 8),
              SizedBox(
                height: 260,
                child: TimeSeriesChart(
                  key: const Key('trips.trends'),
                  lines: [
                    ChartLine(
                        label: 'Wh/mi',
                        unit: 'Wh/mi',
                        color: p.accent,
                        minSpan: 40,
                        points: whmi),
                    ChartLine(
                        label: 'Low V',
                        unit: 'V',
                        side: ChartSide.right,
                        color: p.warn,
                        minSpan: 4,
                        decimals: 1,
                        points: volts),
                  ],
                  minX: minX - pad,
                  maxX: maxX + pad,
                  gapSeconds: double.infinity,
                  xLabel: (x) => shortDateText(
                      DateTime.fromMillisecondsSinceEpoch((x * 1000).round()),
                      dash.now()),
                  emptyText:
                      'Wh/mi and the lowest voltage under load, per trip, '
                      'once two trips have them',
                ),
              ),
              const SizedBox(height: 14),
              Wrap(runSpacing: 14, children: [
                for (final (label, value, color) in [
                  ('Average Wh/mi', avg(whmi)?.round().toString(), p.accent),
                  (
                    'Lowest under load',
                    volts.isEmpty
                        ? null
                        : '${volts.map((x) => x.v).reduce(math.min).toStringAsFixed(1)} V',
                    p.warn
                  ),
                  (
                    'Pack resistance',
                    rs.isEmpty ? null : '≈ ${rs[rs.length ~/ 2].round()} mΩ',
                    p.text
                  ),
                ])
                  SizedBox(
                    width: 170,
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(label, style: t.caption),
                          Text(value ?? '—',
                              key: Key('trips.trend.$label'),
                              maxLines: 1,
                              style: t.numberM.copyWith(
                                  color: value == null ? p.textFaint : color)),
                        ]),
                  ),
              ]),
              const SizedBox(height: 12),
              Text(
                  'For the same kind of driving, rising Wh/mi or a lower voltage '
                  'under load points at the pack (or tyres, brakes). The '
                  'resistance is an estimate (median over trips).',
                  style: t.caption),
            ]);
      },
    );
  }
}
