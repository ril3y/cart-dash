import 'dart:async';

import 'package:cart_core/cart_core.dart' show Keys;
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../bus_model.dart';
import '../dash_controller.dart';
import '../display/idle_dim.dart';
import '../display/screen_brightness.dart';
import '../time/wall_clock.dart';

/// Burn-in protection over the whole shell (Settings › Display › Dim when
/// idle): parked and untouched, the screen fades (1 s) to a dark overlay
/// and, on Android, a lower backlight; the shell underneath creeps a few
/// pixels every [kShiftEvery]. Later it becomes a minimal saver: SOC (with
/// a slow charge sheen while charging) and a small clock, drifting over a
/// black screen. The touch that wakes it is swallowed, so it never presses
/// the control under the finger. See [IdleDim] for what else wakes it.
class DimLayer extends StatefulWidget {
  const DimLayer({super.key, required this.child, this.screen});

  final Widget child;

  /// The backlight; default [ScreenBrightness.platform] (no-op off Android).
  final ScreenBrightness? screen;

  @override
  State<DimLayer> createState() => DimLayerState();
}

class DimLayerState extends State<DimLayer> with WidgetsBindingObserver {
  late final IdleDim idle;
  Timer? _tick;
  int _step = 0;
  bool _started = false;

  @override
  void initState() {
    super.initState();
    idle = IdleDim(
      settings: DashScope.read(context).settings,
      screen: widget.screen ?? ScreenBrightness.platform(),
    )..addListener(_stateChanged);
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Re-attach after a source switch (a new BusModel).
    idle.attach(context.dash.bus);
    if (!_started) {
      _started = true;
      idle.start();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        idle.start();
      case AppLifecycleState.paused || AppLifecycleState.hidden:
        idle.stop();
      default:
    }
  }

  void _stateChanged() {
    if (idle.awake) {
      _tick?.cancel();
      _tick = null;
    } else {
      _tick ??= Timer.periodic(kShiftEvery, (_) => setState(() => _step++));
    }
    setState(() {});
  }

  @override
  void dispose() {
    _tick?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    idle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = idle.state;
    final awake = state == DimState.awake;
    final shift = awake ? Offset.zero : pixelShift(_step);
    return Listener(
      // Every touch restarts the idle wait (and wakes a dimmed screen).
      onPointerDown: (_) => idle.touch(),
      child: ColoredBox(
        color: Colors.black,
        child: Stack(fit: StackFit.expand, children: [
          ClipRect(
            child: Transform.translate(
              offset: shift,
              // Under the saver's black the shell's animations (the stage's
              // charge surge) would only burn frames: pause them.
              child: TickerMode(
                  enabled: state != DimState.saver, child: widget.child),
            ),
          ),
          // Swallows the waking touch: while dimmed this opaque layer is
          // the only hit target, so the pane below never sees the press
          // (nor its move/up, which follow the down's hit path).
          IgnorePointer(
            ignoring: awake,
            child: Listener(
              key: const Key('dim.shield'),
              behavior: HitTestBehavior.opaque,
              child: AnimatedOpacity(
                key: const Key('dim.overlay'),
                opacity: idle.overlayOpacity,
                duration: awake
                    ? const Duration(milliseconds: 120)
                    : const Duration(seconds: 1),
                curve: Curves.easeInOut,
                child: const ColoredBox(color: Colors.black),
              ),
            ),
          ),
          if (state == DimState.saver)
            IgnorePointer(child: _Saver(step: _step)),
        ]),
      ),
    );
  }
}

/// The saver: SOC and a small clock, dim grey on black, drifting.
class _Saver extends StatelessWidget {
  const _Saver({required this.step});
  final int step;

