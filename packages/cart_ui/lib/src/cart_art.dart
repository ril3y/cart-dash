import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'tokens.dart';

/// Lays out art of a known aspect ratio, contained and centred, and hands
/// the builder the box size so overlays can be placed by fractions of the
/// image (same coordinates as the per-cart config).
class CartArtFrame extends StatelessWidget {
  const CartArtFrame({super.key, required this.aspect, required this.builder});

  /// width / height of the art.
  final double aspect;
  final Widget Function(BuildContext context, Size box) builder;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: AspectRatio(
        aspectRatio: aspect,
        child:
            LayoutBuilder(builder: (context, c) => builder(context, c.biggest)),
      ),
    );
  }
}

/// A cart render with live recolour.
///
/// [mask] is a PNG of the same size whose alpha marks the body paint. The
/// masked region is multiplied by [tint] in a separate layer, so the
/// render's shading survives (white base x colour = shaded colour). White
/// (the default) leaves the render untouched. When [image] fails to load,
/// [fallback] is shown instead (e.g. a [CartSilhouette]).
class RecolorableImage extends StatefulWidget {
  const RecolorableImage({
    super.key,
    required this.image,
    this.mask,
    this.tint = const Color(0xFFFFFFFF),
    this.fallback,
  });

  final ImageProvider image;
  final ImageProvider? mask;
  final Color tint;
  final Widget? fallback;

  @override
  State<RecolorableImage> createState() => _RecolorableImageState();
}

class _RecolorableImageState extends State<RecolorableImage> {
  ui.Image? _base;
  ui.Image? _mask;
  bool _failed = false;
  ImageStream? _baseStream, _maskStream;
  ImageStreamListener? _baseL, _maskL;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _resolve();
  }

  @override
  void didUpdateWidget(RecolorableImage old) {
    super.didUpdateWidget(old);
    if (old.image != widget.image || old.mask != widget.mask) _resolve();
  }

  void _resolve() {
    final cfg = createLocalImageConfiguration(context);
    final bs = widget.image.resolve(cfg);
    if (bs.key != _baseStream?.key) {
      _unlisten(_baseStream, _baseL);
      _baseStream = bs;
      _baseL = ImageStreamListener(
        (info, _) {
          if (mounted) setState(() => _base = info.image);
        },
        onError: (_, __) {
          if (mounted) setState(() => _failed = true);
        },
      );
      bs.addListener(_baseL!);
    }
    final m = widget.mask;
    if (m == null) {
      _unlisten(_maskStream, _maskL);
      _maskStream = null;
      _mask = null;
      return;
    }
    final ms = m.resolve(cfg);
    if (ms.key != _maskStream?.key) {
      _unlisten(_maskStream, _maskL);
      _maskStream = ms;
      _maskL = ImageStreamListener(
        (info, _) {
          if (mounted) setState(() => _mask = info.image);
        },
        // A missing mask only disables recolour.
        onError: (_, __) {},
      );
      ms.addListener(_maskL!);
    }
  }

  void _unlisten(ImageStream? s, ImageStreamListener? l) {
    if (s != null && l != null) s.removeListener(l);
  }

  @override
  void dispose() {
    _unlisten(_baseStream, _baseL);
    _unlisten(_maskStream, _maskL);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) return widget.fallback ?? const SizedBox.expand();
    final base = _base;
    if (base == null) return const SizedBox.expand();
    return CustomPaint(
      size: Size.infinite,
      painter: _TintPainter(base, _mask, widget.tint),
    );
  }
}

class _TintPainter extends CustomPainter {
  _TintPainter(this.base, this.mask, this.tint);
  final ui.Image base;
  final ui.Image? mask;
  final Color tint;

