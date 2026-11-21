import 'package:cart_core/cart_core.dart';
import 'package:cart_log/cart_log.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../dash_controller.dart';
import '../format.dart';
import '../log/session_log.dart';
import '../shell/pane.dart';
import '../time/wall_clock.dart';

/// Charges recorded from the simulator are listed only while the charger is
/// simulated, real ones only while it is live.
bool chargesSim(DashController dash) =>
    dash.backend.config.charger == SourceMode.sim;

/// Stage tint for chart bands: deeper green as the charge goes on.
Color stageTint(CartPalette p, String stage) {
  final a = switch (stage) {
    'bulk' => .07,
    'absorb' => .12,
    'finish' => .16,
    'equalize' || 'balance' => .21,
    _ => .10,
  };
  // Post-charge stages in the accent blue, like the stage bar.
  final base = stage == 'equalize' || stage == 'balance' ? p.accent : p.charge;
  return base.withValues(alpha: p.isNight ? a * 1.4 : a);
}

String stageName(String s) => switch (s) {
      'bulk' => 'Bulk',
      'absorb' => 'Absorb',
      'finish' => 'Finish',
      'equalize' => 'Equalize',
      'balance' => 'Balance',
      _ => s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}',
    };

double _sec(DateTime t) => t.millisecondsSinceEpoch / 1000;

/// Binds [ChartSpec] signals of one session to a [TimeSeriesChart]: for a
/// charge, volts (blue, left) and amps (green, right) with stage bands;
/// other specs pass their own [colors] (a trip's draw amps are not green).
class SessionChart extends StatelessWidget {
  const SessionChart({
    super.key,
    required this.session,
    required this.samples,
    required this.end,
    this.live = false,
    this.spec = ChartSpec.charge,
    this.emptyText,
    this.window,
    this.colors,
    this.minWindow = defaultMinWindow,
    this.chartKey = const Key('charging.chart'),
    this.zoomable = false,
    this.viewEpoch = 0,
  });

  final SessionRecord session;
  final Map<String, List<SamplePoint>> samples;

  /// Right edge of the time axis (now while live).
  final DateTime end;
  final bool live;
  final ChartSpec spec;
  final String? emptyText;

  /// Show the last [window] of the session, ending at [end], across the
  /// whole width (null = the whole session). A session shorter than the
  /// window fills the width too: there is nothing older to show.
  final Duration? window;

  /// Pinch to zoom and drag to pan (see [TimeSeriesChart.zoomable]); the
  /// view can range over the whole session and the chosen window.
  final bool zoomable;

  /// A new value drops the zoom (a window button was tapped).
  final int viewEpoch;

  /// Line colour per signal (default: left blue, right green).
  final Color Function(PlotSignal s, CartPalette p)? colors;

  /// A session only seconds old still gets a readable axis (the line grows
  /// into it); anything longer fills the width.
  final Duration minWindow;
  static const defaultMinWindow = Duration(minutes: 2);
  final Key chartKey;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final w = window;
    final start = w != null && end.difference(session.startedAt) > w
        ? end.subtract(w)
        : session.startedAt;
    final right =
        end.difference(start) < minWindow ? start.add(minWindow) : end;
    final boundsStart = session.startedAt;
    final lines = [
      for (final s in spec.signals)
        ChartLine(
          label: s.label,
          unit: s.unit ?? '',
          side: s.axis == ChartAxis.left ? ChartSide.left : ChartSide.right,
          color: colors?.call(s, p) ??
              (s.axis == ChartAxis.left ? p.accent : p.charge),
          zeroBased: s.zeroBased,
          minSpan: s.axis == ChartAxis.left ? 4 : 10,
          points: [
            for (final pt in samples[s.key] ?? const <SamplePoint>[])
              if (pt.value case final v?) ChartPoint(_sec(pt.at), s.plotted(v))
          ],
        ),
    ];
    final bandKey = spec.bandKey;
    final bands = bandKey == null
        ? const <ChartBand>[]
        : [
            for (final b in bandsFrom(samples[bandKey] ?? const [], end,
                hidden: {...spec.hiddenBands, 'done'}))
              ChartBand(stageName(b.label), _sec(b.from), _sec(b.to),
                  stageTint(p, b.label)),
          ];
    return TimeSeriesChart(
      key: chartKey,
      lines: lines,
      bands: bands,
      minX: _sec(start),
      maxX: _sec(right),
      live: live,
      xLabel: (t) => displayClock
          .time(DateTime.fromMillisecondsSinceEpoch((t * 1000).round())),
      emptyText: emptyText,
      zoomable: zoomable,
      boundsMinX: _sec(boundsStart),
      boundsMaxX: _sec(right),
      viewId: (session.startedAt, window, viewEpoch),
    );
  }
}

