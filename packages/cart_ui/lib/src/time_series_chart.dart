import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'tokens.dart';

/// One value at a time (epoch seconds).
class ChartPoint {
  const ChartPoint(this.t, this.v, {this.id});
  final double t;
  final double v;

  /// What the point stands for (a dot line's item: a trip, say), handed
  /// back by [TimeSeriesChart.onDotTap] and matched by
  /// [TimeSeriesChart.selectedId]. Two items may share a time; the id
  /// tells them apart. Lost when points are bucket-averaged.
  final Object? id;
}

enum ChartSide { left, right }

/// One plotted line.
class ChartLine {
  const ChartLine({
    required this.label,
    required this.points,
    required this.color,
    this.unit = '',
    this.side = ChartSide.left,
    this.zeroBased = false,
    this.decimals = 0,
    this.minSpan = 1,
    this.dots = false,
  });

  final String label;
  final String unit;

  /// Oldest first.
  final List<ChartPoint> points;
  final Color color;
  final ChartSide side;

  /// The scale starts at 0 (amps); otherwise it hugs the data (volts).
  final bool zeroBased;

  /// Decimals on the axis labels.
  final int decimals;

  /// Smallest span of the scale (so a flat line isn't blown up).
  final double minSpan;

  /// One value per item (a trip, a charge), not a signal over time: each
  /// point is a dot, joined by a thin straight line, with no fill or glow
  /// (a smoothed curve between items would invent values between them).
  final bool dots;
}

/// A tinted stretch of time with a label at its top (a charge stage).
class ChartBand {
  const ChartBand(this.label, this.from, this.to, this.color);
  final String label;
  final double from;
  final double to;
  final Color color;
}

/// A time-series chart drawn for the dash: up to one scale per side, soft
/// glowing lines with a fill under them, tinted bands, and (when [live]) a
/// dot pulsing at each line's newest point. Takes plain values; the app
/// binds it to sessions and signals.
///
/// Cheap to animate: the chart is painted once per data change behind a
/// [RepaintBoundary]; only the leading-edge pulse repaints per frame, and
/// not at all with reduced motion (MediaQuery.disableAnimations).
class TimeSeriesChart extends StatefulWidget {
  const TimeSeriesChart({
    super.key,
    required this.lines,
    required this.minX,
    required this.maxX,
    this.bands = const [],
    this.live = false,
    this.xLabel,
    this.gapSeconds = 120,
    this.maxPoints = 360,
    this.emptyText,
    this.zoomable = false,
    this.boundsMinX,
    this.boundsMaxX,
    this.minSpanSeconds = 120,
    this.viewId,
    this.xTicks,
    this.onDotTap,
    this.selectedId,
  });

  /// The scale one side's [lines] get: its lowest and highest tick and the
  /// step between ticks (for tests).
  @visibleForTesting
  static ({double lo, double hi, double step}) scaleOf(
      Iterable<ChartLine> lines) {
    final s = _Scale.of(lines);
    return (lo: s.lo, hi: s.hi, step: s.step);
  }

  final List<ChartLine> lines;
  final List<ChartBand> bands;

  /// Time window, epoch seconds.
  final double minX;
  final double maxX;
  final bool live;

  /// Label for an x tick (default: elapsed "1h", "30m" from [minX]).
  final String Function(double t)? xLabel;

  /// Where the x ticks go, given the visible range (default: even steps
  /// of time). Calendar days, say, are the caller's: only it knows the
  /// owner's zone. Labels that would touch are thinned to every n-th
  /// tick, whatever the source.
  final List<double> Function(double minX, double maxX)? xTicks;

  /// A longer silence breaks the line (no data, not a flat value).
  final double gapSeconds;

  /// Points drawn per line (bucket-averaged down to this).
  final int maxPoints;

  /// Shown in the middle while no line has two points.
  final String? emptyText;

  /// Pinch to zoom the time axis, drag to pan while zoomed in, double-tap
  /// to go back to [minX]..[maxX]. Off by default: a one-finger drag would
  /// otherwise compete with a scrolling page around the chart.
  final bool zoomable;

  /// How far a zoomed view may pan or zoom out (default [minX]..[maxX]).
  final double? boundsMinX;
  final double? boundsMaxX;

