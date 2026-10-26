import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'tokens.dart';

/// A borderless soft panel (sheets and dialogs). Not for stats: stats are
/// plain text.
class CartPanel extends StatelessWidget {
  const CartPanel({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(20),
    this.color,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: color ?? context.palette.surface,
        borderRadius: BorderRadius.circular(CartMetrics.tileRadius),
      ),
      child: child,
    );
  }
}

/// The soft rounded tile for tappable things (home tiles, app tiles, list
/// rows that open something). Darkens while pressed; a faint top highlight
/// and a soft drop shadow in the light theme, flat at night.
class CartTile extends StatefulWidget {
  const CartTile({
    super.key,
    required this.child,
    this.onTap,
    this.padding = const EdgeInsets.all(18),
    this.selected = false,
    this.radius = CartMetrics.tileRadius,
    this.semanticLabel,
  });

  final Widget child;
  final VoidCallback? onTap;
  final EdgeInsetsGeometry padding;
  final bool selected;
  final double radius;
  final String? semanticLabel;

  @override
  State<CartTile> createState() => _CartTileState();
}

class _CartTileState extends State<CartTile> {
  bool _down = false;

  void _set(bool v) {
    if (_down != v) setState(() => _down = v);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final pressed = _down || widget.selected;
    return Semantics(
      button: widget.onTap != null,
      label: widget.semanticLabel,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        onTapDown: widget.onTap == null ? null : (_) => _set(true),
        onTapUp: (_) => _set(false),
        onTapCancel: () => _set(false),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 90),
          padding: widget.padding,
          decoration: BoxDecoration(
            color: pressed ? p.surfaceHigh : p.surface,
            borderRadius: BorderRadius.circular(widget.radius),
            boxShadow: p.isNight
                ? null
                : [
                    BoxShadow(
                        color: p.shadow.withValues(alpha: .06),
                        blurRadius: 6,
                        offset: const Offset(0, 2)),
                  ],
            border: p.isNight
                ? null
                : Border(
                    top: BorderSide(
                        color: Colors.white.withValues(alpha: .7), width: 1)),
          ),
          child: widget.child,
        ),
      ),
    );
  }
}

/// A value with its unit, tabular figures. [stale] greys it out (last
/// known value kept on screen); a null [value] shows an em dash.
class ValueText extends StatelessWidget {
  const ValueText(
    this.value, {
    super.key,
    this.unit,
    this.style,
    this.unitStyle,
    this.stale = false,
    this.color,
    this.gap = ' ',
  });

  final String? value;
  final String? unit;
  final TextStyle? style;
  final TextStyle? unitStyle;
  final bool stale;
  final Color? color;

  /// Between the value and the unit ('' for "75%").
  final String gap;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final base = style ?? context.type.numberM;
    final c = stale ? p.textFaint : (color ?? base.color);
    final u = (unitStyle ?? context.type.unit)
        .copyWith(color: stale ? p.textFaint : null);
    return Text.rich(
      TextSpan(children: [
        TextSpan(text: value ?? '—', style: base.copyWith(color: c)),
        if (unit != null && value != null) ...[
          if (gap.isNotEmpty) TextSpan(text: gap, style: u),
          TextSpan(text: unit, style: u),
        ],
      ]),
      maxLines: 1,
      softWrap: false,
    );
  }
}

enum ChipTone { neutral, accent, charge, warn, fault }

Color toneColor(CartPalette p, ChipTone t) => switch (t) {
      ChipTone.neutral => p.textDim,
      ChipTone.accent => p.accent,
      ChipTone.charge => p.charge,
      ChipTone.warn => p.warn,
      ChipTone.fault => p.fault,
    };

