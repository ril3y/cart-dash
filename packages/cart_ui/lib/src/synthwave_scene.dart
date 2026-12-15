import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import 'cached_paint.dart';
import 'theme_pack.dart';
import 'tokens.dart';

/// A striped sunset and a neon floor aligned with the cart. The grid's
/// crossbars travel towards the viewer while the landscape stays cached.
class SynthwaveScene extends StatefulWidget {
  const SynthwaveScene({
    super.key,
    this.frame = const SceneFrame(),
    this.wide = true,
    this.animate = true,
  });

  final SceneFrame frame;
  final bool wide;
  final bool animate;

  /// Scene pigments, including the ink used by the stage readouts.
  static const dayColors = (
    ink: Color(0xff1a0b2e),
    sky: [
      Color(0xffc2c5f4),
      Color(0xffe2cef3),
      Color(0xffffd4df),
      Color(0xffffe1c9)
    ],
    halo: [Color(0x80ffbba5), Color(0x48ff9ec2), Color(0x00ff9ec2)],
    sun: [Color(0xffffaac8), Color(0xffff8ea2), Color(0xffff876c)],
    mountain: Color(0xffcebde5),
    fold: Color(0xffaf90be),
    rim: Color(0xffc76198),
    floor: [Color(0xfff6d6e9), Color(0xffe3d3ef), Color(0xffd4c9ec)],
    grid: Color(0xffd0287f),
  );

  /// Night highlights are limited so light text can cross the sun and grid.
  static const nightColors = (
    ink: Color(0xfff8f0ff),
    sky: [
      Color(0xff0b0420),
      Color(0xff281040),
      Color(0xff80245e),
      Color(0xff993c59)
    ],
    halo: [Color(0x80ce3931), Color(0x48ff3978), Color(0x00ff3978)],
    sun: [Color(0xff8c6515), Color(0xffa45220), Color(0xffbf265c)],
    mountain: Color(0xff251334),
    fold: Color(0xff513156),
    rim: Color(0xff4f7483),
    floor: [Color(0xff682354), Color(0xff231030), Color(0xff10091e)],
    grid: Color(0xffbd3188),
  );

  @override
  State<SynthwaveScene> createState() => _SynthwaveSceneState();
}

class _SynthwaveSceneState extends State<SynthwaveScene> {
  final _tick = ValueNotifier<int>(0);
  late final AppLifecycleListener _life;
  Timer? _timer;
  bool _motionEnabled = false;

  @override
  void initState() {
    super.initState();
    _life = AppLifecycleListener(onStateChange: (_) => _sync());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _motionEnabled = !MediaQuery.disableAnimationsOf(context) &&
        TickerMode.valuesOf(context).enabled;
    _sync();
  }