/// The hero chart on Charging › Now: the charge being recorded, growing as
/// it goes; between charges, the last one (faded label).
///
/// The pane above rebuilds at the bus rate; this one rebuilds only when the
/// log writes (every few seconds while charging), so the chart is laid out
/// and painted once per batch of samples, not per bus update.
class LiveChargeChart extends StatefulWidget {
  const LiveChargeChart({super.key, required this.charging});
  final bool charging;

  @override
  State<LiveChargeChart> createState() => _LiveChargeChartState();
}

class _LiveChargeChartState extends State<LiveChargeChart> {
  Widget? _built;
  (int, bool, CartPalette, Duration?, int)? _builtFor;

  /// The owner's time window; kept while the app runs (null = whole charge).
  static Duration? _window;

  /// Bumped by every window tap, the current one too, so a tap always
  /// drops a zoom.
  static int _viewEpoch = 0;

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    final log = dash.sessionLog;
    final palette = context.palette;
    return Column(children: [
      ChartWindowPicker(
        window: _window,
        onChanged: (w) => setState(() {
          _window = w;
          _viewEpoch++;
        }),
      ),
      const SizedBox(height: 4),
      Expanded(
        child: ListenableBuilder(
          listenable: log,
          builder: (context, _) {
            final key =
                (log.revision, widget.charging, palette, _window, _viewEpoch);
            if (_builtFor == key && _built != null) return _built!;
            _builtFor = key;
            return _built = _chart(
                context, dash, log, widget.charging, _window, _viewEpoch);
          },
        ),
      ),
    ]);
  }

  static Widget _chart(BuildContext context, DashController dash,
      SessionLog log, bool charging, Duration? window, int viewEpoch) {
    final now = dash.now();
    final open = log.currentCharge;
    if (open != null) {
      return SessionChart(
        session: open,
        samples: {for (final k in ChartSpec.charge.keys) k: log.live(k)},
        end: now,
        live: true,
        window: window,
        zoomable: true,
        viewEpoch: viewEpoch,
        emptyText: 'Recording the charge curve…',
      );
    }
    final last = log.charges(sim: chargesSim(dash), limit: 1).firstOrNull;
    if (last != null &&
        now.difference(last.session.endedAt ?? now) <
            const Duration(hours: 12)) {
      final s = last.session;
      return Stack(children: [
        Positioned.fill(
          child: SessionChart(
              session: s,
              samples: log.samplesFor(s),
              end: s.endedAt ?? s.lastSeenAt,
              window: window,
              zoomable: true,
              viewEpoch: viewEpoch),
        ),
        Positioned(
          right: 52,
          bottom: 30,
          child: Text('Last charge',
              key: const Key('charging.chart.last'),
              style: context.type.caption
                  .copyWith(color: context.palette.textFaint)),
        ),
      ]);
    }
    return SessionChart(
      session: SessionRecord(
          type: SessionTypes.charge,
          sim: false,
          startedAt: now,
          lastSeenAt: now),
      samples: const {},
      end: now,
      emptyText: charging
          ? 'Recording the charge curve…'
          : 'The charge curve shows here while charging',
    );
  }
}