/// The circled gear letter (R / N / F), as on the Atlas dash.
class GearCircle extends StatelessWidget {
  const GearCircle(
      {super.key, required this.gear, this.stale = false, this.size = 58});
  final String? gear;
  final bool stale;
  final double size;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final c = stale ? p.textFaint : p.text;
    return Semantics(
      label: 'Gear ${gear ?? 'unknown'}',
      child: Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(color: c, width: 2.5),
        ),
        child: Text(gear ?? '—',
            style: context.type.title
                .copyWith(color: c, fontWeight: FontWeight.w800, height: 1)),
      ),
    );
  }
}

/// Status-bar battery: an outline with a fill at [level] (0..100, null =
/// unknown) and a bolt while [charging]. No number: the SOC is on the arch.
class BatteryGlyph extends StatelessWidget {
  const BatteryGlyph(
      {super.key, required this.level, this.charging = false, this.color});
  final double? level;
  final bool charging;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Semantics(
      label: level == null ? 'Battery' : 'Battery ${level!.round()} percent',
      child: CustomPaint(
        size: const Size(46, 22),
        painter: _BatteryPainter(
            level: level,
            ink: color ?? p.text,
            fill: charging ? p.charge : (color ?? p.text),
            bolt: charging ? p.background : null),
      ),
    );
  }
}

class _BatteryPainter extends CustomPainter {
  _BatteryPainter(
      {required this.level, required this.ink, required this.fill, this.bolt});
  final double? level;
  final Color ink, fill;
  final Color? bolt;

  @override
  void paint(Canvas canvas, Size size) {
    final body = Rect.fromLTWH(1, 1, size.width - 7, size.height - 2);
    canvas.drawRRect(
        RRect.fromRectAndRadius(body, const Radius.circular(5)),
        Paint()
          ..color = ink
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2);
    canvas.drawRRect(
        RRect.fromRectAndRadius(
            Rect.fromLTWH(body.right + 1.5, size.height / 2 - 4, 3.5, 8),
            const Radius.circular(1.5)),
        Paint()..color = ink);
    final l = level;
    if (l != null) {
      final inner = body.deflate(3.5);
      final w = inner.width * (l.clamp(0, 100) / 100);
      canvas.drawRRect(
          RRect.fromRectAndRadius(
              Rect.fromLTWH(inner.left, inner.top, w, inner.height),
              const Radius.circular(2)),
          Paint()..color = fill);
    }
    final b = bolt;
    if (b != null) {
      final c = body.center;
      final path = Path()
        ..moveTo(c.dx + 2, c.dy - 7)
        ..lineTo(c.dx - 4, c.dy + 1)
        ..lineTo(c.dx, c.dy + 1)
        ..lineTo(c.dx - 2, c.dy + 7)
        ..lineTo(c.dx + 4, c.dy - 1)
        ..lineTo(c.dx, c.dy - 1)
        ..close();
      canvas.drawPath(path, Paint()..color = b);
    }
  }

  @override
  bool shouldRepaint(_BatteryPainter o) =>
      o.level != level || o.ink != ink || o.fill != fill || o.bolt != bolt;
}

/// Page indicator dots under paged home tiles.
class PageDots extends StatelessWidget {
  const PageDots({super.key, required this.count, required this.index});
  final int count;
  final int index;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      for (var i = 0; i < count; i++)
        AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          margin: const EdgeInsets.symmetric(horizontal: 5),
          width: 9,
          height: 9,
          decoration: BoxDecoration(
            color: i == index ? p.text : p.textFaint.withValues(alpha: .5),
            shape: BoxShape.circle,
          ),
        ),
    ]);
  }
}

/// The low-beam telltale (a lamp "D" with beams to its left), as on a car
/// cluster. Material has no headlamp symbol.
class HeadlampIcon extends StatelessWidget {
  const HeadlampIcon({super.key, this.size = 32, this.color, this.label});
  final double size;
  final Color? color;
  final String? label;

  @override
  Widget build(BuildContext context) => Semantics(
        label: label,
        child: CustomPaint(
          size: Size(size * 1.2, size),
          painter: _HeadlampPainter(color ?? context.palette.text),
        ),
      );
}

