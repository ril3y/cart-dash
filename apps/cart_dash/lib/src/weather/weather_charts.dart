import 'dart:math' as math;

import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../time/wall_clock.dart';
import 'weather_model.dart';

/// The hourly strip: the temperature as a smooth curve over chance-of-rain
/// bars, for the next [hours] hours. [detailed] adds the temperature every
/// three hours and hour labels under the bars (the pane); without it, the
/// curve alone with its first, warmest and last figures (Home widgets).
/// One painter, no layout per hour, so a 24-hour strip costs one paint.
class HourlyChart extends StatelessWidget {
  const HourlyChart({
    super.key,
    required this.points,
    required this.units,
    this.hours = 24,
    this.detailed = true,
  });

  final List<HourlyPoint> points;
  final WeatherUnits units;
  final int hours;
  final bool detailed;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final pts = points.take(hours).toList();
    return RepaintBoundary(
      child: CustomPaint(
        painter: _HourlyPainter(
          points: pts,
          units: units,
          detailed: detailed,
          line: p.text,
          dim: p.textDim,
          faint: p.textFaint,
          grid: p.line,
          rain: p.accent,
          labelStyle: t.caption.copyWith(fontSize: 14, color: p.textDim),
          figureStyle: t.caption.copyWith(
              fontSize: detailed ? 16 : 15,
              fontWeight: FontWeight.w700,
              color: p.text),
          clock: displayClock,
        ),
        size: Size.infinite,
      ),
    );
  }
}

/// "3p" / "15": an hour label in the owner's clock format.
String hourLabel(DateTime start, WallClock clock) {
  final w = clock.wall(start);
  if (clock.use24h) return w.hour.toString().padLeft(2, '0');
  final h = w.hour % 12 == 0 ? 12 : w.hour % 12;
  return '$h${w.hour < 12 ? 'a' : 'p'}';
}

class _HourlyPainter extends CustomPainter {
  _HourlyPainter({
    required this.points,
    required this.units,
    required this.detailed,
    required this.line,
    required this.dim,
    required this.faint,
    required this.grid,
    required this.rain,
    required this.labelStyle,
    required this.figureStyle,
    required this.clock,
  });

  final List<HourlyPoint> points;
  final WeatherUnits units;
  final bool detailed;
  final Color line, dim, faint, grid, rain;
  final TextStyle labelStyle, figureStyle;
  final WallClock clock;

  void _text(Canvas c, String s, TextStyle style, Offset centre,
      {double? maxX}) {
    final tp = TextPainter(
        text: TextSpan(text: s, style: style),
        textDirection: TextDirection.ltr,
        maxLines: 1)
      ..layout();
    var x = centre.dx - tp.width / 2;
    if (x < 0) x = 0;
    if (maxX != null && x + tp.width > maxX) x = maxX - tp.width;
    tp.paint(c, Offset(x, centre.dy - tp.height / 2));
  }

  @override
  void paint(Canvas canvas, Size size) {
    final n = points.length;
    if (n < 2) return;
    final labelH = detailed ? 22.0 : 0.0;
    const topPad = 24.0;
    final chartH = size.height - labelH;
    final barMax = chartH * (detailed ? .34 : .4);
    final step = size.width / n;
    double x(int i) => step * (i + .5);

    // Chance of rain: bars from the bottom, deeper blue for likelier.
    final bars = Paint();
    for (var i = 0; i < n; i++) {
      final pop = (points[i].popPct ?? 0).clamp(0, 100) / 100;
      if (pop <= 0) continue;
      final h = math.max(2.0, barMax * pop);
      bars.color = rain.withValues(alpha: .25 + .6 * pop);
      canvas.drawRRect(
          RRect.fromRectAndCorners(
              Rect.fromLTWH(x(i) - step * .32, chartH - h, step * .64, h),
              topLeft: const Radius.circular(3),
              topRight: const Radius.circular(3)),
          bars);
    }
    canvas.drawLine(
        Offset(0, chartH), Offset(size.width, chartH), Paint()..color = grid);

    // Temperature curve over the space above the bars.
    final temps = [for (final p in points) p.tempC];
    final known = temps.whereType<double>().toList();
    if (known.length < 2) return;
    final lo = known.reduce(math.min), hi = known.reduce(math.max);
    final span = math.max(hi - lo, 2.0);
    final top = topPad, bottom = chartH - barMax - 10;
    double y(double c) => bottom - (c - lo) / span * (bottom - top);
    final pts = <Offset>[
      for (var i = 0; i < n; i++)
        if (temps[i] != null) Offset(x(i), y(temps[i]!))
    ];
    final path = Path()..moveTo(pts.first.dx, pts.first.dy);
    for (var i = 0; i < pts.length - 1; i++) {
      // Catmull-Rom as cubic Béziers: smooth through every hour.
      final p0 = i == 0 ? pts[i] : pts[i - 1];
      final p1 = pts[i], p2 = pts[i + 1];
      final p3 = i + 2 < pts.length ? pts[i + 2] : p2;
      path.cubicTo(
          p1.dx + (p2.dx - p0.dx) / 6,
          p1.dy + (p2.dy - p0.dy) / 6,
          p2.dx - (p3.dx - p1.dx) / 6,
          p2.dy - (p3.dy - p1.dy) / 6,
          p2.dx,
          p2.dy);
    }
    final fill = Path.from(path)
      ..lineTo(pts.last.dx, bottom + 4)
      ..lineTo(pts.first.dx, bottom + 4)
      ..close();
    canvas.drawPath(
        fill,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [line.withValues(alpha: .12), line.withValues(alpha: 0)],
          ).createShader(Rect.fromLTRB(0, top, size.width, bottom + 4)));
    canvas.drawPath(
        path,
        Paint()
          ..color = line
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.5
          ..strokeJoin = StrokeJoin.round);
    canvas.drawCircle(pts.first, 4.5, Paint()..color = line);