/// All · 2 h · 1 h · 30 m: how much of the charge the chart shows.
class ChartWindowPicker extends StatelessWidget {
  const ChartWindowPicker(
      {super.key, required this.window, required this.onChanged});
  final Duration? window;
  final ValueChanged<Duration?> onChanged;

  static const choices = <(String, Duration?)>[
    ('All', null),
    ('2 h', Duration(hours: 2)),
    ('1 h', Duration(hours: 1)),
    ('30 m', Duration(minutes: 30)),
  ];

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    return Align(
      alignment: Alignment.centerRight,
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        for (final (label, w) in choices)
          GestureDetector(
            key: Key('charging.window.${w?.inMinutes ?? 'all'}'),
            behavior: HitTestBehavior.opaque,
            onTap: () => onChanged(w),
            child: Container(
              height: 40,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: w == window ? p.surfaceHigh : Colors.transparent,
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text(label,
                  style: t.caption.copyWith(
                      color: w == window ? p.text : p.textDim,
                      fontWeight:
                          w == window ? FontWeight.w700 : FontWeight.w500)),
            ),
          ),
      ]),
    );
  }
}

/// "Today 9:14", "Oct 25 21:40" (owner's zone and 12/24 h).
String chargeDateText(DateTime at, DateTime now) {
  final day = shortDateText(at, now);
  final time = displayClock.time(at);
  return day == time ? 'Today $time' : '$day $time';
}

String? _hm(double? seconds) =>
    seconds == null ? null : durationText(seconds / 60);

/// Charging › History: every recorded charge, newest first.
class ChargeHistoryList extends StatelessWidget {
  const ChargeHistoryList({super.key, required this.onOpen});
  final void Function(ChargeEntry entry) onOpen;

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    final p = context.palette;
    final t = context.type;
    return ListenableBuilder(
      listenable: dash.sessionLog,
      builder: (context, _) {
        final now = dash.now();
        final list = dash.sessionLog.charges(sim: chargesSim(dash));
        if (list.isEmpty) {
          return Padding(
            padding: const EdgeInsets.only(top: 40),
            child: Text(
              'No charges recorded yet.\nThe head unit records every charge '
              'from start to finish, with its curve.',
              key: const Key('charging.history.empty'),
              style: t.small,
            ),
          );
        }
        return ListView.separated(
          key: const Key('charging.history'),
          padding: EdgeInsets.zero,
          itemCount: list.length,
          separatorBuilder: (_, __) => Divider(height: 1, color: p.line),
          itemBuilder: (context, i) {
            final e = list[i];
            final s = e.session;
            final open = s.isOpen;
            final dur = durationText(
                (open ? now : s.endedAt!).difference(s.startedAt).inMinutes);
            final ah = open ? dash.bus.number(Keys.batteryChargeAh) : e.ahIn;
            return InkWell(
              key: Key('charging.history.$i'),
              onTap: () => onOpen(e),
              child: SizedBox(
                height: 76,
                child: Row(children: [
                  Container(
                    width: 6,
                    height: 44,
                    decoration: BoxDecoration(
                      color: open ? p.charge : p.charge.withValues(alpha: .35),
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
                            open
                                ? 'Charging now · ${dur ?? '—'}'
                                : '${dur ?? '—'}${s.endReason == EndReasons.lost ? ' · link lost' : ''}',
                            maxLines: 1,
                            style: t.small
                                .copyWith(color: open ? p.charge : p.textDim)),
                      ],
                    ),
                  ),
                  Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text('${fixed(ah, 1) ?? '—'} Ah',
                          style: t.numberM.copyWith(color: p.charge)),
                      Text(
                          e.endVolts == null
                              ? ''
                              : 'ended ${fixed(e.endVolts, 1)} V',
                          style: t.caption),
                    ],
                  ),
                  const SizedBox(width: 6),
                  Icon(Icons.chevron_right_rounded, color: p.textFaint),
                ]),
              ),
            );
          },
        );
      },
    );
  }
}

