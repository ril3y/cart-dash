import 'package:flutter/material.dart';

import 'tokens.dart';

/// The charge stages as a lit, segmented bar: stages done are solid charge
/// green, the running one glows with a light sweeping through it (the same
/// bottom-up "energy flowing in" feel as the charging stage), the rest are
/// hairline grey. [complete] lights them all. Only the running segment
/// animates (its own RepaintBoundary); static with reduced motion.
class StageBar extends StatefulWidget {
  const StageBar({
    super.key,
    required this.steps,
    required this.active,
    this.complete = false,
    this.height = 14,
    this.activeColor,
  });

  final List<String> steps;
  final int? active;
  final bool complete;
  final double height;

  /// The lit step's colour (default: the palette's charge green). The
  /// charger's post-charge stage uses the accent blue.
  final Color? activeColor;

  @override
  State<StageBar> createState() => _StageBarState();
}

class _StageBarState extends State<StageBar>
    with SingleTickerProviderStateMixin {
  late final AnimationController _sweep = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2200),
  );

  bool get _running => !widget.complete && widget.active != null;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(StageBar old) {
    super.didUpdateWidget(old);
    _sync();
  }

  void _sync() {
    final animate = _running && !MediaQuery.disableAnimationsOf(context);
    if (animate && !_sweep.isAnimating) {
      _sweep.repeat();
    } else if (!animate && _sweep.isAnimating) {
      _sweep.stop();
    }
  }

  @override
  void dispose() {
    _sweep.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final lit = widget.activeColor ?? p.charge;
    final animate = !MediaQuery.disableAnimationsOf(context);
    final children = <Widget>[];
    for (var i = 0; i < widget.steps.length; i++) {
      final done =
          widget.complete || (widget.active != null && i < widget.active!);
      final on = !widget.complete && widget.active == i;
      final radius = BorderRadius.circular(widget.height / 2);
      Widget bar = Container(
        height: widget.height,
        decoration: BoxDecoration(
          color: on
              ? lit
              : (done ? p.charge.withValues(alpha: .55) : p.line),
          borderRadius: radius,
          boxShadow: on
              ? [
                  BoxShadow(
                    color: lit.withValues(alpha: p.isNight ? .55 : .35),
                    blurRadius: 14,
                    spreadRadius: 1,
                  ),
                ]
              : null,
        ),
      );
      if (on) {
        bar = Stack(
          children: [
            bar,
            Positioned.fill(
              child: ClipRRect(
                borderRadius: radius,
                child: RepaintBoundary(
                  child: animate
                      ? AnimatedBuilder(
                          animation: _sweep,
                          builder: (context, _) =>
                              CustomPaint(painter: _Sweep(_sweep.value)),
                        )
                      : const CustomPaint(painter: _Sweep(.5)),
                ),
              ),
            ),
          ],
        );
      }
      children.add(
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              bar,
              const SizedBox(height: 10),
              Text(
                widget.steps[i],
                maxLines: 1,
                overflow: TextOverflow.fade,
                softWrap: false,
                style: context.type.small.copyWith(
                  color: on ? lit : (done ? p.textDim : p.textFaint),
                  fontWeight: on ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      );
      if (i < widget.steps.length - 1) children.add(const SizedBox(width: 8));
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    );
  }
}

/// A soft white highlight travelling left to right.
class _Sweep extends CustomPainter {
  const _Sweep(this.t);
  final double t;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width * .45;
    final x = -w + (size.width + w) * t;
    final rect = Rect.fromLTWH(x, 0, w, size.height);
    canvas.drawRect(
      rect,
      Paint()
        ..shader = const LinearGradient(
          colors: [Color(0x00FFFFFF), Color(0x88FFFFFF), Color(0x00FFFFFF)],
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(_Sweep old) => old.t != t;
}
