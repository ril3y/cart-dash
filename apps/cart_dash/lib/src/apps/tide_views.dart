import 'dart:math' as math;

import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../tides/tide_model.dart';
import '../time/wall_clock.dart';

// The Tides graphics: the water body, the day curve, the week strip, and
// the small formatting helpers they share. Painters take plain values; the
// pane and widgets (tides_app.dart) bind them to the TideService.

// -- Formatting ---------------------------------------------------------

/// "4:12 pm" ("4:12p" when [short]) or "16:12", in the owner's zone. Tide
/// times carry am/pm (a high at 4 could be either), unlike the status
/// clock.
String tideTime(DateTime at, {bool short = false}) {
  final w = displayClock.wall(at);
  final m = w.minute.toString().padLeft(2, '0');
  if (displayClock.use24h) return '${w.hour.toString().padLeft(2, '0')}:$m';
  final h = w.hour % 12 == 0 ? 12 : w.hour % 12;
  final ap = w.hour < 12 ? 'am' : 'pm';
  return short ? '$h:$m${ap[0]}' : '$h:$m $ap';
}

/// "1.8 ft", "−0.1 ft".
String ftText(double v, {bool unit = true}) {
  final s = v.abs().toStringAsFixed(1);
  final neg = v < 0 && s != '0.0';
  return '${neg ? '−' : ''}$s${unit ? ' ft' : ''}';
}

/// "in 2 h 10 m", "in 25 m", "now".
String untilText(Duration d) {
  final m = d.inMinutes;
  if (m < 1) return 'now';
  if (m < 60) return 'in $m m';
  return 'in ${m ~/ 60} h ${(m % 60).toString().padLeft(2, '0')} m';
}

/// "0.4 mi", "12 mi".
String milesText(double km) {
  final mi = km / 1.609344;
  return mi < 10 ? '${mi.toStringAsFixed(1)} mi' : '${mi.round()} mi';
}

/// "High 4:12 pm".
String extremeText(TideExtreme e, {bool short = false}) =>
    '${e.high ? 'High' : 'Low'} ${tideTime(e.at, short: short)}';

/// Midnight of [instant]'s day in the owner's zone.
DateTime wallDayStart(DateTime instant) {
  final w = displayClock.wall(instant);
  return instant.subtract(Duration(
      hours: w.hour,
      minutes: w.minute,
      seconds: w.second,
      milliseconds: w.millisecond,
      microseconds: w.microsecond));
}

/// The day after [dayStart] (DST-safe: snaps back to midnight).
DateTime nextWallDay(DateTime dayStart) =>
    wallDayStart(dayStart.add(const Duration(hours: 30)));

const _weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

/// "Mon".
String weekdayText(DateTime instant) =>
    _weekdays[displayClock.wall(instant).weekday - 1];

/// Night stretches (sunset to sunrise) overlapping [from]..[to], from the
/// station's position.
List<(DateTime, DateTime)> nightsBetween(
    DateTime from, DateTime to, double lat, double lon) {
  final out = <(DateTime, DateTime)>[];
  (DateTime, DateTime)? prev;
  for (var d = wallDayStart(from.subtract(const Duration(days: 1)));
      d.isBefore(to.add(const Duration(days: 1)));
      d = nextWallDay(d)) {
    final s = sunTimes(d.add(const Duration(hours: 12)), lat, lon);
    if (s == null) continue;
    if (prev != null) out.add((prev.$2, s.$1));
    prev = s;
  }
  return [
    for (final n in out)
      if (n.$2.isAfter(from) && n.$1.isBefore(to)) n
  ];
}

// -- Colours ------------------------------------------------------------

/// The water's colours: a clear lagoon blue by day, deep ink-blue at night
/// (no bright fills to dazzle in the dark).
@immutable
class WaterColors {
  const WaterColors({
    required this.deep,
    required this.mid,
    required this.surface,
    required this.foam,
    required this.curve,
    required this.night,
  });

  final Color deep;
  final Color mid;
  final Color surface;
  final Color foam;

  /// The tide line on the curve.
  final Color curve;

