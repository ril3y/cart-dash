import 'dart:math' as math;

import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../dash_controller.dart';
import '../shell/pane.dart';
import '../tides/tide_model.dart';
import '../tides/tide_service.dart';
import '../widgets/glance.dart';
import '../widgets/widget_spec.dart';
import 'tide_views.dart';

/// Tides, graphics first. **Hero:** the water now: a layered, gently moving
/// body of water at today's level, dashed marks where the next high and low
/// will reach, and over it "Rising · 0.3 ft/h", the height, and the next
/// high or low with its countdown. **Curve:** today or tomorrow, night
/// shaded, highs and lows labelled, the now dot riding the line. **Week:**
/// seven days of curve with each day's highest high and lowest low.
/// **Footer:** the sync state and the honest note (these are predictions;
/// wind moves the real water). The station (name and distance) is in the
/// header; tapping it opens the chooser.
///
/// One ticker drives the water and the now dot; each sits behind its own
/// repaint boundary, so a frame repaints those layers only. The pane
/// rebuilds when the service notifies (once a minute, or on new data).
/// Reduced motion stops the ticker; everything is drawn still.
class TidesPane extends StatefulWidget {
  const TidesPane({super.key});

  @override
  State<TidesPane> createState() => _TidesPaneState();
}

class _TidesPaneState extends State<TidesPane>
    with SingleTickerProviderStateMixin {
  final TideService _tides = TideService.shared;

  late final AnimationController _phase =
      AnimationController(vsync: this, duration: const Duration(seconds: 12));

  /// 0 = today, 1 = tomorrow.
  int _day = 0;
  bool _choosing = false;

  bool get _still => MediaQuery.disableAnimationsOf(context);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _tides.follow(context.dash.bus);
    if (_still) {
      _phase.stop();
    } else if (!_phase.isAnimating) {
      _phase.repeat();
    }
  }

  @override
  void dispose() {
    _phase.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: _tides,
        builder: (context, _) {
          if (_choosing) {
            return StationChooser(
                tides: _tides, onDone: () => setState(() => _choosing = false));
          }
          final phase = _still ? null : _phase;
          final header = PaneHeader(
            title: 'Tides',
            back: true,
            trailing: _StationButton(
                tides: _tides, onTap: () => setState(() => _choosing = true)),
          );
          final table = _tides.table;
          final now = _tides.now();
          final tn = _tides.current;
          if (table == null || tn == null) {
            return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  header,
                  Expanded(
                    child: TidesEmpty(
                        tides: _tides,
                        phase: phase,
                        onChoose: () => setState(() => _choosing = true)),
                  ),
                ]);
          }
          final today = wallDayStart(now);
          final tomorrow = nextWallDay(today);
          final from = _day == 0 ? today : tomorrow;
          final curve = CurveData.of(table, from, nextWallDay(from),
              now: now, scaleFrom: today, scaleTo: nextWallDay(tomorrow));
          return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                header,
                SizedBox(
                    height: 226,
                    child: TideHero(table: table, now: tn, phase: phase)),
                const SizedBox(height: 10),
                Row(children: [
                  Expanded(
                    child: Text(_day == 0 ? 'TODAY' : 'TOMORROW',
                        style: context.type.caption.copyWith(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 1.6,
                            color: context.palette.textDim)),
                  ),
                  _DayToggle(
                      day: _day, onChanged: (d) => setState(() => _day = d)),
                ]),
                Expanded(
                  child: curve == null
                      ? const SizedBox()
                      : AnimatedSwitcher(
                          duration: Duration(milliseconds: _still ? 0 : 260),
                          child: TideCurve(
                              key: ValueKey('tides.curve.$_day'),
                              data: curve,
                              phase: phase),
                        ),
                ),
                const SizedBox(height: 6),
                SizedBox(
                    height: 92, child: TideWeekStrip(table: table, now: now)),
                SizedBox(height: 26, child: _Footer(tides: _tides)),
              ]);
        },
      );
}