  static bool isIdentity(Color c) => c.toARGB32() == 0xFFFFFFFF;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    paintImage(
        canvas: canvas,
        rect: rect,
        image: base,
        fit: BoxFit.fill,
        filterQuality: FilterQuality.medium);
    final m = mask;
    if (m == null || isIdentity(tint)) return;
    canvas.saveLayer(rect, Paint()..blendMode = BlendMode.multiply);
    paintImage(
        canvas: canvas,
        rect: rect,
        image: m,
        fit: BoxFit.fill,
        filterQuality: FilterQuality.medium,
        colorFilter: ColorFilter.mode(tint, BlendMode.srcIn));
    canvas.restore();
  }

  @override
  bool shouldRepaint(_TintPainter o) =>
      o.base != base || o.mask != mask || o.tint != tint;
}

/// Headlight glow + soft beams, drawn over the hero when the lights are on.
/// [lamps] and [beams] (one end point per lamp, so the beams run parallel)
/// are fractions of the art box; [beamTo] is the older single shared end
/// point, used when [beams] is not given.
class HeadlightGlow extends StatelessWidget {
  const HeadlightGlow({
    super.key,
    required this.on,
    required this.lamps,
    this.beams,
    this.beamTo,
    this.color = const Color(0xFFFFF1C9),
  });

  final bool on;
  final List<Offset> lamps;
  final List<Offset>? beams;
  final Offset? beamTo;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: AnimatedOpacity(
        opacity: on ? 1 : 0,
        duration: const Duration(milliseconds: 350),
        child: CustomPaint(
          size: Size.infinite,
          painter: _GlowPainter(
              lamps,
              [
                for (var i = 0; i < lamps.length; i++)
                  (beams != null && i < beams!.length) ? beams![i] : beamTo,
              ],
              color),
        ),
      ),
    );
  }
}

class _GlowPainter extends CustomPainter {
  _GlowPainter(this.lamps, this.beams, this.color);
  final List<Offset> lamps;
  final List<Offset?> beams;
  final Color color;

  /// Blur of the beam cone, as a fraction of the box's short side.
  static const double beamBlur = .045;

  @override
  void paint(Canvas canvas, Size size) {
    Offset at(Offset f) => Offset(f.dx * size.width, f.dy * size.height);
    final r = size.shortestSide * .10;
    for (var i = 0; i < lamps.length; i++) {
      final c = at(lamps[i]);
      final b = beams[i];
      if (b != null) {
        final t = at(b);
        final dir = t - c;
        final len = dir.distance;
        if (len > 0) {
          final n = Offset(-dir.dy, dir.dx) / len;
          final spread = len * .30;
          // A cone that starts at the lens width and widens; blurred, with
          // a radial falloff from the lamp, so it reads as light on the
          // ground rather than a wedge.
          final lens = r * .35;
          final path = Path()
            ..moveTo(c.dx + n.dx * lens, c.dy + n.dy * lens)
            ..lineTo(t.dx + n.dx * spread, t.dy + n.dy * spread)
            ..quadraticBezierTo(t.dx + dir.dx * .12, t.dy + dir.dy * .12,
                t.dx - n.dx * spread, t.dy - n.dy * spread)
            ..lineTo(c.dx - n.dx * lens, c.dy - n.dy * lens)
            ..close();
          canvas.drawPath(
              path,
              Paint()
                ..shader = ui.Gradient.radial(c, len * 1.1, [
                  color.withValues(alpha: .26),
                  color.withValues(alpha: .10),
                  color.withValues(alpha: 0),
                ], [
                  0,
                  .45,
                  1
                ])
                ..maskFilter = MaskFilter.blur(
                    BlurStyle.normal, size.shortestSide * beamBlur)
                ..blendMode = BlendMode.plus);
        }
      }
      canvas.drawCircle(
          c,
          r,
          Paint()
            ..shader = ui.Gradient.radial(c, r, [
              color.withValues(alpha: .70),
              color.withValues(alpha: .22),
              color.withValues(alpha: 0),
            ], [
              0,
              .22,
              1
            ])
            ..blendMode = BlendMode.plus);
    }
  }

  @override
  bool shouldRepaint(_GlowPainter o) =>
      !listEquals(o.lamps, lamps) ||
      !listEquals(o.beams, beams) ||
      o.color != color;
}