  /// Night shading on the curve.
  final Color night;

  static WaterColors of(CartPalette p) => p.isNight
      ? const WaterColors(
          deep: Color(0xFF07263A),
          mid: Color(0xFF0E4565),
          surface: Color(0xFF2580B3),
          foam: Color(0x99BFE9FF),
          curve: Color(0xFF5CC4F2),
          night: Color(0x40000000),
        )
      : const WaterColors(
          deep: Color(0xFF1A6FA6),
          mid: Color(0xFF3597CF),
          surface: Color(0xFF8AD4F2),
          foam: Color(0xCCFFFFFF),
          curve: Color(0xFF1F8FCB),
          night: Color(0x1A1B2C44),
        );
}

// -- Water --------------------------------------------------------------

/// A body of water filling from the bottom of its box to [level] (0 =
/// empty, 1 = full): three layered swells drifting at different speeds,
/// with a soft shimmer just under the surface. Repaints from [phase] alone
/// (one ticker, no rebuild); a null [phase] draws it still (reduced
/// motion, and Home widget pickers).
class WaterPainter extends CustomPainter {
  WaterPainter({
    required this.level,
    required this.colors,
    this.phase,
    this.rising = true,
    this.swell = 1,
  }) : super(repaint: phase);

  final double level;
  final WaterColors colors;
  final Animation<double>? phase;

  /// The drift follows the tide: in while rising, out while falling.
  final bool rising;

  /// Wave height scale (smaller boxes, smaller swell).
  final double swell;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    if (w <= 0 || h <= 0) return;
    final t = (phase?.value ?? 0.15) * 2 * math.pi;
    final dir = rising ? 1.0 : -1.0;
    final top = h * (1 - level.clamp(0.0, 1.0));

    Path wave(double amp, double length, double speed, double offset) {
      final path = Path()..moveTo(0, h);
      for (var x = 0.0; x <= w + 4; x += 4) {
        final y = top +
            offset +
            amp * swell * math.sin(2 * math.pi * x / length + dir * speed * t) +
            amp * swell * .35 * math.sin(2 * math.pi * x / (length * .37) - t);
        path.lineTo(x, y);
      }
      return path
        ..lineTo(w, h)
        ..close();
    }

    // Back swell: lightest, slowest, a little higher.
    canvas.drawPath(wave(5, w * .9, 1, -3),
        Paint()..color = colors.surface.withValues(alpha: .45));
    // Middle.
    canvas.drawPath(
        wave(4, w * .62, -2, 1),
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [colors.surface.withValues(alpha: .75), colors.mid],
          ).createShader(Rect.fromLTWH(0, top, w, h - top)));
    // Front: the body, deepening toward the bottom.
    final front = wave(3, w * .44, 3, 6);
    canvas.drawPath(
        front,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [colors.mid, colors.deep],
          ).createShader(Rect.fromLTWH(0, top, w, h - top)));

    // Shimmer: short glints just under the surface, fading in and out.
    final glint = Paint()
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 2;
    const n = 7;
    for (var i = 0; i < n; i++) {
      final seed = (i * 0.618034) % 1;
      final x =
          ((seed + dir * (phase?.value ?? 0) * (0.15 + seed * .1)) % 1) * w;
      final y = top + 14 + (i % 3) * 9 + seed * 6;
      if (y > h - 4) continue;
      final a = .5 + .5 * math.sin(t * (1 + seed) + i * 1.7);
      glint.color = colors.foam.withValues(alpha: colors.foam.a * a * .55);
      final len = 10 + seed * 18;
      canvas.drawLine(Offset(x, y), Offset(x + len, y), glint);
    }
  }

  @override
  bool shouldRepaint(WaterPainter old) =>
      old.level != level ||
      old.colors != colors ||
      old.rising != rising ||
      old.swell != swell ||
      old.phase != phase;
}

// -- Curve --------------------------------------------------------------

/// What a curve shows: heights over [from]..[to], its highs and lows,
/// night stretches and (when inside) now.
@immutable
class CurveData {
  const CurveData({
    required this.from,
    required this.to,
    required this.points,
    required this.extremes,
    required this.minFt,
    required this.maxFt,
    this.nights = const [],
    this.now,
    this.nowFt,
  });