    // Figures: every three hours (detailed), else first, warmest and last.
    final hot = temps.indexOf(hi);
    // The warmest only when it is clear of the first and last labels.
    final apart = 3 * 16 / step;
    final marks = detailed
        ? [for (var i = 0; i < n; i += 3) i]
        : {
            0,
            if (hot - 0 > apart && n - 1 - hot > apart) hot,
            n - 1,
          }.toList();
    for (final i in marks) {
      final c = temps[i];
      if (c == null) continue;
      _text(canvas, units.deg(c), figureStyle, Offset(x(i), y(c) - 14),
          maxX: size.width);
    }
    if (detailed) {
      for (var i = 0; i < n; i += 3) {
        _text(canvas, i == 0 ? 'Now' : hourLabel(points[i].start, clock),
            labelStyle, Offset(x(i), chartH + labelH / 2 + 2),
            maxX: size.width);
      }
    }
  }

  @override
  bool shouldRepaint(_HourlyPainter old) =>
      old.points != points ||
      old.units != units ||
      old.detailed != detailed ||
      old.line != line ||
      old.clock.use24h != clock.use24h;
}

/// A day's low-to-high bar on the week's scale (the 7-day list).
class TempRangeBar extends StatelessWidget {
  const TempRangeBar({
    super.key,
    required this.low,
    required this.high,
    required this.weekLow,
    required this.weekHigh,
  });

  final double? low, high;
  final double weekLow, weekHigh;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return CustomPaint(
      size: const Size(double.infinity, 8),
      painter: _RangePainter(
          low: low,
          high: high,
          weekLow: weekLow,
          weekHigh: weekHigh,
          track: p.line,
          cool: p.accent,
          warm: p.warn),
    );
  }
}

class _RangePainter extends CustomPainter {
  _RangePainter({
    required this.low,
    required this.high,
    required this.weekLow,
    required this.weekHigh,
    required this.track,
    required this.cool,
    required this.warm,
  });

  final double? low, high;
  final double weekLow, weekHigh;
  final Color track, cool, warm;

  @override
  void paint(Canvas canvas, Size size) {
    final r = Radius.circular(size.height / 2);
    canvas.drawRRect(
        RRect.fromRectAndRadius(Offset.zero & size, r), Paint()..color = track);
    final lo = low ?? high, hi = high ?? low;
    if (lo == null || hi == null) return;
    final span = math.max(weekHigh - weekLow, 1.0);
    double fx(double v) => ((v - weekLow) / span).clamp(0.0, 1.0) * size.width;
    final a = fx(lo), b = math.max(fx(hi), a + size.height);
    final rect = Rect.fromLTRB(a, 0, math.min(b, size.width), size.height);
    canvas.drawRRect(
        RRect.fromRectAndRadius(rect, r),
        Paint()
          ..shader = LinearGradient(colors: [cool, warm])
              .createShader(Offset.zero & size));
  }

  @override
  bool shouldRepaint(_RangePainter old) =>
      old.low != low ||
      old.high != high ||
      old.weekLow != weekLow ||
      old.weekHigh != weekHigh ||
      old.track != track;
}