/// One charge: the full curve and its summary.
class ChargeDetailView extends StatelessWidget {
  const ChargeDetailView(
      {super.key, required this.entry, required this.onBack});
  final ChargeEntry entry;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    final log = dash.sessionLog;
    final p = context.palette;
    final t = context.type;
    final now = dash.now();
    final s = log.store.session(entry.session.id!) ?? entry.session;
    final open = s.isOpen;
    final m = open ? log.summarizeNow(s) : log.store.metrics(s.id!);
    final end = s.endedAt ?? now;
    final stages = [
      for (final e in m.entries)
        if (e.key.startsWith(ChargeMetrics.stagePrefix))
          (e.key.substring(ChargeMetrics.stagePrefix.length), e.value)
    ];
    final soc0 = m[ChargeMetrics.socStart], soc1 = m[ChargeMetrics.socEnd];
    final facts = <(String, String?, Color?)>[
      ('Duration', _hm(end.difference(s.startedAt).inSeconds.toDouble()), null),
      ('Put in', fixed(chargeAhIn(m), 1)?.let((v) => '$v Ah'), p.charge),
      (
        'Energy',
        m[ChargeMetrics.whIn]
            ?.let((v) => '${(v / 1000).toStringAsFixed(2)} kWh'),
        null
      ),
      (
        'Peak current',
        fixed(m[ChargeMetrics.peakA], 1)?.let((v) => '$v A'),
        null
      ),
      (
        'End voltage',
        fixed(m[ChargeMetrics.endV], 1)?.let((v) => '$v V'),
        p.accent
      ),
      ('AC line', fixed(m[ChargeMetrics.acVAvg])?.let((v) => '$v V'), null),
      (
        'Battery temp',
        fixed(m[ChargeMetrics.tempCMax])?.let((v) => '$v °C max'),
        null
      ),
      (
        'State of charge',
        soc1 == null
            ? null
            : '${soc0 == null ? '' : '${fixed(soc0)} → '}${fixed(soc1)} %',
        null
      ),
    ];
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      PaneHeader(
          key: const Key('charging.detail'),
          title: chargeDateText(s.startedAt, now),
          back: true,
          onBack: onBack),
      Text(
          open
              ? 'Charging now'
              : '${displayClock.time(s.startedAt)} – ${displayClock.time(end)}'
                  '${s.startKnown ? '' : ' (start first seen)'}'
                  '${s.endReason == EndReasons.lost ? ' · link lost at the end' : ''}',
          style: t.small.copyWith(color: open ? p.charge : p.textDim)),
      const SizedBox(height: 10),
      SizedBox(
        height: 250,
        child: SessionChart(
            session: s,
            samples: log.samplesFor(s),
            end: end,
            live: open,
            zoomable: true,
            emptyText: 'No curve recorded for this charge'),
      ),
      const SizedBox(height: 12),
      Expanded(
        child: ListView(padding: EdgeInsets.zero, children: [
          Wrap(runSpacing: 14, children: [
            for (final (label, value, color) in facts)
              SizedBox(
                width: 170,
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(label, style: t.caption),
                      Text(value ?? '—',
                          maxLines: 1,
                          style: t.numberM.copyWith(color: color ?? p.text)),
                    ]),
              ),
          ]),
          if (stages.isNotEmpty) ...[
            const SizedBox(height: 18),
            const SectionLabel('Time in each stage'),
            for (final (stage, sec) in stages)
              FactRow(label: stageName(stage), value: _hm(sec)),
          ],
        ]),
      ),
    ]);
  }
}

extension _Let<T extends Object> on T {
  R let<R>(R Function(T) f) => f(this);
}