  /// The narrowest view a pinch reaches.
  final double minSpanSeconds;

  /// Tapping near a dot of a [ChartLine.dots] line (within
  /// [dotHitRadius]) reports that dot (with its [ChartPoint.id]). Ignored
  /// while [zoomable].
  final ValueChanged<ChartPoint>? onDotTap;

  /// Dots whose [ChartPoint.id] is this are drawn ringed (the selected
  /// item). Null rings none.
  final Object? selectedId;

  /// How close (px) a tap must land to a dot to pick it.
  static const double dotHitRadius = 28;

  /// A new value drops the zoom (the owner picked another window). While
  /// [live], a view that ends at the newest reading keeps following it.
  final Object? viewId;

  /// The time range on screen now (epoch seconds), after any zoom.
  @visibleForTesting
  static (double, double) visibleRangeOf(State<TimeSeriesChart> state) =>
      (state as _TimeSeriesChartState)._current;

  /// Where the dot with [id] is drawn, in the chart's own coordinates
  /// (for tests that tap it); null when no dot line has that point.
  @visibleForTesting
  static Offset? dotOffsetOf(State<TimeSeriesChart> state, Object id) {
    final st = state as _TimeSeriesChartState;
    final (a, b) = st._current;
    final m = _ChartModel.build(st.widget, a, b);
    final r = m.plot(st.context.size!);
    for (final l in m.lines) {
      if (!l.line.dots) continue;
      for (final seg in l.segments) {
        for (final p in seg) {
          if (p.id == id) return m.at(r, l.line.side, p);
        }
      }
    }
    return null;
  }

  @override
  State<TimeSeriesChart> createState() => _TimeSeriesChartState();
}