/// Where the water is now, 0..1, between the lowest low and the highest
/// high of the tidal day around [now] (so a small neap tide still fills
/// the picture, and the marks for the next high and low line up).
({double level, double? high, double? low}) tideLevels(
    TideTable table, TideNow now) {
  final around = table.between(now.at.subtract(const Duration(hours: 13)),
      now.at.add(const Duration(hours: 13)));
  var lo = now.heightFt, hi = now.heightFt;
  for (final e in around) {
    lo = math.min(lo, e.ft);
    hi = math.max(hi, e.ft);
  }
  double f(double ft) => hi - lo < .05 ? .5 : (ft - lo) / (hi - lo);
  return (
    level: f(now.heightFt),
    high: now.nextHigh == null ? null : f(now.nextHigh!.ft).clamp(0, 1),
    low: now.nextLow == null ? null : f(now.nextLow!.ft).clamp(0, 1),
  );
}

/// The hero: water at today's level with the read-out over it.
class TideHero extends StatelessWidget {
  const TideHero(
      {super.key, required this.table, required this.now, this.phase});
  final TideTable table;
  final TideNow now;
  final Animation<double>? phase;

  /// The water's surface spans this part of the hero's height (from the
  /// bottom): below the text at the highest high.
  static const double _lowLevel = .10, _highLevel = .40;

  static double _map(double f) => _lowLevel + (_highLevel - _lowLevel) * f;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final colors = WaterColors.of(p);
    final lv = tideLevels(table, now);
    final trend = table.trend(now.at);
    final arrow = now.slack
        ? Icons.sync_alt_rounded
        : now.rising
            ? Icons.north_east_rounded
            : Icons.south_east_rounded;
    final state = now.slack
        ? 'TURNING'
        : now.rising
            ? 'RISING'
            : 'FALLING';
    final rate = '${now.rateFtPerHr.abs().toStringAsFixed(1)} ft/h';
    final next = now.next;
    return ClipRRect(
      borderRadius: BorderRadius.circular(CartMetrics.tileRadius),
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: p.isNight
                ? [p.surface, const Color(0xFF0D1A24)]
                : [p.surface, const Color(0xFFDDEFF8)],
          ),
        ),
        child: Stack(fit: StackFit.expand, children: [
          RepaintBoundary(
            child: CustomPaint(
              key: const Key('tides.water'),
              painter: WaterPainter(
                level: _map(lv.level),
                colors: colors,
                phase: phase,
                rising: now.rising,
              ),
            ),
          ),
          CustomPaint(
            painter: _MarksPainter(
              high: lv.high == null ? null : _map(lv.high!),
              low: lv.low == null ? null : _map(lv.low!),
              highLabel: now.nextHigh == null
                  ? null
                  : 'H ${ftText(now.nextHigh!.ft, unit: false)}',
              lowLabel: now.nextLow == null
                  ? null
                  : 'L ${ftText(now.nextLow!.ft, unit: false)}',
              color: p.textDim,
              pill: p.surface.withValues(alpha: .8),
              style: t.caption.copyWith(
                  fontSize: 13, fontWeight: FontWeight.w700, color: p.textDim),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Icon(arrow, size: 22, color: colors.curve),
                const SizedBox(width: 6),
                Text(state,
                    key: const Key('tides.state'),
                    style: t.caption.copyWith(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 1.6,
                        color: colors.curve)),
                const SizedBox(width: 10),
                Text(rate,
                    key: const Key('tides.rate'),
                    style: t.caption.copyWith(fontSize: 15, color: p.textDim)),
                const Spacer(),
                if (trend != null)
                  Container(
                    key: const Key('tides.trend'),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                    decoration: BoxDecoration(
                      color: p.background.withValues(alpha: .7),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Text(trend.label,
                        style: t.caption.copyWith(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: p.textDim)),
                  ),
              ]),
              const SizedBox(height: 2),
              Text.rich(
                TextSpan(children: [
                  TextSpan(
                      text: ftText(now.heightFt, unit: false),
                      style: t.numberXL.copyWith(
                          fontSize: 66,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -1.5)),
                  TextSpan(
                      text: ' ft',
                      style: t.unit.copyWith(
                          fontSize: 24, letterSpacing: 1, color: p.textDim)),
                ]),
                key: const Key('tides.height'),
                maxLines: 1,
              ),
              Text(
                '${extremeText(next)}  ·  ${untilText(next.at.difference(now.at))}',
                key: const Key('tides.next'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: t.label.copyWith(
                    fontSize: 22, fontWeight: FontWeight.w700, color: p.text),
              ),
            ]),
          ),
        ]),
      ),
    );
  }
}