  final DateTime from;
  final DateTime to;
  final List<(DateTime, double)> points;
  final List<TideExtreme> extremes;
  final double minFt;
  final double maxFt;
  final List<(DateTime, DateTime)> nights;
  final DateTime? now;
  final double? nowFt;

  /// [table] over [from]..[to], scaled to [scaleFrom]..[scaleTo] (default
  /// the same span) so today and tomorrow share one scale.
  static CurveData? of(TideTable table, DateTime from, DateTime to,
      {DateTime? now,
      DateTime? scaleFrom,
      DateTime? scaleTo,
      bool nights = true,
      Duration step = const Duration(minutes: 10)}) {
    final pts = table.curve(from, to, step: step);
    if (pts.length < 2) return null;
    final scale = table.curve(scaleFrom ?? from, scaleTo ?? to,
        step: const Duration(minutes: 30));
    var lo = double.infinity, hi = -double.infinity;
    for (final (_, h) in [...pts, ...scale]) {
      lo = math.min(lo, h);
      hi = math.max(hi, h);
    }
    if (hi - lo < 0.5) {
      final mid = (hi + lo) / 2;
      lo = mid - .25;
      hi = mid + .25;
    }
    final inside = now != null && !now.isBefore(from) && now.isBefore(to);
    return CurveData(
      from: from,
      to: to,
      points: pts,
      extremes: table.between(from, to),
      minFt: lo,
      maxFt: hi,
      nights: nights
          ? nightsBetween(from, to, table.station.lat, table.station.lon)
          : const [],
      now: inside ? now : null,
      nowFt: inside ? table.heightAt(now) : null,
    );
  }
}

/// Maps time and height to pixels inside [plot].
class CurveGeometry {
  CurveGeometry(this.data, this.plot);
  final CurveData data;
  final Rect plot;

  double x(DateTime t) {
    final span = data.to.difference(data.from).inSeconds;
    return plot.left +
        plot.width * t.difference(data.from).inSeconds / math.max(1, span);
  }

  double y(double ft) =>
      plot.bottom -
      plot.height * (ft - data.minFt) / math.max(.01, data.maxFt - data.minFt);

  Offset at(DateTime t, double ft) => Offset(x(t), y(ft));

  /// The plot area for a box of [size]: room for labels above highs and
  /// below lows, and (with [axis]) for the hour ticks.
  static Rect plotFor(Size size,
          {bool labels = true, bool axis = true, double side = 0}) =>
      Rect.fromLTRB(side, labels ? 38 : 8, size.width - side,
          size.height - (axis ? 26 : 0) - (labels ? 34 : 8));
}

/// The day curve: night shaded, a glowing tide line over a soft fill, the
/// highs and lows labelled (time and height), hour ticks, and a hairline at
/// now. The now dot itself is [NowDotPainter] (it pulses).
class TideCurvePainter extends CustomPainter {
  TideCurvePainter({
    required this.data,
    required this.colors,
    required this.text,
    required this.dim,
    required this.line,
    required this.hole,
    this.labels = true,
    this.axis = true,
    this.side = 0,
  });

  final CurveData data;
  final WaterColors colors;

  /// Inside the high and low rings (the page background).
  final Color hole;

  /// Label styles: [text] for times, [dim] for heights and ticks.
  final TextStyle text;
  final TextStyle dim;
  final Color line;
  final bool labels;
  final bool axis;
  final double side;