class _TimeSeriesChartState extends State<TimeSeriesChart>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1600),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncPulse();
  }

  @override
  void didUpdateWidget(TimeSeriesChart old) {
    super.didUpdateWidget(old);
    _syncPulse();
    if (old.viewId != widget.viewId || !widget.zoomable) {
      _view = null;
    } else if (_view case (final a, final b)) {
      // A view that ended at the live edge follows it as the charge grows.
      final grow = widget.maxX - old.maxX;
      if (widget.live && grow > 0 && (old.maxX - b).abs() < 1) {
        _view = (a + grow, b + grow);
      }
    }
  }

  /// The zoomed view (epoch seconds); null = [minX]..[maxX].
  (double, double)? _view;
  (double, double)? _gestureStartView;
  double _gestureStartFocal = 0;
  double _plotWidth = 1;

  /// The zoom never leaves the readings: the bounds, narrowed to the
  /// first and last point (an axis padded past the newest reading would
  /// otherwise zoom into nothing).
  double get _loBound {
    final lo = math.min(widget.boundsMinX ?? widget.minX, widget.minX);
    final d = _dataRange;
    return d == null ? lo : math.max(lo, d.$1);
  }

  double get _hiBound {
    final hi = math.max(widget.boundsMaxX ?? widget.maxX, widget.maxX);
    final d = _dataRange;
    return d == null ? hi : math.min(hi, d.$2);
  }

  /// First and last reading over all lines; null without two.
  (double, double)? get _dataRange {
    double? a, b;
    for (final l in widget.lines) {
      if (l.points.isEmpty) continue;
      final f = l.points.first.t, z = l.points.last.t;
      a = a == null ? f : math.min(a, f);
      b = b == null ? z : math.max(b, z);
    }
    return a == null || b == null || b <= a ? null : (a, b);
  }

  (double, double) get _current => _view ?? (widget.minX, widget.maxX);

  /// Keeps [a]..[b] inside the bounds and at least [minSpanSeconds] wide.
  (double, double) _clamp(double a, double b) {
    final full = _hiBound - _loBound;
    final span = (b - a).clamp(math.min(widget.minSpanSeconds, full), full);
    var lo = a;
    if (lo < _loBound) lo = _loBound;
    if (lo + span > _hiBound) lo = _hiBound - span;
    return (lo, lo + span);
  }

  void _scaleStart(ScaleStartDetails d) {
    // Too little data to zoom into: leave the chart as it is.
    if (_hiBound - _loBound < widget.minSpanSeconds) {
      _gestureStartView = null;
      return;
    }
    final (a, b) = _current;
    _gestureStartView = _clamp(a, b);
    _gestureStartFocal = d.localFocalPoint.dx;
  }

  void _scaleUpdate(ScaleUpdateDetails d) {
    final start = _gestureStartView;
    if (start == null) return;
    final (a, b) = start;
    final span = b - a;
    const plotLeft = _ChartModel.padLeft;
    // The time under the fingers when the gesture began stays under them.
    final f0 = ((_gestureStartFocal - plotLeft) / _plotWidth).clamp(0.0, 1.0);
    final anchor = a + f0 * span;
    final scale =
        d.pointerCount > 1 && d.horizontalScale > 0 ? d.horizontalScale : 1.0;
    final newSpan = span / scale;
    final f1 = ((d.localFocalPoint.dx - plotLeft) / _plotWidth).clamp(0.0, 1.0);
    final lo = anchor - f1 * newSpan;
    final next = _clamp(lo, lo + newSpan);
    final whole = next.$1 <= _loBound + 1e-6 &&
        next.$2 >= _hiBound - 1e-6 &&
        widget.minX <= _loBound + 1e-6 &&
        widget.maxX >= _hiBound - 1e-6;
    setState(() => _view = whole ? null : next);
  }

  void _syncPulse() {
    final animate = widget.live && !MediaQuery.disableAnimationsOf(context);
    if (animate && !_pulse.isAnimating) {
      _pulse.repeat();
    } else if (!animate && _pulse.isAnimating) {
      _pulse.stop();
      _pulse.value = 0;
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final style = _ChartStyle(
      axis: t.caption.copyWith(fontSize: 15, color: p.textDim),
      band: t.caption.copyWith(
        fontSize: 13,
        fontWeight: FontWeight.w700,
        letterSpacing: 1.2,
        color: p.textDim,
      ),
      grid: p.line,
      night: p.isNight,
    );
    final (vMin, vMax) = _current;
    final model = _ChartModel.build(widget, vMin, vMax);
    // A line needs two points; a dot line (one value per item) one.
    final hasData = model.lines
        .any((l) => l.segments.any((s) => s.length > (l.line.dots ? 0 : 1)));
    final chart = Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(
          child: CustomPaint(painter: _ChartPainter(model, style, widget)),
        ),
        if (widget.live && hasData)
          RepaintBoundary(
            child: CustomPaint(
              painter: _PulsePainter(
                model,
                _pulse,
                animate: !MediaQuery.disableAnimationsOf(context),
              ),
            ),
          ),
        if (!hasData && widget.emptyText != null)
          Center(
            child: Text(
              widget.emptyText!,
              textAlign: TextAlign.center,
              style: t.small.copyWith(color: p.textFaint),
            ),
          ),
      ],
    );
    final onDot = widget.onDotTap;
    if (!widget.zoomable && onDot != null) {
      return LayoutBuilder(builder: (context, box) {
        final r = model.plot(box.biggest);
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (d) {
            ChartPoint? best;
            var bestD = TimeSeriesChart.dotHitRadius;
            for (final l in model.lines) {
              if (!l.line.dots) continue;
              for (final seg in l.segments) {
                for (final p in seg) {
                  final dist =
                      (model.at(r, l.line.side, p) - d.localPosition).distance;
                  if (dist <= bestD) {
                    bestD = dist;
                    best = p;
                  }
                }
              }
            }
            if (best != null) onDot(best);
          },
          child: chart,
        );
      });
    }
    if (!widget.zoomable) return chart;
    return LayoutBuilder(builder: (context, box) {
      _plotWidth = math.max(
          1, box.maxWidth - _ChartModel.padLeft - _ChartModel.padRight);
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onScaleStart: _scaleStart,
        onScaleUpdate: _scaleUpdate,
        onScaleEnd: (_) => _gestureStartView = null,
        onDoubleTap: () => setState(() => _view = null),
        child: chart,
      );
    });
  }
}

class _ChartStyle {
  const _ChartStyle({
    required this.axis,
    required this.band,
    required this.grid,
    required this.night,
  });
  final TextStyle axis;
  final TextStyle band;
  final Color grid;
  final bool night;

  @override
  bool operator ==(Object other) =>
      other is _ChartStyle &&
      other.axis == axis &&
      other.band == band &&
      other.grid == grid &&
      other.night == night;

