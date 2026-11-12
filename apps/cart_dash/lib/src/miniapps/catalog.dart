import 'dart:io';
import 'dart:math' as math;

import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';
import 'package:rfw/rfw.dart';

/// Library name mini-app `.rfwtxt` sources import as `import cartdash;`.
const LibraryName kCartDashLibrary = LibraryName(['cartdash']);

/// Library name for RFW's built-in core widgets (`import core.widgets;`).
const LibraryName kCoreLibrary = LibraryName(['core', 'widgets']);

/// Maps a manifest Material-icon name to a real [IconData]. Mini-apps cannot
/// reach arbitrary icons; only the curated set resolves, everything else
/// falls back to [Icons.extension].
IconData miniAppIcon(String name) => switch (name) {
      'widgets' => Icons.widgets_rounded,
      'dashboard' => Icons.dashboard_rounded,
      'bolt' => Icons.bolt_rounded,
      'battery_5_bar' => Icons.battery_5_bar_rounded,
      'speed' => Icons.speed_rounded,
      'thermostat' => Icons.thermostat_rounded,
      'ev_station' => Icons.ev_station_rounded,
      'route' => Icons.route_rounded,
      'insights' => Icons.insights_rounded,
      'tune' => Icons.tune_rounded,
      'map' => Icons.map_rounded,
      _ => Icons.extension_rounded,
    };

/// The host widget catalog mini-apps render against. Small but real: a
/// Tesla-style tile/panel, a labeled stat, an arc gauge, a bar gauge, styled
/// text (`Label`), a bundled image (`Picture`), and vertical/horizontal stacks. RFW cannot define
/// new widgets, so the gauges are host [CustomPaint]s here.
///
/// All styling comes from [CartTheme] via the live [BuildContext], so mini-app
/// tiles match the dash. [assetFolder] is the mini-app's own folder on disk;
/// the `Picture` widget resolves its `source` against it (and never outside it).
LocalWidgetLibrary cartDashWidgets({required String assetFolder}) {
  return LocalWidgetLibrary(<String, LocalWidgetBuilder>{
    'Tile': (context, source) {
      final onTap = source.voidHandler(['onTap']);
      final pad = (source.v<double>(['padding'])) ?? 18;
      return CartTile(
        onTap: onTap,
        padding: EdgeInsets.all(pad),
        child: source.child(['child']),
      );
    },
    'Panel': (context, source) {
      final pad = (source.v<double>(['padding'])) ?? 20;
      // A borderless soft panel (cart_ui's CartPanel was removed as unused).
      return Container(
        padding: EdgeInsets.all(pad),
        decoration: BoxDecoration(
          color: context.palette.surface,
          borderRadius: BorderRadius.circular(CartMetrics.tileRadius),
        ),
        child: source.child(['child']),
      );
    },
    'Stat': (context, source) {
      final stale = source.v<bool>(['stale']) ?? false;
      final label = source.v<String>(['label']) ?? '';
      final value = source.v<String>(['value']);
      final p = context.palette;
      final t = context.type;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label.toUpperCase(),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: t.caption.copyWith(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.4,
                  color: p.textDim)),
          const SizedBox(height: 4),
          ValueText(value, style: t.numberL, stale: stale),
        ],
      );
    },
    // Named Label/Picture (not Text/Image) so they never collide with the
    // same-named widgets in core.widgets, which a mini-app also imports.
    'Label': (context, source) {
      final text = source.v<String>(['text']) ?? '';
      final t = context.type;
      final style = switch (source.v<String>(['style'])) {
        'title' => t.title,
        'body' => t.body,
        'small' => t.small,
        'caption' => t.caption,
        'numberXL' => t.numberXL,
        'numberL' => t.numberL,
        'numberM' => t.numberM,
        'speed' => t.speed,
        _ => t.body,
      };
      final color = _tone(context.palette, source.v<String>(['tone']));
      final align = switch (source.v<String>(['align'])) {
        'center' => TextAlign.center,
        'right' => TextAlign.right,
        _ => TextAlign.left,
      };
      return Text(text,
          textAlign: align,
          style: color == null ? style : style.copyWith(color: color));
    },
    'Picture': (context, source) {
      final src = source.v<String>(['source']) ?? '';
      final width = source.v<double>(['width']);
      final height = source.v<double>(['height']);
      final file = _resolveAsset(assetFolder, src);
      if (file == null) {
        return SizedBox(width: width, height: height);
      }
      return Image.file(file,
          width: width,
          height: height,
          fit: BoxFit.contain,
          errorBuilder: (_, __, ___) => SizedBox(width: width, height: height));
    },
    'Gauge': (context, source) {
      return _ArcGauge(
        value: source.v<double>(['value']),
        min: source.v<double>(['min']) ?? 0,
        max: source.v<double>(['max']) ?? 100,
        label: source.v<String>(['label']),
        unit: source.v<String>(['unit']),
        stale: source.v<bool>(['stale']) ?? false,
      );
    },
    'Bar': (context, source) {
      return _BarGauge(
        value: source.v<double>(['value']),
        min: source.v<double>(['min']) ?? 0,
        max: source.v<double>(['max']) ?? 100,
        stale: source.v<bool>(['stale']) ?? false,
      );
    },
    'VStack': (context, source) {
      return _stack(Axis.vertical, context, source);
    },
    'HStack': (context, source) {
      return _stack(Axis.horizontal, context, source);
    },
  });
}