/// Dashed marks across the hero where the next high and low will reach.
/// The widget's narrow staff: a tick across it at the next high and low,
/// each with a small label pill.
class _StaffMarksPainter extends CustomPainter {
  _StaffMarksPainter({
    required this.high,
    required this.low,
    required this.highLabel,
    required this.lowLabel,
    required this.color,
    required this.pill,
    required this.style,
  });

  final double? high;
  final double? low;
  final String? highLabel;
  final String? lowLabel;
  final Color color;
  final Color pill;
  final TextStyle style;

  @override
  void paint(Canvas canvas, Size size) {
    void mark(double level, String label, {required bool above}) {
      final y = size.height * (1 - level);
      canvas.drawLine(
          Offset(0, y),
          Offset(size.width, y),
          Paint()
            ..color = color.withValues(alpha: .7)
            ..strokeWidth = 1.5);
      final tp = TextPainter(
          text: TextSpan(text: label, style: style),
          textDirection: TextDirection.ltr)
        ..layout(maxWidth: size.width - 8);
      // The label sits just above the high mark and just below the low one,
      // kept inside the staff.
      final ly = (above ? y - tp.height - 5 : y + 5)
          .clamp(2.0, size.height - tp.height - 2);
      final at = Offset((size.width - tp.width) / 2, ly);
      canvas.drawRRect(
          RRect.fromRectAndRadius(
              (at & tp.size).inflate(3), const Radius.circular(6)),
          Paint()..color = pill);
      tp.paint(canvas, at);
    }

    if (high != null && highLabel != null) {
      mark(high!, highLabel!, above: true);
    }
    if (low != null && lowLabel != null) mark(low!, lowLabel!, above: false);
  }

  @override
  bool shouldRepaint(_StaffMarksPainter old) =>
      old.high != high ||
      old.low != low ||
      old.highLabel != highLabel ||
      old.lowLabel != lowLabel ||
      old.color != color;
}

class _MarksPainter extends CustomPainter {
  _MarksPainter({
    required this.high,
    required this.low,
    required this.highLabel,
    required this.lowLabel,
    required this.color,
    required this.pill,
    required this.style,
  });

  final double? high;
  final double? low;
  final String? highLabel;
  final String? lowLabel;
  final Color color;

  /// Behind a label, so it reads over the water too.
  final Color pill;
  final TextStyle style;

  @override
  void paint(Canvas canvas, Size size) {
    void mark(double level, String label) {
      final y = size.height * (1 - level);
      final tp = TextPainter(
          text: TextSpan(text: label, style: style),
          textDirection: TextDirection.ltr)
        ..layout();
      final x0 = size.width * .70, x1 = size.width - tp.width - 30;
      final paint = Paint()
        ..color = color.withValues(alpha: .55)
        ..strokeWidth = 1.2;
      for (var x = x0; x < x1; x += 9) {
        canvas.drawLine(Offset(x, y), Offset(math.min(x + 5, x1), y), paint);
      }
      final at = Offset(size.width - tp.width - 18, y - tp.height / 2);
      canvas.drawRRect(
          RRect.fromRectAndRadius(
              (at & tp.size).inflate(4), const Radius.circular(8)),
          Paint()..color = pill);
      tp.paint(canvas, at);
    }

    if (high != null && highLabel != null) mark(high!, highLabel!);
    if (low != null && lowLabel != null) mark(low!, lowLabel!);
  }

  @override
  bool shouldRepaint(_MarksPainter old) =>
      old.high != high ||
      old.low != low ||
      old.highLabel != highLabel ||
      old.lowLabel != lowLabel ||
      old.color != color;
}