  @override
  void paint(Canvas canvas, Size size) {
    final plot =
        CurveGeometry.plotFor(size, labels: labels, axis: axis, side: side);
    final g = CurveGeometry(data, plot);

    // Night: full height bands, soft edges.
    for (final (a, b) in data.nights) {
      final l = math.max(plot.left, g.x(a)), r = math.min(plot.right, g.x(b));
      if (r <= l) continue;
      canvas.drawRRect(
          RRect.fromRectAndRadius(
              Rect.fromLTRB(l, 0, r, plot.bottom + (axis ? 4 : 0)),
              const Radius.circular(10)),
          Paint()..color = colors.night);
    }

    // Hour ticks (every 6 h of the owner's day); their labels are painted
    // last, where no high or low label sits.
    final hours = <(TextPainter, Offset)>[];
    if (axis) {
      final tick = Paint()
        ..color = line
        ..strokeWidth = 1;
      for (var t = data.from;
          !t.isAfter(data.to);
          t = t.add(const Duration(hours: 6))) {
        final x = g.x(t);
        canvas.drawLine(
            Offset(x, plot.bottom + 2), Offset(x, plot.bottom + 7), tick);
        final label = _hourLabel(t);
        final tp = _tp(label, dim);
        final lx = (x - tp.width / 2).clamp(0.0, size.width - tp.width);
        hours.add((tp, Offset(lx, plot.bottom + 8)));
      }
    }

    // Fill and line.
    final path = Path();
    for (var i = 0; i < data.points.length; i++) {
      final (t, h) = data.points[i];
      final o = g.at(t, h);
      i == 0 ? path.moveTo(o.dx, o.dy) : path.lineTo(o.dx, o.dy);
    }
    final first = g.x(data.points.first.$1), last = g.x(data.points.last.$1);
    final fill = Path.from(path)
      ..lineTo(last, plot.bottom)
      ..lineTo(first, plot.bottom)
      ..close();
    canvas.drawPath(
        fill,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              colors.curve.withValues(alpha: .34),
              colors.curve.withValues(alpha: .02),
            ],
          ).createShader(plot));
    // Past part of today a little quieter than what is to come.
    final nowX = data.now == null ? null : g.x(data.now!);
    final glow = Paint()
      ..color = colors.curve.withValues(alpha: .25)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 8
      ..strokeJoin = StrokeJoin.round
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4);
    final stroke = Paint()
      ..color = colors.curve
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;
    if (nowX == null) {
      canvas.drawPath(path, glow);
      canvas.drawPath(path, stroke);
    } else {
      canvas.save();
      canvas.clipRect(Rect.fromLTRB(0, 0, nowX, size.height));
      canvas.drawPath(
          path, Paint.from(stroke)..color = colors.curve.withValues(alpha: .5));
      canvas.restore();
      canvas.save();
      canvas.clipRect(Rect.fromLTRB(nowX, 0, size.width, size.height));
      canvas.drawPath(path, glow);
      canvas.drawPath(path, stroke);
      canvas.restore();
      // The now hairline.
      final dash = Paint()
        ..color = colors.curve.withValues(alpha: .55)
        ..strokeWidth = 1.5;
      for (var y = plot.top - 30; y < plot.bottom; y += 7) {
        canvas.drawLine(Offset(nowX, y), Offset(nowX, y + 3.5), dash);
      }
    }

    // Highs and lows: a ring on the line and its time and height.
    final taken = <Rect>[];
    for (final e in data.extremes) {
      final o = g.at(e.at, e.ft);
      canvas.drawCircle(o, 5, Paint()..color = colors.curve);
      canvas.drawCircle(o, 2.5, Paint()..color = labels ? hole : colors.curve);
      if (!labels) continue;
      final time = _tp(tideTime(e.at, short: true), text);
      final ft = _tp(ftText(e.ft), dim);
      final wMax = math.max(time.width, ft.width);
      final lx = (o.dx - wMax / 2).clamp(0.0, size.width - wMax);
      final top = e.high ? o.dy - 10 - time.height - ft.height : o.dy + 9;
      time.paint(canvas, Offset(lx + (wMax - time.width) / 2, top));
      ft.paint(canvas, Offset(lx + (wMax - ft.width) / 2, top + time.height));
      taken.add(
          Rect.fromLTWH(lx, top, wMax, time.height + ft.height).inflate(3));
    }
    for (final (tp, at) in hours) {
      final r = at & tp.size;
      if (taken.any((x) => x.overlaps(r))) continue;
      tp.paint(canvas, at);
    }
  }

  static String _hourLabel(DateTime t) {
    final h = displayClock.wall(t).hour;
    if (displayClock.use24h) return h.toString().padLeft(2, '0');
    return switch (h) {
      0 => '12a',
      12 => '12p',
      _ => h < 12 ? '${h}a' : '${h - 12}p',
    };
  }

  static TextPainter _tp(String s, TextStyle st) => TextPainter(
      text: TextSpan(text: s, style: st), textDirection: TextDirection.ltr)
    ..layout();

  @override
  bool shouldRepaint(TideCurvePainter old) =>
      old.data != data ||
      old.colors != colors ||
      old.text != text ||
      old.dim != dim ||
      old.labels != labels;
}