  @override
  int get hashCode => Object.hash(axis, band, grid, night);
}

/// A side's scale: [lo]..[hi] in ticks of [step].
class _Scale {
  const _Scale(this.lo, this.hi, this.step, this.decimals);
  final double lo;
  final double hi;
  final double step;
  final int decimals;

  static double _nice(double raw) {
    if (raw <= 0) return 1;
    final mag = math.pow(10, (math.log(raw) / math.ln10).floor()).toDouble();
    final f = raw / mag;
    final n = f <= 1 ? 1 : (f <= 2 ? 2 : (f <= 2.5 ? 2.5 : (f <= 5 ? 5 : 10)));
    return n * mag;
  }

  static _Scale of(Iterable<ChartLine> lines) {
    var lo = double.infinity, hi = -double.infinity;
    var zero = false, span = 1.0, decimals = 0;
    for (final l in lines) {
      zero |= l.zeroBased;
      span = math.max(span, l.minSpan);
      decimals = math.max(decimals, l.decimals);
      for (final p in l.points) {
        lo = math.min(lo, p.v);
        hi = math.max(hi, p.v);
      }
    }
    if (!lo.isFinite) {
      lo = 0;
      hi = span;
    }
    // No data below zero: the scale never shows negatives (a speed of 0
    // is the bottom line, not the middle of -2..2).
    final nonNegative = lo >= 0;
    if (zero) lo = math.min(0, lo);
    if (hi - lo < span) {
      final mid = zero ? lo + span / 2 : (hi + lo) / 2;
      lo = zero ? lo : mid - span / 2;
      hi = mid + span / 2;
    }
    if (nonNegative && lo < 0) {
      hi -= lo;
      lo = 0;
    }
    final step = _nice((hi - lo) / 4);
    final nlo = (lo / step).floor() * step;
    var nhi = (hi / step).ceil() * step;
    if (nhi <= nlo) nhi = nlo + step;
    return _Scale(nlo, nhi, step, step < 1 ? 1 : decimals);
  }
}

class _ModelLine {
  _ModelLine(this.line, this.segments);
  final ChartLine line;

  /// Runs of points without a gap.
  final List<List<ChartPoint>> segments;
}

/// Everything both painters need, computed once per build.
class _ChartModel {
  _ChartModel(this.lines, this.left, this.right, this.minX, this.maxX);

  final List<_ModelLine> lines;
  final _Scale? left;
  final _Scale? right;
  final double minX;
  final double maxX;

  static const padLeft = 52.0, padRight = 48.0, padTop = 24.0, padBottom = 26.0;

  Rect plot(Size s) => Rect.fromLTRB(
        padLeft,
        padTop,
        math.max(padLeft + 1, s.width - padRight),
        math.max(padTop + 1, s.height - padBottom),
      );

  _Scale? scaleOf(ChartSide side) => side == ChartSide.left ? left : right;

  Offset at(Rect r, ChartSide side, ChartPoint p) {
    final sc = scaleOf(side)!;
    final x = r.left + (p.t - minX) / (maxX - minX) * r.width;
    final y = r.bottom - (p.v - sc.lo) / (sc.hi - sc.lo) * r.height;
    return Offset(x, y.clamp(r.top - 2, r.bottom + 2));
  }

  static _ChartModel build(TimeSeriesChart w, double viewMin, double viewMax) {
    final minX = viewMin, maxX = math.max(viewMax, viewMin + 1);
    final lines = <_ModelLine>[];
    for (final l in w.lines) {
      final inside = [
        for (final p in l.points)
          if (p.t >= minX && p.t <= maxX && p.v.isFinite) p,
      ];
      final pts = _downsample(inside, minX, maxX, w.maxPoints);
      final segs = <List<ChartPoint>>[];
      var cur = <ChartPoint>[];
      for (final p in pts) {
        if (cur.isNotEmpty && p.t - cur.last.t > w.gapSeconds) {
          segs.add(cur);
          cur = [];
        }
        cur.add(p);
      }
      if (cur.isNotEmpty) segs.add(cur);
      lines.add(_ModelLine(l, segs));
    }
    final l = w.lines.where((l) => l.side == ChartSide.left);
    final r = w.lines.where((l) => l.side == ChartSide.right);
    return _ChartModel(
      lines,
      l.isEmpty ? null : _Scale.of(l),
      r.isEmpty ? null : _Scale.of(r),
      minX,
      maxX,
    );
  }