/// Today | Tomorrow.
class _DayToggle extends StatelessWidget {
  const _DayToggle({required this.day, required this.onChanged});
  final int day;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    Widget seg(String label, int value) {
      final on = day == value;
      return GestureDetector(
        key: Key('tides.day.$value'),
        behavior: HitTestBehavior.opaque,
        onTap: () => onChanged(value),
        child: Container(
          height: 44,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: on ? p.surfaceHigh : Colors.transparent,
            borderRadius: BorderRadius.circular(22),
          ),
          child: Text(label,
              style: t.caption.copyWith(
                  fontSize: 16,
                  color: on ? p.text : p.textDim,
                  fontWeight: on ? FontWeight.w700 : FontWeight.w500)),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
          color: p.surface, borderRadius: BorderRadius.circular(25)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        seg('Today', 0),
        seg('Tomorrow', 1),
      ]),
    );
  }
}

/// The station in the header: name and distance; opens the chooser.
class _StationButton extends StatelessWidget {
  const _StationButton({required this.tides, required this.onTap});
  final TideService tides;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final s = tides.table?.station ?? tides.station;
    final km = s == null ? null : tides.distanceKm(s);
    return GestureDetector(
      key: const Key('tides.station'),
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 330, minHeight: 64),
        child: Align(
          alignment: Alignment.centerRight,
          widthFactor: 1,
          child: Container(
            height: 48,
            padding: const EdgeInsets.only(left: 12, right: 16),
            decoration: BoxDecoration(
                color: p.surface, borderRadius: BorderRadius.circular(24)),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.place_rounded, size: 20, color: p.textDim),
              const SizedBox(width: 6),
              Flexible(
                child: Text(s?.displayName ?? 'Choose station',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: t.caption.copyWith(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: p.text)),
              ),
              if (km != null)
                Text('  ${milesText(km)}',
                    key: const Key('tides.distance'),
                    style: t.caption.copyWith(fontSize: 16, color: p.textDim)),
            ]),
          ),
        ),
      ),
    );
  }
}

/// The sync state and the honest note, one quiet line.
class _Footer extends StatelessWidget {
  const _Footer({required this.tides});
  final TideService tides;

  static const _months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final table = tides.table!;
    final last = table.extremes.last.at;
    final wanted = tides.station;
    final switching = wanted != null && wanted != table.station;
    final sync = switch (tides.sync) {
      TideSync.syncing => 'Updating…',
      TideSync.waitingForNetwork when switching =>
        '${wanted.displayName} on Wi-Fi',
      TideSync.waitingForNetwork => 'Updates on Wi-Fi',
      TideSync.failed => 'Update failed: ${tides.error ?? 'unknown'}',
      TideSync.ok =>
        'Offline to ${_months[last.toUtc().month - 1]} ${last.toUtc().year}',
    };
    final st = t.caption.copyWith(fontSize: 14, height: 1.2);
    return Row(children: [
      Icon(
          tides.sync == TideSync.failed
              ? Icons.cloud_off_rounded
              : Icons.info_outline_rounded,
          size: 16,
          color: tides.sync == TideSync.failed ? p.warn : p.textFaint),
      const SizedBox(width: 6),
      Flexible(
        flex: 2,
        child: Text(sync,
            key: const Key('tides.sync'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: st.copyWith(
                color: tides.sync == TideSync.failed ? p.warn : p.textDim)),
      ),
      Flexible(
        flex: 3,
        child: Text('  ·  Predicted; wind moves the water',
            key: const Key('tides.note'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: st.copyWith(color: p.textFaint)),
      ),
    ]);
  }
}

/// No tide yet: why, and what to do (wait for GPS, connect to Wi-Fi once,
/// choose a station, try again).
class TidesEmpty extends StatelessWidget {
  const TidesEmpty(
      {super.key, required this.tides, required this.onChoose, this.phase});
  final TideService tides;
  final VoidCallback onChoose;
  final Animation<double>? phase;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final s = tides.station;
    final name = s?.displayName;
    final (String key, String title, String body) = switch (tides.sync) {
      _ when !tides.loaded => ('loading', 'Loading tides…', ''),
      TideSync.syncing when s == null => (
          'finding',
          'Finding the nearest station…',
          'Looking up NOAA tide stations near the cart.'
        ),
      TideSync.syncing => (
          'downloading',
          'Downloading predictions…',
          'A year of highs and lows for $name.'
        ),
      TideSync.failed => (
          'failed',
          s == null ? 'Couldn’t reach NOAA' : 'Couldn’t download predictions',
          '${tides.error ?? 'Unknown error'}. Tides tries again on Wi-Fi.'
        ),
      _ when s == null && tides.position == null => (
          'nofix',
          'Waiting for GPS',
          'Tides picks the nearest NOAA tide station from the cart’s '
              'position. Or choose one yourself.'
        ),
      _ when s == null => (
          'offline',
          'Connect to Wi-Fi',
          'Finding the nearest tide station needs Wi-Fi once (not a '
              'metered hotspot). After that, Tides works offline.'
        ),
      _ => (
          'offline',
          'Connect to Wi-Fi',
          'A year of predictions for $name downloads on Wi-Fi (not a '
              'metered hotspot). After that, Tides works offline for months.'
        ),
    };
    final colors = WaterColors.of(p);
    final retry = tides.sync == TideSync.failed ||
        tides.sync == TideSync.waitingForNetwork;
    return Center(
      key: Key('tides.empty.$key'),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(60),
          child: SizedBox(
            width: 120,
            height: 120,
            child: DecoratedBox(
              decoration: BoxDecoration(color: p.surface),
              child: RepaintBoundary(
                child: CustomPaint(
                  painter: WaterPainter(
                      level: .42, colors: colors, phase: phase, swell: .8),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 24),
        Text(title,
            textAlign: TextAlign.center, style: t.title.copyWith(fontSize: 26)),
        if (body.isNotEmpty) ...[
          const SizedBox(height: 10),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Text(body, textAlign: TextAlign.center, style: t.small),
          ),
        ],
        const SizedBox(height: 24),
        Row(mainAxisSize: MainAxisSize.min, children: [
          FilledButton.icon(
            key: const Key('tides.choose'),
            onPressed: onChoose,
            icon: const Icon(Icons.place_rounded),
            label: const Text('Choose station'),
          ),
          if (retry) ...[
            const SizedBox(width: 12),
            FilledButton.icon(
              key: const Key('tides.retry'),
              onPressed: tides.syncNow,
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Try again'),
            ),
          ],
        ]),
      ]),
    );
  }
}

