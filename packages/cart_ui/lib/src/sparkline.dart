import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';

import 'tokens.dart';

/// A small line chart without axes (fl_chart). [marked] indexes get a dot
/// in [markColor] (e.g. charges that ran equalize).
class Sparkline extends StatelessWidget {
  const Sparkline({
    super.key,
    required this.values,
    this.marked = const {},
    this.color,
    this.markColor,
    this.height = 96,
  });

  final List<double> values;
  final Set<int> marked;
  final Color? color;
  final Color? markColor;
  final double height;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final c = color ?? p.accent;
    if (values.length < 2) {
      return SizedBox(
        height: height,
        child: Center(
            child: Text('Not enough charges yet', style: context.type.small)),
      );
    }
    final lo = values.reduce(math.min), hi = values.reduce(math.max);
    final pad = math.max((hi - lo) * .15, 1.0);
    return SizedBox(
      height: height,
      child: LineChart(
        duration: Duration.zero,
        LineChartData(
          minX: 0,
          maxX: (values.length - 1).toDouble(),
          minY: lo - pad,
          maxY: hi + pad,
          titlesData: const FlTitlesData(show: false),
          gridData: const FlGridData(show: false),
          borderData: FlBorderData(show: false),
          lineTouchData: const LineTouchData(enabled: false),
          lineBarsData: [
            LineChartBarData(
              spots: [
                for (var i = 0; i < values.length; i++)
                  FlSpot(i.toDouble(), values[i])
              ],
              isCurved: false,
              color: c,
              barWidth: 3,
              belowBarData: BarAreaData(
                show: true,
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [c.withValues(alpha: .28), c.withValues(alpha: 0)],
                ),
              ),
              dotData: FlDotData(
                show: marked.isNotEmpty,
                checkToShowDot: (spot, _) => marked.contains(spot.x.round()),
                getDotPainter: (_, __, ___, ____) => FlDotCirclePainter(
                  radius: 5,
                  color: markColor ?? p.charge,
                  strokeWidth: 2,
                  strokeColor: p.surface,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