/// The now dot riding the curve, with a slow breathing halo from [phase]
/// (still when null).
class NowDotPainter extends CustomPainter {
  NowDotPainter({
    required this.data,
    required this.colors,
    required this.ring,
    this.phase,
    this.labels = true,
    this.axis = true,
    this.side = 0,
    this.radius = 7,
  }) : super(repaint: phase);

  final CurveData data;
  final WaterColors colors;

  /// The dot's outline (the page background).
  final Color ring;
  final Animation<double>? phase;
  final bool labels;
  final bool axis;
  final double side;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final now = data.now, ft = data.nowFt;
    if (now == null || ft == null) return;
    final g = CurveGeometry(data,
        CurveGeometry.plotFor(size, labels: labels, axis: axis, side: side));
    final o = g.at(now, ft);
    final p = phase?.value;
    if (p != null) {
      // Two soft rings, half a period apart.
      for (final k in [0.0, .5]) {
        final f = (p * 3 + k) % 1;
        canvas.drawCircle(
            o,
            radius + 16 * f,
            Paint()
              ..color = colors.curve.withValues(alpha: .35 * (1 - f))
              ..style = PaintingStyle.stroke
              ..strokeWidth = 2);
      }
    } else {
      canvas.drawCircle(
          o, radius + 6, Paint()..color = colors.curve.withValues(alpha: .18));
    }
    canvas.drawCircle(o, radius + 2.5, Paint()..color = ring);
    canvas.drawCircle(o, radius, Paint()..color = colors.curve);
  }

  @override
  bool shouldRepaint(NowDotPainter old) =>
      old.data != data || old.colors != colors || old.phase != phase;
}

/// A day curve with its now dot: [TideCurvePainter] painted once behind a
/// repaint boundary, only the dot layer follows [phase].
class TideCurve extends StatelessWidget {
  const TideCurve({
    super.key,
    required this.data,
    this.phase,
    this.labels = true,
    this.axis = true,
    this.side = 0,
    this.dotRadius = 7,
  });

  final CurveData data;
  final Animation<double>? phase;
  final bool labels;
  final bool axis;
  final double side;
  final double dotRadius;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final colors = WaterColors.of(p);
    return Stack(fit: StackFit.expand, children: [
      RepaintBoundary(
        child: CustomPaint(
          painter: TideCurvePainter(
            data: data,
            colors: colors,
            text: t.caption.copyWith(
                fontSize: 15, fontWeight: FontWeight.w700, color: p.text),
            dim: t.caption.copyWith(fontSize: 13, color: p.textDim),
            line: p.line,
            hole: p.background,
            labels: labels,
            axis: axis,
            side: side,
          ),
        ),
      ),
      RepaintBoundary(
        child: CustomPaint(
          painter: NowDotPainter(
            data: data,
            colors: colors,
            ring: p.background,
            phase: phase,
            labels: labels,
            axis: axis,
            side: side,
            radius: dotRadius,
          ),
        ),
      ),
    ]);
  }
}

// -- Week ---------------------------------------------------------------

/// Seven days at a glance: one continuous curve across the week (the
/// spring-neap swell shows in its height), today's column lifted, and
/// under each day its highest high and lowest low.
class TideWeekStrip extends StatelessWidget {
  const TideWeekStrip({
    super.key,
    required this.table,
    required this.now,
  });

