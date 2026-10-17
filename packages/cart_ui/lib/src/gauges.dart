import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'tokens.dart';

/// Power bar centred on zero: regen grows left in green, draw grows right
/// in the accent. [kw] > 0 = draw, < 0 = regen; null = unknown.
class PowerBar extends StatelessWidget {
  const PowerBar({
    super.key,
    required this.kw,
    this.maxDrawKw = 10,
    this.maxRegenKw = 5,
    this.height = 18,
    this.stale = false,
  });

  final double? kw;
  final double maxDrawKw;
  final double maxRegenKw;
  final double height;
  final bool stale;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return SizedBox(
      height: height,
      child: CustomPaint(
        painter: _PowerBarPainter(
          kw: kw,
          maxDraw: maxDrawKw,
          maxRegen: maxRegenKw,
          track: p.surfaceHigh,
          draw: stale ? p.textFaint : p.accent,
          regen: stale ? p.textFaint : p.charge,
          tick: p.textDim,
        ),
        size: Size.infinite,
      ),
    );
  }
}

class _PowerBarPainter extends CustomPainter {
  _PowerBarPainter({
    required this.kw,
    required this.maxDraw,
    required this.maxRegen,
    required this.track,
    required this.draw,
    required this.regen,
    required this.tick,
  });

  final double? kw;
  final double maxDraw, maxRegen;
  final Color track, draw, regen, tick;

  @override
  void paint(Canvas canvas, Size size) {
    final r = Radius.circular(size.height / 2);
    canvas.drawRRect(
        RRect.fromRectAndRadius(Offset.zero & size, r), Paint()..color = track);
    // Zero sits where regen and draw ranges meet.
    final zeroX = size.width * maxRegen / (maxRegen + maxDraw);
    final v = kw;
    if (v != null && v != 0) {
      final Rect bar;
      final Color c;
      if (v > 0) {
        final w = (size.width - zeroX) * math.min(v / maxDraw, 1.0);
        bar = Rect.fromLTWH(zeroX, 0, w, size.height);
        c = draw;
      } else {
        final w = zeroX * math.min(-v / maxRegen, 1.0);
        bar = Rect.fromLTWH(zeroX - w, 0, w, size.height);
        c = regen;
      }
      canvas.drawRRect(RRect.fromRectAndRadius(bar, r), Paint()..color = c);
    }
    canvas.drawRect(Rect.fromLTWH(zeroX - 1.5, -4, 3, size.height + 8),
        Paint()..color = tick);
  }

  @override
  bool shouldRepaint(_PowerBarPainter o) =>
      o.kw != kw ||
      o.draw != draw ||
      o.regen != regen ||
      o.track != track ||
      o.maxDraw != maxDraw ||
      o.maxRegen != maxRegen;
}

/// F / N / R with the active one highlighted.
class GearSelector extends StatelessWidget {
  const GearSelector({super.key, required this.gear, this.stale = false});
  final String? gear;
  final bool stale;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      for (final g in const ['R', 'N', 'F'])
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: Text(
            g,
            style: context.type.title.copyWith(
              fontSize: 34,
              color: g == gear
                  ? (stale ? p.textDim : p.text)
                  : p.textFaint.withValues(alpha: .7),
              fontWeight: g == gear ? FontWeight.w700 : FontWeight.w500,
            ),
          ),
        ),
    ]);
  }
}

/// Bulk -> Absorb -> Finish -> Equalize. [active] is the running step (or
/// null when idle); steps before it are done; [complete] marks all done.
class PhaseTrack extends StatelessWidget {
  const PhaseTrack({
    super.key,
    required this.steps,
    required this.active,
    this.complete = false,
  });

  final List<String> steps;
  final int? active;
  final bool complete;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final children = <Widget>[];
    for (var i = 0; i < steps.length; i++) {
      final done = complete || (active != null && i < active!);
      final on = !complete && active == i;
      final c =
          on ? p.charge : (done ? p.charge.withValues(alpha: .55) : p.line);
      children.add(Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              height: 8,
              decoration: BoxDecoration(
                color: c,
                borderRadius: BorderRadius.circular(4),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              steps[i],
              style: context.type.small.copyWith(
                color: on ? p.text : (done ? p.textDim : p.textFaint),
                fontWeight: on ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
          ],
        ),
      ));
      if (i < steps.length - 1) children.add(const SizedBox(width: 8));
    }
    return Row(children: children);
  }
}