  static const Size block = Size(300, 170);
  static const double margin = 40;

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    return LayoutBuilder(builder: (context, box) {
      final free = Size(box.maxWidth - block.width - 2 * margin,
          box.maxHeight - block.height - 2 * margin);
      final d = saverDrift(step, free);
      return Stack(children: [
        Positioned(
          left: (box.maxWidth - block.width) / 2 + d.dx,
          top: (box.maxHeight - block.height) / 2 + d.dy,
          width: block.width,
          height: block.height,
          child: TweenAnimationBuilder<double>(
            key: const Key('dim.saver'),
            tween: Tween(begin: 0, end: 1),
            duration: const Duration(seconds: 1),
            builder: (context, o, child) => Opacity(opacity: o, child: child),
            child: ListenableBuilder(
              listenable: dash.bus,
              builder: (context, _) => _SaverBlock(
                  bus: dash.bus, time: displayClock.time(dash.now())),
            ),
          ),
        ),
      ]);
    });
  }
}

class _SaverBlock extends StatelessWidget {
  const _SaverBlock({required this.bus, required this.time});
  final BusModel bus;
  final String time;

  // Dim on purpose: the backlight is already down (Android), and nothing
  // bright should sit still for hours.
  static const _ink = Color(0xFF7A7A7A);
  static const _faint = Color(0xFF4A4A4A);

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final soc = bus.displaySoc;
    final charging = bus.flag(Keys.chargerCharging) ?? false;
    final charge = p.charge.withValues(alpha: .75);
    TextStyle t(double size, FontWeight w, Color c) => TextStyle(
        fontFamily: CartType.family,
        package: CartType.package,
        fontSize: size,
        fontWeight: w,
        color: c,
        height: 1,
        fontFeatures: CartType.tabular);
    final pct = soc.value == null ? '--' : '${soc.value!.round()}';
    return Column(mainAxisAlignment: MainAxisAlignment.center, children: [
      Row(mainAxisAlignment: MainAxisAlignment.center, children: [
        if (charging) ...[
          Icon(Icons.bolt_rounded, size: 40, color: charge),
          const SizedBox(width: 4),
        ],
        Text(pct,
            key: const Key('dim.soc'),
            style: t(76, FontWeight.w700, charging ? charge : _ink)),
        Text('%', style: t(34, FontWeight.w600, _faint)),
      ]),
      const SizedBox(height: 14),
      if (charging)
        Padding(
          padding: const EdgeInsets.only(bottom: 14),
          child: _ChargeBar(
              key: const Key('dim.chargeBar'),
              level: (soc.value ?? 0) / 100,
              color: charge),
        ),
      Text(time,
          key: const Key('dim.clock'), style: t(22, FontWeight.w600, _faint)),
    ]);
  }
}

/// A thin bar filled to the SOC with a slow sheen running through the fill
/// (one pass every 4 s): the "still charging" cue. Small and isolated, so
/// the animation repaints only its own few pixels.
class _ChargeBar extends StatefulWidget {
  const _ChargeBar({super.key, required this.level, required this.color});
  final double level;
  final Color color;

  @override
  State<_ChargeBar> createState() => _ChargeBarState();
}

class _ChargeBarState extends State<_ChargeBar>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c =
      AnimationController(vsync: this, duration: const Duration(seconds: 4))
        ..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
        child: SizedBox(
          width: 180,
          height: 4,
          child: CustomPaint(
              painter: _BarPainter(_c, widget.level.clamp(0, 1), widget.color)),
        ),
      );
}

class _BarPainter extends CustomPainter {
  _BarPainter(this.t, this.level, this.color) : super(repaint: t);
  final Animation<double> t;
  final double level;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final r = Radius.circular(size.height / 2);
    canvas.drawRRect(RRect.fromRectAndRadius(Offset.zero & size, r),
        Paint()..color = const Color(0xFF262626));
    final fill = Rect.fromLTWH(0, 0, size.width * level, size.height);
    if (fill.width <= 0) return;
    canvas.drawRRect(RRect.fromRectAndRadius(fill, r),
        Paint()..color = color.withValues(alpha: color.a * .55));
    // The sheen: a short brighter stretch moving left to right in the fill.
    final x = fill.width * t.value;
    final sheen = Rect.fromLTWH(x - 18, 0, 36, size.height).intersect(fill);
    if (sheen.width > 0) {
      canvas.drawRRect(
          RRect.fromRectAndRadius(sheen, r), Paint()..color = color);
    }
  }

  @override
  bool shouldRepaint(_BarPainter old) =>
      old.level != level || old.color != color;
}