  /// Bucket averages over equal time slices, keeping the newest point
  /// exact (the live edge). Empty buckets stay empty, so gaps survive.
  static List<ChartPoint> _downsample(
    List<ChartPoint> pts,
    double minX,
    double maxX,
    int n,
  ) {
    if (pts.length <= n) return pts;
    final width = (maxX - minX) / n;
    final out = <ChartPoint>[];
    var b = -1;
    var st = 0.0, sv = 0.0, c = 0;
    ChartPoint? last;
    void emit() {
      if (c == 1) {
        out.add(last!);
      } else if (c > 0) {
        out.add(ChartPoint(st / c, sv / c));
      }
    }

    for (final p in pts) {
      final nb = ((p.t - minX) / width).floor();
      if (nb != b) {
        emit();
        b = nb;
        st = sv = 0;
        c = 0;
      }
      st += p.t;
      sv += p.v;
      c++;
      last = p;
    }
    emit();
    if (out.isNotEmpty) out[out.length - 1] = pts.last;
    return out;
  }
}

class _ChartPainter extends CustomPainter {
  _ChartPainter(this.m, this.style, this.w);
  final _ChartModel m;
  final _ChartStyle style;
  final TimeSeriesChart w;

  void _text(
    Canvas c,
    String s,
    TextStyle st,
    Offset o, {
    TextAlign align = TextAlign.left,
    double? maxWidth,
    bool wholeOnly = false,
  }) {
    final tp = TextPainter(
      text: TextSpan(text: s, style: st),
      textDirection: TextDirection.ltr,
      maxLines: 1,
      ellipsis: wholeOnly ? null : '…',
    )..layout(
        maxWidth: wholeOnly ? double.infinity : maxWidth ?? double.infinity);
    // A clipped band name ("A…") says nothing; leave it out.
    if (wholeOnly && maxWidth != null && tp.width > maxWidth) return;
    final dx = switch (align) {
      TextAlign.right => o.dx - tp.width,
      TextAlign.center => o.dx - tp.width / 2,
      _ => o.dx,
    };
    tp.paint(c, Offset(dx, o.dy - tp.height / 2));
  }

  static String _fmt(double v, int d) => v.toStringAsFixed(d);

  String _xLabel(double t) {
    final f = w.xLabel;
    if (f != null) return f(t);
    final s = (t - m.minX).round();
    if (s >= 3600) {
      final h = s ~/ 3600, mm = (s % 3600) ~/ 60;
      return mm == 0 ? '${h}h' : '${h}h${mm.toString().padLeft(2, '0')}';
    }
    return '${s ~/ 60}m';
  }