/// Soft coloured glow along the bottom of the art (charging = green,
/// fault = red).
class UnderGlow extends StatelessWidget {
  const UnderGlow({super.key, required this.color, required this.on});
  final Color color;
  final bool on;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: AnimatedOpacity(
        opacity: on ? 1 : 0,
        duration: const Duration(milliseconds: 400),
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: RadialGradient(
              center: const Alignment(0, 1.05),
              radius: .9,
              colors: [
                color.withValues(alpha: .45),
                color.withValues(alpha: 0)
              ],
            ),
          ),
          child: const SizedBox.expand(),
        ),
      ),
    );
  }
}

/// Vector stand-in for the cart render: a side view (6 seats in 3 rows,
/// roof on posts, lifted knobby tyres). Used when no render is bundled.
class CartSilhouette extends StatelessWidget {
  const CartSilhouette({super.key, this.body = const Color(0xFFF4F5F7)});
  final Color body;

  /// width / height of the drawing.
  static const double aspect = 640 / 438;

  @override
  Widget build(BuildContext context) => CustomPaint(
        size: Size.infinite,
        painter: _SilhouettePainter(body, context.palette),
      );
}

class _SilhouettePainter extends CustomPainter {
  _SilhouettePainter(this.body, this.p);
  final Color body;
  final CartPalette p;

  @override
  void paint(Canvas canvas, Size s) {
    double x(double f) => f * s.width;
    double y(double f) => f * s.height;
    final dark = Paint()..color = const Color(0xFF2A2D31);
    final black = Paint()..color = const Color(0xFF0B0C0D);
    final paint = Paint()..color = body;
    final post = Paint()
      ..color = const Color(0xFF1A1C1F)
      ..strokeWidth = math.max(3, s.width * .008)
      ..strokeCap = StrokeCap.round;

    // Roof and posts.
    canvas.drawRRect(
        RRect.fromLTRBR(
            x(.14), y(.12), x(.92), y(.17), Radius.circular(x(.01))),
        Paint()..color = const Color(0xFFF4F5F7)); // white roof
    for (final f in [.22, .48, .70, .88]) {
      canvas.drawLine(Offset(x(f), y(.17)), Offset(x(f - .02), y(.55)), post);
    }
    // Floor / chassis.
    canvas.drawRRect(
        RRect.fromLTRBR(
            x(.08), y(.62), x(.94), y(.70), Radius.circular(x(.01))),
        dark);
    // Body: cowl at the front, side boxes under the benches.
    final cowl = Path()
      ..moveTo(x(.05), y(.66))
      ..quadraticBezierTo(x(.05), y(.45), x(.20), y(.44))
      ..lineTo(x(.27), y(.47))
      ..lineTo(x(.27), y(.66))
      ..close();
    canvas.drawPath(cowl, paint);
    canvas.drawRRect(
        RRect.fromLTRBR(
            x(.36), y(.50), x(.62), y(.64), Radius.circular(x(.01))),
        paint);
    canvas.drawRRect(
        RRect.fromLTRBR(
            x(.64), y(.50), x(.92), y(.64), Radius.circular(x(.01))),
        paint);
    // Seats: front, middle, rear-facing.
    for (final (l, r) in [(.36, .50), (.56, .70), (.76, .90)]) {
      canvas.drawRRect(
          RRect.fromLTRBR(x(l), y(.44), x(r), y(.50), Radius.circular(x(.01))),
          black);
      canvas.drawRRect(
          RRect.fromLTRBR(
              x(r - .03), y(.30), x(r), y(.46), Radius.circular(x(.01))),
          black);
    }
    // Wheels.
    for (final c in [.18, .80]) {
      final o = Offset(x(c), y(.74));
      canvas.drawCircle(o, s.height * .14, black);
      canvas.drawCircle(o, s.height * .07, dark);
    }
  }

  @override
  bool shouldRepaint(_SilhouettePainter o) => o.body != body || o.p != p;
}