  final TideTable table;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final colors = WaterColors.of(p);
    final days = <DateTime>[wallDayStart(now)];
    while (days.length < 8) {
      days.add(nextWallDay(days.last));
    }
    final data = CurveData.of(table, days.first, days.last,
        now: now, nights: false, step: const Duration(minutes: 30));
    final cap = t.caption.copyWith(fontSize: 13, height: 1.25);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SizedBox(
        height: 20,
        child: Row(children: [
          for (var i = 0; i < 7; i++)
            Expanded(
              child: Text(i == 0 ? 'Today' : weekdayText(days[i]),
                  key: Key('tides.week.$i'),
                  textAlign: TextAlign.center,
                  style: t.caption.copyWith(
                      fontSize: 14,
                      fontWeight: i == 0 ? FontWeight.w800 : FontWeight.w600,
                      color: i == 0 ? p.text : p.textDim)),
            ),
        ]),
      ),
      SizedBox(
        height: 34,
        child: data == null
            ? null
            : CustomPaint(painter: _WeekCurvePainter(data, colors, p.line)),
      ),
      const SizedBox(height: 2),
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        for (var i = 0; i < 7; i++)
          Expanded(child: _day(table.between(days[i], days[i + 1]), cap, p)),
      ]),
    ]);
  }

  Widget _day(List<TideExtreme> ex, TextStyle cap, CartPalette p) {
    TideExtreme? hi, lo;
    for (final e in ex) {
      if (e.high && (hi == null || e.ft > hi.ft)) hi = e;
      if (!e.high && (lo == null || e.ft < lo.ft)) lo = e;
    }
    Text line(String s, Color c) => Text(s,
        maxLines: 1,
        softWrap: false,
        overflow: TextOverflow.fade,
        textAlign: TextAlign.center,
        style: cap.copyWith(color: c));
    return Column(children: [
      line(hi == null ? '—' : '↑${tideTime(hi.at, short: true)}', p.text),
      line(lo == null ? '—' : '↓${tideTime(lo.at, short: true)}', p.textDim),
    ]);
  }
}

class _WeekCurvePainter extends CustomPainter {
  _WeekCurvePainter(this.data, this.colors, this.line);
  final CurveData data;
  final WaterColors colors;
  final Color line;

  @override
  void paint(Canvas canvas, Size size) {
    final plot = Rect.fromLTWH(0, 3, size.width, size.height - 6);
    final g = CurveGeometry(data, plot);
    final col = size.width / 7;
    canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(1, 0, col - 2, size.height),
            const Radius.circular(8)),
        Paint()..color = colors.curve.withValues(alpha: .10));
    final sep = Paint()
      ..color = line
      ..strokeWidth = 1;
    for (var i = 1; i < 7; i++) {
      canvas.drawLine(
          Offset(col * i, 6), Offset(col * i, size.height - 6), sep);
    }
    final path = Path();
    for (var i = 0; i < data.points.length; i++) {
      final (t, h) = data.points[i];
      final o = g.at(t, h);
      i == 0 ? path.moveTo(o.dx, o.dy) : path.lineTo(o.dx, o.dy);
    }
    final fill = Path.from(path)
      ..lineTo(g.x(data.points.last.$1), size.height)
      ..lineTo(g.x(data.points.first.$1), size.height)
      ..close();
    canvas.drawPath(
        fill,
        Paint()
          ..shader = LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                colors.curve.withValues(alpha: .28),
                colors.curve.withValues(alpha: 0),
              ]).createShader(Offset.zero & size));
    canvas.drawPath(
        path,
        Paint()
          ..color = colors.curve
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.8
          ..strokeJoin = StrokeJoin.round);
    final n = data.now, ft = data.nowFt;
    if (n != null && ft != null) {
      final o = g.at(n, ft);
      canvas.drawCircle(o, 4.5, Paint()..color = colors.curve);
      canvas.drawCircle(
          o, 2, Paint()..color = colors.foam.withValues(alpha: 1));
    }
  }

  @override
  bool shouldRepaint(_WeekCurvePainter old) =>
      old.data != data || old.colors != colors;
}