/// Choose the station: nearest (automatic) first, then the stations near
/// the cart with their distance.
class StationChooser extends StatefulWidget {
  const StationChooser({super.key, required this.tides, required this.onDone});
  final TideService tides;
  final VoidCallback onDone;

  @override
  State<StationChooser> createState() => _StationChooserState();
}

class _StationChooserState extends State<StationChooser> {
  @override
  void initState() {
    super.initState();
    widget.tides.wantStations();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final tides = widget.tides;
    final header =
        PaneHeader(title: 'Tide station', back: true, onBack: widget.onDone);
    final rows = tides.nearby();
    if (tides.stationList == null || rows.isEmpty) {
      final (title, body) = switch (tides.sync) {
        TideSync.syncing => ('Downloading stations…', ''),
        TideSync.failed => ('Couldn’t reach NOAA', tides.error ?? ''),
        _ when tides.stationList != null => (
            'Waiting for GPS',
            'Stations are listed by distance from the cart.'
          ),
        _ => (
            'Connect to Wi-Fi',
            'The list of NOAA tide stations downloads once on Wi-Fi.'
          ),
      };
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        header,
        Expanded(
          child: Center(
            key: const Key('tides.chooser.empty'),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(title, style: t.title.copyWith(fontSize: 24)),
              if (body.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(body, textAlign: TextAlign.center, style: t.small),
              ],
              if (tides.sync != TideSync.syncing) ...[
                const SizedBox(height: 20),
                FilledButton.icon(
                  key: const Key('tides.chooser.retry'),
                  onPressed: tides.wantStations,
                  icon: const Icon(Icons.refresh_rounded),
                  label: const Text('Try again'),
                ),
              ],
            ]),
          ),
        ),
      ]);
    }
    final auto = !tides.manual;
    final current = tides.station;
    Widget row({
      required Key key,
      required String title,
      required String subtitle,
      required bool on,
      required VoidCallback onTap,
    }) =>
        GestureDetector(
          key: key,
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Container(
            height: 72,
            decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: p.line))),
            child: Row(children: [
              Expanded(
                child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: t.body.copyWith(fontWeight: FontWeight.w600)),
                      Text(subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: t.caption),
                    ]),
              ),
              if (on) Icon(Icons.check_rounded, color: p.accent, size: 28),
            ]),
          ),
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      header,
      Expanded(
        child: ListView(children: [
          row(
            key: const Key('tides.chooser.auto'),
            title: 'Nearest station',
            subtitle: auto && current != null
                ? 'Now: ${current.displayName}'
                : 'Picked from the cart’s GPS',
            on: auto,
            onTap: () {
              tides.choose(null);
              widget.onDone();
            },
          ),
          for (final (s, km) in rows)
            row(
              key: Key('tides.chooser.${s.id}'),
              title: s.displayName,
              subtitle: '${milesText(km)} · '
                  '${s.reference ? 'Reference' : 'Subordinate'} · ${s.id}',
              on: !auto && current == s,
              onTap: () {
                tides.choose(s);
                widget.onDone();
              },
            ),
        ]),
      ),
    ]);
  }
}