Widget _stack(Axis axis, BuildContext context, DataSource source) {
  final children = source.childList(['children']);
  final spacing = source.v<double>(['spacing']) ?? 0;
  final cross = switch (source.v<String>(['cross'])) {
    'start' => CrossAxisAlignment.start,
    'end' => CrossAxisAlignment.end,
    'stretch' => CrossAxisAlignment.stretch,
    _ => CrossAxisAlignment.center,
  };
  final main = switch (source.v<String>(['main'])) {
    'start' => MainAxisAlignment.start,
    'end' => MainAxisAlignment.end,
    'spaceBetween' => MainAxisAlignment.spaceBetween,
    'spaceAround' => MainAxisAlignment.spaceAround,
    _ => MainAxisAlignment.center,
  };
  final spaced = <Widget>[
    for (var i = 0; i < children.length; i++) ...[
      if (i > 0 && spacing > 0)
        SizedBox(
            width: axis == Axis.horizontal ? spacing : 0,
            height: axis == Axis.vertical ? spacing : 0),
      children[i],
    ],
  ];
  // Vertical stacks stay min-height so they fit in a scroll view; horizontal
  // stacks fill the available width so main-axis alignment (spaceBetween,
  // spaceAround) works as authored.
  return axis == Axis.vertical
      ? Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: main,
          crossAxisAlignment: cross,
          children: spaced)
      : Row(
          mainAxisSize: MainAxisSize.max,
          mainAxisAlignment: main,
          crossAxisAlignment: cross,
          children: spaced);
}

Color? _tone(CartPalette p, String? tone) => switch (tone) {
      'dim' => p.textDim,
      'faint' => p.textFaint,
      'accent' => p.accent,
      'charge' => p.charge,
      'warn' => p.warn,
      'fault' => p.fault,
      'text' => p.text,
      _ => null,
    };

/// Resolves [source] (a bare or relative filename) against the mini-app's own
/// [folder] and refuses anything that escapes it (no absolute paths, no `..`).
File? _resolveAsset(String folder, String source) {
  if (source.isEmpty || source.startsWith('/') || source.contains('..')) {
    return null;
  }
  return File('$folder/$source');
}

/// A 270° arc gauge: track, value sweep, and a centered value/label. Host
/// widget because RFW cannot paint.
class _ArcGauge extends StatelessWidget {
  const _ArcGauge({
    required this.value,
    required this.min,
    required this.max,
    required this.label,
    required this.unit,
    required this.stale,
  });

  final double? value;
  final double min;
  final double max;
  final String? label;
  final String? unit;
  final bool stale;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final span = max - min;
    final frac = (value == null || span <= 0)
        ? null
        : ((value! - min) / span).clamp(0.0, 1.0);
    final arcColor = stale ? p.textFaint : p.accent;
    final dial = SizedBox(
      width: 150,
      height: 150,
      child: CustomPaint(
        painter: _ArcPainter(frac: frac, track: p.line, arc: arcColor),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                value == null
                    ? '—'
                    : value!.toStringAsFixed(unit == '%' ? 0 : 1),
                style: t.numberL.copyWith(color: stale ? p.textFaint : p.text),
              ),
              if (unit != null)
                Text(unit!, style: t.caption.copyWith(color: p.textDim)),
            ],
          ),
        ),
      ),
    );
    if (label == null) return dial;
    return Column(mainAxisSize: MainAxisSize.min, children: [
      dial,
      Text(label!,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: t.caption.copyWith(color: p.textDim)),
    ]);
  }
}

class _ArcPainter extends CustomPainter {
  _ArcPainter({required this.frac, required this.track, required this.arc});
  final double? frac;
  final Color track;
  final Color arc;

  static const double _start = math.pi * 0.75; // 135°
  static const double _sweep = math.pi * 1.5; // 270°

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    const stroke = 12.0;
    final arcRect = rect.deflate(stroke / 2 + 2);
    final base = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round
      ..color = track;
    canvas.drawArc(arcRect, _start, _sweep, false, base);
    if (frac != null && frac! > 0) {
      final value = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..strokeCap = StrokeCap.round
        ..color = arc;
      canvas.drawArc(arcRect, _start, _sweep * frac!, false, value);
    }
  }

  @override
  bool shouldRepaint(_ArcPainter old) =>
      old.frac != frac || old.track != track || old.arc != arc;
}

/// A simple horizontal bar gauge.
class _BarGauge extends StatelessWidget {
  const _BarGauge({
    required this.value,
    required this.min,
    required this.max,
    required this.stale,
  });

  final double? value;
  final double min;
  final double max;
  final bool stale;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final span = max - min;
    final frac = (value == null || span <= 0)
        ? 0.0
        : ((value! - min) / span).clamp(0.0, 1.0);
    return SizedBox(
      height: 14,
      child: LayoutBuilder(builder: (context, c) {
        return Stack(children: [
          Container(
            decoration: BoxDecoration(
                color: p.line, borderRadius: BorderRadius.circular(7)),
          ),
          FractionallySizedBox(
            widthFactor: frac,
            child: Container(
              decoration: BoxDecoration(
                  color: stale ? p.textFaint : p.accent,
                  borderRadius: BorderRadius.circular(7)),
            ),
          ),
        ]);
      }),
    );
  }
}