  @override
  void paint(Canvas canvas, Size size) {
    final r = m.plot(size);
    // Bands: a soft tint over the full height, label at the top.
    for (final b in w.bands) {
      final x0 = r.left + (b.from - m.minX) / (m.maxX - m.minX) * r.width;
      final x1 = r.left + (b.to - m.minX) / (m.maxX - m.minX) * r.width;
      final a = x0.clamp(r.left, r.right), z = x1.clamp(r.left, r.right);
      if (z - a < 1) continue;
      final rect = Rect.fromLTRB(a, r.top - 20, z, r.bottom);
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, const Radius.circular(6)),
        Paint()..color = b.color,
      );
      _text(
        canvas,
        b.label.toUpperCase(),
        style.band,
        Offset(a + 6, r.top - 10),
        maxWidth: z - a - 8,
        wholeOnly: true,
      );
    }
    // Grid: the left scale's ticks (or the right's).
    final grid = Paint()
      ..color = style.grid
      ..strokeWidth = 1;
    final main = m.left ?? m.right;
    if (main != null) {
      final n = ((main.hi - main.lo) / main.step).round();
      for (var i = 0; i <= n; i++) {
        final y = r.bottom - i / n * r.height;
        canvas.drawLine(Offset(r.left, y), Offset(r.right, y), grid);
        if (m.left != null) {
          _text(
            canvas,
            _fmt(m.left!.lo + i * m.left!.step, m.left!.decimals),
            style.axis,
            Offset(r.left - 8, y),
            align: TextAlign.right,
          );
        }
      }
      final rs = m.right;
      if (rs != null) {
        final rn = ((rs.hi - rs.lo) / rs.step).round();
        for (var i = 0; i <= rn; i++) {
          final y = r.bottom - i / rn * r.height;
          _text(
            canvas,
            _fmt(rs.lo + i * rs.step, rs.decimals),
            style.axis,
            Offset(r.right + 8, y),
          );
        }
      }
    }
    // Units above each scale.
    for (final side in ChartSide.values) {
      final l = m.lines.where((l) => l.line.side == side).firstOrNull;
      if (l == null || l.line.unit.isEmpty) continue;
      _text(
        canvas,
        l.line.unit,
        style.axis.copyWith(color: l.line.color, fontWeight: FontWeight.w700),
        Offset(side == ChartSide.left ? r.left - 8 : r.right + 8, r.top - 12),
        align: side == ChartSide.left ? TextAlign.right : TextAlign.left,
      );
    }
    // Time ticks. A label is drawn only if it clears the last one drawn
    // (measured, so uneven ticks cannot overlap either); a tick without
    // its label is not drawn. Far too many candidates are thinned first.
    final span = m.maxX - m.minX;
    var ticks = [
      for (final t in w.xTicks?.call(m.minX, m.maxX) ?? _evenTicks(m))
        if (t >= m.minX - 1e-6 && t <= m.maxX + 1e-6) t
    ];
    const maxCandidates = 200;
    if (ticks.length > maxCandidates) {
      final every = (ticks.length / maxCandidates).ceil();
      ticks = [for (var i = 0; i < ticks.length; i += every) ticks[i]];
    }
    var lastRight = -double.infinity;
    var drawn = 0;
    // Skipped only for crowding the left edge: kept in case no other
    // label is drawn (one trip at 10:29 has just a 10:00 tick).
    double? edgeTick;
    for (final t in ticks) {
      final x = r.left + (t - m.minX) / span * r.width;
      if (x - r.left < 14 && t != m.minX) {
        edgeTick ??= t;
        continue;
      }
      final label = _xLabel(t);
      // An empty label (a chart that leaves dates to the one under it)
      // draws no tick either.
      if (label.isEmpty) continue;
      final tp = TextPainter(
        text: TextSpan(text: label, style: style.axis),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout();
      final left = x - tp.width / 2;
      if (left < lastRight + 12) continue;
      canvas.drawLine(Offset(x, r.bottom), Offset(x, r.bottom + 5), grid);
      tp.paint(canvas, Offset(left, r.bottom + 15 - tp.height / 2));
      lastRight = x + tp.width / 2;
      drawn++;
    }
    // No label at all would leave the axis without a time: draw the edge
    // one, its text moved inside the plot.
    if (drawn == 0 && edgeTick != null) {
      final label = _xLabel(edgeTick);
      if (label.isNotEmpty) {
        final x = r.left + (edgeTick - m.minX) / span * r.width;
        final tp = TextPainter(
          text: TextSpan(text: label, style: style.axis),
          textDirection: TextDirection.ltr,
          maxLines: 1,
        )..layout();
        canvas.drawLine(Offset(x, r.bottom), Offset(x, r.bottom + 5), grid);
        tp.paint(
            canvas,
            Offset(math.max(r.left, x - tp.width / 2),
                r.bottom + 15 - tp.height / 2));
      }
    }

    // Lines: fill, glow, then the stroke.
    canvas.save();
    canvas.clipRect(
      Rect.fromLTRB(r.left - 4, r.top - 6, r.right + 4, r.bottom),
    );
    for (final l in m.lines) {
      final c = l.line.color;
      if (l.line.dots) {
        _dots(canvas, r, l);
        continue;
      }
      for (final seg in l.segments) {
        if (seg.length < 2) continue;
        final pts = [for (final p in seg) m.at(r, l.line.side, p)];
        final path = _smooth(pts);
        final fill = Path.from(path)
          ..lineTo(pts.last.dx, r.bottom)
          ..lineTo(pts.first.dx, r.bottom)
          ..close();
        canvas.drawPath(
          fill,
          Paint()
            ..shader = ui.Gradient.linear(
              Offset(0, r.top),
              Offset(0, r.bottom),
              [
                c.withValues(alpha: style.night ? .30 : .22),
                c.withValues(alpha: 0),
              ],
            ),
        );
        canvas.drawPath(
          path,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 9
            ..strokeCap = StrokeCap.round
            ..strokeJoin = StrokeJoin.round
            ..color = c.withValues(alpha: style.night ? .45 : .28)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
        );
        canvas.drawPath(
          path,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 3.2
            ..strokeCap = StrokeCap.round
            ..strokeJoin = StrokeJoin.round
            ..color = c,
        );
      }
    }
    canvas.restore();
  }

  /// One item per point: a thin straight line through the dots.
  void _dots(Canvas canvas, Rect r, _ModelLine l) {
    final c = l.line.color;
    for (final seg in l.segments) {
      final pts = [for (final p in seg) m.at(r, l.line.side, p)];
      if (pts.length > 1) {
        canvas.drawPath(
          Path()..addPolygon(pts, false),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2
            ..strokeJoin = StrokeJoin.round
            ..color = c.withValues(alpha: .4),
        );
      }
      for (final (i, o) in pts.indexed) {
        if (w.selectedId != null && seg[i].id == w.selectedId) {
          canvas.drawCircle(o, 11, Paint()..color = c.withValues(alpha: .25));
          canvas.drawCircle(
              o,
              9,
              Paint()
                ..style = PaintingStyle.stroke
                ..strokeWidth = 2.5
                ..color = c);
        }
        canvas.drawCircle(o, 5.5, Paint()..color = c);
      }
    }
  }

  static List<double> _evenTicks(_ChartModel m) {
    final step = _timeStep(m.maxX - m.minX);
    return [
      for (var t = (m.minX / step).ceil() * step; t <= m.maxX + 1e-6; t += step)
        t
    ];
  }

  static double _timeStep(double span) {
    const steps = [
      60.0,
      300.0,
      600.0,
      900.0,
      1800.0,
      3600.0,
      7200.0,
      10800.0,
      21600.0,
      43200.0,
      86400.0,
      172800.0,
      604800.0,
      1209600.0,
      2592000.0,
    ];
    for (final s in steps) {
      if (span / s <= 5) return s;
    }
    return steps.last;
  }

  /// Monotone-ish smoothing: quadratic curves through midpoints, so the
  /// line stays inside its points (no overshoot on a step).
  static Path _smooth(List<Offset> p) {
    final path = Path()..moveTo(p.first.dx, p.first.dy);
    if (p.length == 2) return path..lineTo(p[1].dx, p[1].dy);
    for (var i = 1; i < p.length - 1; i++) {
      final mid = Offset(
        (p[i].dx + p[i + 1].dx) / 2,
        (p[i].dy + p[i + 1].dy) / 2,
      );
      path.quadraticBezierTo(p[i].dx, p[i].dy, mid.dx, mid.dy);
    }
    return path..lineTo(p.last.dx, p.last.dy);
  }

  @override
  bool shouldRepaint(_ChartPainter old) =>
      !identical(old.w, w) ||
      old.style != style ||
      old.m.minX != m.minX ||
      old.m.maxX != m.maxX;
}

class _PulsePainter extends CustomPainter {
  _PulsePainter(this.m, this.pulse, {required this.animate})
      : super(repaint: animate ? pulse : null);
  final _ChartModel m;
  final Animation<double> pulse;
  final bool animate;

  @override
  void paint(Canvas canvas, Size size) {
    final r = m.plot(size);
    final v = animate ? pulse.value : 0.35;
    for (final l in m.lines) {
      final seg = l.segments.lastOrNull;
      if (seg == null || seg.isEmpty) continue;
      final o = m.at(r, l.line.side, seg.last);
      final c = l.line.color;
      canvas.drawCircle(
        o,
        7 + 14 * v,
        Paint()..color = c.withValues(alpha: .35 * (1 - v)),
      );
      canvas.drawCircle(o, 7, Paint()..color = c.withValues(alpha: .25));
      canvas.drawCircle(o, 4.5, Paint()..color = c);
    }
  }

  @override
  bool shouldRepaint(_PulsePainter old) =>
      !identical(old.m, m) || old.animate != animate;
}