class _HeadlampPainter extends CustomPainter {
  _HeadlampPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final h = size.height, w = size.width;
    final pen = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = h * .085
      ..strokeCap = StrokeCap.round;
    // The lamp: flat face on the left, round back on the right.
    final top = h * .18, bottom = h * .82, left = w * .48;
    final lamp = Path()
      ..moveTo(left, top)
      ..lineTo(left + h * .12, top)
      ..arcToPoint(Offset(left + h * .12, bottom),
          radius: Radius.circular((bottom - top) / 2))
      ..lineTo(left, bottom)
      ..close();
    canvas.drawPath(lamp, pen);
    // Low beams, angled down.
    for (final y in [.3, .5, .7]) {
      canvas.drawLine(
          Offset(w * .06, h * y + h * .06), Offset(w * .36, h * y), pen);
    }
  }

  @override
  bool shouldRepaint(_HeadlampPainter o) => o.color != color;
}

/// The brake telltale: a "!" in a circle between two arcs, as on a car
/// cluster (the generic brake symbol, not the "P" parking one). Material
/// has no brake symbol.
class BrakeIcon extends StatelessWidget {
  const BrakeIcon({super.key, this.size = 32, this.color, this.label});
  final double size;
  final Color? color;
  final String? label;

  @override
  Widget build(BuildContext context) => Semantics(
        label: label,
        child: CustomPaint(
          size: Size(size * 1.3, size),
          painter: _BrakePainter(color ?? context.palette.text),
        ),
      );
}

class _BrakePainter extends CustomPainter {
  _BrakePainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final h = size.height, w = size.width;
    final c = Offset(w / 2, h / 2);
    final pen = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = h * .085
      ..strokeCap = StrokeCap.round;
    canvas.drawCircle(c, h * .3, pen);
    // The arcs either side, about 100 degrees each.
    final outer = Rect.fromCircle(center: c, radius: h * .45);
    const sweep = 1.75;
    canvas.drawArc(outer, math.pi - sweep / 2, sweep, false, pen);
    canvas.drawArc(outer, -sweep / 2, sweep, false, pen);
    // The "!".
    canvas.drawLine(Offset(c.dx, h * .3), Offset(c.dx, h * .54), pen);
    canvas.drawCircle(Offset(c.dx, h * .67), h * .05, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_BrakePainter o) => o.color != color;
}

/// The standard parking-brake telltale: a "P" in a circle with an arc
/// either side.
class ParkingBrakeIcon extends StatelessWidget {
  const ParkingBrakeIcon({super.key, this.size = 32, this.color, this.label});
  final double size;
  final Color? color;
  final String? label;

  @override
  Widget build(BuildContext context) => Semantics(
        label: label,
        child: CustomPaint(
          size: Size(size * 1.3, size),
          painter: _ParkingBrakePainter(color ?? context.palette.text),
        ),
      );
}

class _ParkingBrakePainter extends CustomPainter {
  _ParkingBrakePainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final h = size.height, w = size.width;
    final c = Offset(w / 2, h / 2);
    final pen = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = h * .085
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawCircle(c, h * .3, pen);
    final outer = Rect.fromCircle(center: c, radius: h * .45);
    const sweep = 1.75;
    canvas.drawArc(outer, math.pi - sweep / 2, sweep, false, pen);
    canvas.drawArc(outer, -sweep / 2, sweep, false, pen);
    // The "P": a stem and a bowl on its upper half.
    final left = c.dx - h * .09, top = h * .34, bottom = h * .66;
    final mid = h * .51, bowl = h * .085;
    canvas.drawPath(
        Path()
          ..moveTo(left, bottom)
          ..lineTo(left, top)
          ..lineTo(c.dx + h * .02, top)
          ..arcToPoint(Offset(c.dx + h * .02, mid),
              radius: Radius.circular(bowl))
          ..lineTo(left, mid),
        pen..strokeWidth = h * .07);
  }

  @override
  bool shouldRepaint(_ParkingBrakePainter o) => o.color != color;
}