// -- Home widgets -------------------------------------------------------

/// Home widget. 1x1: the height now, an arrow badge (rising, falling,
/// turning) and the next high or low. 2x1: the same beside today's curve
/// with the now dot. 2x2: a bigger read-out with both the next high and
/// low and the spring-neap trend, over a tide staff of moving water and
/// today's labelled curve. Without data: "—" and why.
class TidesWidget extends StatefulWidget {
  const TidesWidget({super.key, required this.span});
  final GridSpan span;

  @override
  State<TidesWidget> createState() => _TidesWidgetState();
}

class _TidesWidgetState extends State<TidesWidget>
    with SingleTickerProviderStateMixin {
  final TideService _tides = TideService.shared;
  AnimationController? _phase;

  bool get _large => widget.span.cols > 1 && widget.span.rows > 1;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _tides.follow(context.dash.bus);
    _syncTicker();
  }

  @override
  void didUpdateWidget(TidesWidget old) {
    super.didUpdateWidget(old);
    _syncTicker();
  }

  /// Only the 2x2 has moving water.
  void _syncTicker() {
    final animate = _large && !MediaQuery.disableAnimationsOf(context);
    if (animate) {
      final c = _phase ??= AnimationController(
          vsync: this, duration: const Duration(seconds: 12));
      if (!c.isAnimating) c.repeat();
    } else {
      _phase?.stop();
    }
  }

  @override
  void dispose() {
    _phase?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: _tides,
        builder: (context, _) {
          final tn = _tides.current;
          final table = _tides.table;
          if (tn == null || table == null) return _missing(context);
          final read = _ReadOut(
              now: tn,
              big: _large,
              trend: _large ? table.trend(tn.at)?.label : null);
          if (widget.span == GridSpan.small || !widget.span.detailed) {
            return read;
          }
          final now = _tides.now();
          final today = wallDayStart(now);
          final curve = CurveData.of(table, today, nextWallDay(today),
              now: now, nights: _large);
          if (curve == null) return read;
          if (!_large) {
            return Row(children: [
              SizedBox(width: 190, child: read),
              const SizedBox(width: 8),
              Expanded(
                child: TideCurve(
                    key: const Key('widget.tides.curve'),
                    data: curve,
                    labels: false,
                    axis: false,
                    dotRadius: 5),
              ),
            ]);
          }
          final phase = _phase != null && _phase!.isAnimating ? _phase : null;
          final lv = tideLevels(table, tn);
          return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                read,
                const SizedBox(height: 10),
                Expanded(
                  child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(16),
                          child: SizedBox(
                            width: 72,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                  color: context.palette.background),
                              child: Stack(fit: StackFit.expand, children: [
                                RepaintBoundary(
                                  child: CustomPaint(
                                    key: const Key('widget.tides.water'),
                                    painter: WaterPainter(
                                      level: .1 + .8 * lv.level,
                                      colors: WaterColors.of(context.palette),
                                      phase: phase,
                                      rising: tn.rising,
                                      swell: .6,
                                    ),
                                  ),
                                ),
                                // The next high and low as marks on the
                                // staff, for a glance at how far it goes.
                                CustomPaint(
                                  key: const Key('widget.tides.marks'),
                                  painter: _StaffMarksPainter(
                                    high: lv.high == null
                                        ? null
                                        : .1 + .8 * lv.high!,
                                    low: lv.low == null
                                        ? null
                                        : .1 + .8 * lv.low!,
                                    highLabel: tn.nextHigh == null
                                        ? null
                                        : 'H ${ftText(tn.nextHigh!.ft, unit: false)}',
                                    lowLabel: tn.nextLow == null
                                        ? null
                                        : 'L ${ftText(tn.nextLow!.ft, unit: false)}',
                                    color: context.palette.text,
                                    pill: context.palette.surface
                                        .withValues(alpha: .85),
                                    style: context.type.caption.copyWith(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                        color: context.palette.text),
                                  ),
                                ),
                              ]),
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: TideCurve(
                              key: const Key('widget.tides.curve'),
                              data: curve,
                              phase: phase,
                              axis: true,
                              dotRadius: 6),
                        ),
                      ]),
                ),
              ]);
        },
      );

  Widget _missing(BuildContext context) {
    final why = switch (_tides.sync) {
      TideSync.syncing => 'Downloading…',
      TideSync.failed => 'Couldn’t update',
      _ when _tides.station == null && _tides.position == null =>
        'Waiting for GPS',
      _ => 'Needs Wi-Fi once',
    };
    return Glance(
      label: 'Tides',
      figure: '—',
      figureKey: const Key('widget.tides.height'),
      lines: [
        glanceLine(context, why,
            key: const Key('widget.tides.why'), color: context.palette.textDim),
      ],
    );
  }
}

