import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// Default time constant for [SmoothNumber]: about 130 ms, so a value that
/// arrives at 10 Hz (or irregularly) still moves continuously, and the
/// display trails the bus by a fraction of a frame of data.
const Duration kSmoothTimeConstant = Duration(milliseconds: 130);

/// Eases a displayed number toward the latest [value] every frame
/// (exponential follow, time constant [timeConstant]), so bus values that
/// arrive at <= 10 Hz don't jump. Formats from the eased number in
/// [builder]; text rounded to whole units counts through the values in
/// between.
///
/// - The first value, a jump larger than [snapDelta], and [snap] (e.g. a
///   stale value) are shown at once, without animating.
/// - Null passes straight through; the next value after a null snaps.
/// - Never overshoots; the ticker stops once within [epsilon] of the
///   target, so a settled value costs no frames (and `pumpAndSettle`
///   finishes).
///
/// Only for continuously varying values; discrete ones (gear, counts,
/// phase) are passed as they are.
class SmoothNumber extends StatefulWidget {
  const SmoothNumber({
    super.key,
    required this.value,
    required this.builder,
    this.timeConstant = kSmoothTimeConstant,
    this.snapDelta,
    this.snap = false,
    this.epsilon = 0.001,
  });

  final double? value;
  final Widget Function(BuildContext context, double? value) builder;
  final Duration timeConstant;

  /// Jumps larger than this are shown at once (null: never snap).
  final double? snapDelta;

  /// Show [value] at once (e.g. while it is stale).
  final bool snap;

  /// Close enough to the target to stop animating.
  final double epsilon;

  /// Test hook: when true every [SmoothNumber] shows its target at once.
  static bool debugDisable = false;

  @override
  State<SmoothNumber> createState() => _SmoothNumberState();
}

class _SmoothNumberState extends State<SmoothNumber>
    with SingleTickerProviderStateMixin {
  Ticker? _ticker;
  double? _shown;
  Duration _last = Duration.zero;

  @override
  void initState() {
    super.initState();
    _shown = widget.value;
  }

  @override
  void didUpdateWidget(SmoothNumber old) {
    super.didUpdateWidget(old);
    final target = widget.value, shown = _shown;
    if (target == shown) return;
    final snapDelta = widget.snapDelta;
    if (target == null ||
        shown == null ||
        widget.snap ||
        SmoothNumber.debugDisable ||
        widget.timeConstant <= Duration.zero ||
        (snapDelta != null && (target - shown).abs() > snapDelta)) {
      _shown = target;
      _ticker?.stop();
      return;
    }
    final t = _ticker ??= createTicker(_tick);
    if (!t.isActive) {
      _last = Duration.zero;
      t.start();
    }
  }

  void _tick(Duration elapsed) {
    final target = widget.value, shown = _shown;
    if (target == null || shown == null) {
      _ticker?.stop();
      return;
    }
    final dt = (elapsed - _last).inMicroseconds;
    _last = elapsed;
    final k = 1 - math.exp(-dt / widget.timeConstant.inMicroseconds);
    var next = shown + (target - shown) * k;
    if ((target - next).abs() <= widget.epsilon) {
      next = target;
      _ticker?.stop();
    }
    if (next != shown) setState(() => _shown = next);
  }

  @override
  void dispose() {
    _ticker?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _shown);
}