  @override
  void didUpdateWidget(SynthwaveScene oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  void _sync() {
    final visible = switch (SchedulerBinding.instance.lifecycleState) {
      AppLifecycleState.hidden ||
      AppLifecycleState.paused ||
      AppLifecycleState.detached =>
        false,
      _ => true,
    };
    if (widget.animate && _motionEnabled && visible) {
      _timer ??= Timer.periodic(const Duration(milliseconds: 80),
          (_) => _tick.value = (_tick.value + 1) % 128);
    } else {
      _timer?.cancel();
      _timer = null;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _life.dispose();
    _tick.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      Stack(alignment: Alignment.topLeft, fit: StackFit.expand, children: [
        CachedPaint(
            painter:
                _Landscape(widget.frame, widget.wide, context.palette.isNight)),
        RepaintBoundary(
            child: CustomPaint(
                painter:
                    _Crossbars(widget.frame, _tick, context.palette.isNight))),
      ]);
}

// Work in design pixels for both the full stage and the picker thumbnail.
double _horizon(SceneFrame frame) =>
    (frame.ground * SceneFrame.designHeight - 240).clamp(1, 719).toDouble();

class _Landscape extends CustomPainter {
  _Landscape(this.frame, this.wide, this.night);
  final SceneFrame frame;
  final bool wide, night;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    const height = SceneFrame.designHeight;
    final scale = size.height / height;
    final w = size.width / scale;
    final x = w * frame.focusX;
    final h = _horizon(frame);
    canvas.save();
    canvas.scale(scale);
    canvas.clipRect(Rect.fromLTWH(0, 0, w, height));
    final colors =
        night ? SynthwaveScene.nightColors : SynthwaveScene.dayColors;
    final brush = Paint();
    canvas.drawRect(
        Rect.fromLTWH(0, 0, w, h),
        brush
          ..shader = ui.Gradient.linear(
              Offset.zero, Offset(0, h), colors.sky, const [0, .49, .82, 1]));
    brush.shader = null;
    if (night) {
      final stars = math.Random(82);
      for (var i = 0; i < w / 13; i++) {
        final star =
            Offset(stars.nextDouble() * w, stars.nextDouble() * h * .72);
        canvas.drawCircle(star, .5 + stars.nextDouble() * .8,
            brush..color = const Color(0x6694cde9));
      }
    }

    final radius = wide ? 120.0 : 106.0;
    final center = Offset(x, h - radius + 8);
    final disc = Rect.fromCircle(center: center, radius: radius);
    brush.color = Colors.white;
    canvas.drawCircle(
        center,
        radius * 2.5,
        brush
          ..shader = ui.Gradient.radial(
              center, radius * 2.5, colors.halo, const [0, .43, 1]));
    canvas.save();
    canvas.clipPath(Path()..addOval(disc));
    brush.shader = ui.Gradient.linear(
        disc.topCenter, disc.bottomCenter, colors.sun, const [0, .52, 1]);
    // The gaps show the underlying sky and halo.
    var top = disc.top;
    for (var stripe = 0; top < disc.bottom; stripe++) {
      final band = stripe == 0 ? radius : math.max(4.0, 13.0 - stripe);
      canvas.drawRect(Rect.fromLTWH(disc.left, top, disc.width, band), brush);
      top += band + 1 + stripe * 1.45;
    }
    canvas.restore();
    brush.shader = null;

    // Low polygonal foothills, with a saddle directly behind the cart.
    final ridge = Path();
    final folds = Path();
    for (var i = -1; i <= (w / 38).ceil(); i++) {
      final px = i * 38.0;
      final d = px - x;
      final relief = math.min(1.0, d.abs() / 245);
      final peak = h -
          3 -
          relief *
              (34 +
                  20 * math.sin(d / 91) +
                  15 * math.sin(d / 39) +
                  11 * math.cos(d / 14));
      if (i == -1) {
        ridge.moveTo(px, peak);
      } else {
        ridge.lineTo(px, peak);
      }
      folds.moveTo(px, peak);
      folds.lineTo(px + 24, h);
    }
    final base = Path.from(ridge)
      ..lineTo(w + 38, h + 1)
      ..lineTo(-38, h + 1)
      ..close();
    canvas.drawPath(base, brush..color = colors.mountain);
    brush.style = PaintingStyle.stroke;
    canvas.drawPath(
        folds,
        brush
          ..strokeWidth = 1
          ..color = colors.fold);
    canvas.drawPath(
        ridge,
        brush
          ..strokeWidth = 1.3
          ..color = colors.rim);
    brush.style = PaintingStyle.fill;
    brush.color = Colors.white;
    final floor = Rect.fromLTRB(0, h, w, height);
    canvas.drawRect(
        floor,
        brush
          ..shader = ui.Gradient.linear(floor.topCenter, floor.bottomCenter,
              colors.floor, const [0, .21, 1]));
    final rays = Path();
    const spacing = 155.0;
    const distantSpacing = spacing * .12;
    for (var i = -(x / distantSpacing).ceil();
        i <= ((w - x) / distantSpacing).ceil();
        i++) {
      rays.moveTo(x, h);
      rays.lineTo(x + i * spacing, height);
    }
    brush.style = PaintingStyle.stroke;
    for (final (width, color) in [
      (4.5, colors.grid.withValues(alpha: night ? .20 : .08)),
      (1.35, colors.grid.withValues(alpha: night ? 1 : .58))
    ]) {
      brush.strokeWidth = width;
      brush.shader = ui.Gradient.linear(floor.topCenter, floor.bottomCenter,
          [color.withAlpha(0), color, color], const [.12, .4, 1]);
      canvas.drawPath(rays, brush);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_Landscape old) =>
      frame != old.frame || wide != old.wide || night != old.night;
}

class _Crossbars extends CustomPainter {
  _Crossbars(this.frame, this.tick, this.night) : super(repaint: tick);
  final SceneFrame frame;
  final ValueNotifier<int> tick;
  final bool night;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final scale = size.height / SceneFrame.designHeight;
    final horizon = _horizon(frame) * scale;
    final depth = size.height - horizon;
    final color =
        night ? SynthwaveScene.nightColors.grid : SynthwaveScene.dayColors.grid;
    final phase = tick.value / 128;
    final pen = Paint();
    // Advance one world cell per cycle. At wrap, each visible bar takes
    // its neighbour's place; the most distant bar fades in at the horizon.
    for (var cell = 1; cell <= 22; cell++) {
      final z = cell - phase;
      final distance = 2.7 / z;
      if (distance > 1) continue;
      final y = horizon + depth * distance;
      final alpha = (distance * (22 - z).clamp(0, 1)).clamp(0.0, 1.0);
      final left = Offset(0, y), right = Offset(size.width, y);
      canvas.drawLine(
          left,
          right,
          pen
            ..strokeWidth = 5 * scale
            ..color = color.withValues(alpha: alpha * (night ? .23 : .08)));
      canvas.drawLine(
          left,
          right,
          pen
            ..strokeWidth = 1.6 * scale
            ..color = color.withValues(alpha: alpha * (night ? 1 : .58)));
    }
  }

  @override
  bool shouldRepaint(_Crossbars old) =>
      frame != old.frame || tick != old.tick || night != old.night;
}