/// The tide in a few words: label and arrow badge, the height, the next
/// high or low (and at [big], the one after and the trend).
class _ReadOut extends StatelessWidget {
  const _ReadOut({required this.now, this.big = false, this.trend});
  final TideNow now;
  final bool big;

  /// Spring or neap ([TideRangeTrend.label]), 2x2 only.
  final String? trend;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final colors = WaterColors.of(p);
    final badge = Container(
      key: const Key('widget.tides.arrow'),
      width: 30,
      height: 30,
      decoration: BoxDecoration(
          color: colors.curve.withValues(alpha: .16), shape: BoxShape.circle),
      child: Icon(
          now.slack
              ? Icons.sync_alt_rounded
              : now.rising
                  ? Icons.north_east_rounded
                  : Icons.south_east_rounded,
          size: 19,
          color: colors.curve),
    );
    final state = now.slack
        ? 'Turning'
        : now.rising
            ? 'Rising'
            : 'Falling';
    final figure = Text.rich(
      TextSpan(children: [
        TextSpan(
            text: ftText(now.heightFt, unit: false),
            style: t.numberL.copyWith(
                fontSize: big ? 40 : 30, fontWeight: FontWeight.w800)),
        TextSpan(
            text: ' ft',
            style: t.caption.copyWith(
                fontSize: big ? 18 : 16,
                fontWeight: FontWeight.w700,
                color: p.textDim)),
      ]),
      key: const Key('widget.tides.height'),
      maxLines: 1,
    );
    final next = now.next;
    final other = next.high ? now.nextLow : now.nextHigh;
    final left = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisAlignment: MainAxisAlignment.center,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(children: [
          Expanded(
            child: Text(big ? 'Tides · $state' : 'Tides',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: t.caption.copyWith(fontWeight: FontWeight.w600)),
          ),
          if (!big) badge,
        ]),
        const SizedBox(height: 2),
        figure,
        const SizedBox(height: 2),
        glanceLine(
            context,
            big
                ? '${extremeText(next)} · ${untilText(next.at.difference(now.at))}'
                : extremeText(next),
            key: const Key('widget.tides.next')),
        if (!big)
          glanceLine(
              context, '$state · ${untilText(next.at.difference(now.at))}',
              key: const Key('widget.tides.state'), color: p.textDim),
      ],
    );
    if (!big) return left;
    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Expanded(child: left),
      const SizedBox(width: 12),
      Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
        badge,
        const SizedBox(height: 10),
        if (other != null)
          glanceLine(context, 'Then ${extremeText(other).toLowerCase()}',
              key: const Key('widget.tides.other'), color: p.textDim),
        if (trend != null)
          glanceLine(context, trend!,
              key: const Key('widget.tides.trend'), color: p.textDim),
      ]),
    ]);
  }
}
