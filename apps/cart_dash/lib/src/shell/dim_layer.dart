import 'dart:async';

import 'package:cart_core/cart_core.dart' show Keys;
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../bus_model.dart';
import '../charge_stage.dart';
import '../dash_controller.dart';
import '../display/idle_dim.dart';
import '../display/screen_brightness.dart';
import '../system/home_key.dart';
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

  /// The backlight; default the head unit's (`HeadUnit.screenBrightness()`,
  /// a no-op off Android).
  final ScreenBrightness? screen;

  @override
  State<DimLayer> createState() => DimLayerState();
}

class DimLayerState extends State<DimLayer> with WidgetsBindingObserver {
  late final IdleDim idle;
  StreamSubscription<String>? _messageWakes;
  Timer? _tick;
  int _step = 0;
  bool _started = false;

  @override
  void initState() {
    super.initState();
    final dash = DashScope.read(context);
    idle = IdleDim(
      settings: dash.settings,
      screen: widget.screen ??
          dash.headUnit?.screenBrightness() ??
          const NoScreenBrightness(),
    )..addListener(_stateChanged);
    // A direct message wakes the screen (Messages › Settings).
    _messageWakes = dash.messageAlerts.wakes.listen(idle.wake);
    HomeKey.instance.presses.addListener(_homeKey);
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
    // Messages marks a thread read only while the screen is awake.
    context.dashRead.messageAlerts.screenAwake = idle.awake;
    if (idle.awake) {
      _tick?.cancel();
      _tick = null;
    } else {
      _tick ??= Timer.periodic(kShiftEvery, (_) => setState(() => _step++));
    }
    setState(() {});
  }

  void _homeKey() => idle.wake('home key');

  @override
  void dispose() {
    _tick?.cancel();
    unawaited(_messageWakes?.cancel());
    HomeKey.instance.presses.removeListener(_homeKey);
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

/// The saver: SOC as a hero number (time to full and a charge sheen while
/// charging) and a small clock, dim on black, drifting about the screen.
class _Saver extends StatelessWidget {
  const _Saver({required this.step});
  final int step;

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    return LayoutBuilder(builder: (context, box) {
      final r = saverRect(step, box.biggest);
      return Stack(children: [
        Positioned.fromRect(
          rect: r,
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
    // Post-charge (equalize / balance) is blue, like the stage.
    final charge = (charging && isPostCharge(bus.text(Keys.chargerStage))
            ? p.accent
            : p.charge)
        .withValues(alpha: .75);
    TextStyle t(double size, FontWeight w, Color c, {double spacing = 0}) =>
        TextStyle(
            fontFamily: CartType.family,
            package: CartType.package,
            fontSize: size,
            fontWeight: w,
            color: c,
            height: 1,
            letterSpacing: spacing,
            fontFeatures: CartType.tabular);
    final pct = soc.value == null ? '--' : '${soc.value!.round()}';
    // Same words as the car stage.
    final leftLine = charging
        ? chargeCountdownLine(
            bus.text(Keys.chargerStage), bus.number(Keys.chargerMinutesLeft),
            soc: soc.value)
        : null;
    return Column(mainAxisAlignment: MainAxisAlignment.center, children: [
      // Scale-down only: "100%" with the bolt still fits the block.
      SizedBox(
        height: 160,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
            if (charging) ...[
              Icon(Icons.bolt_rounded, size: 76, color: charge),
              const SizedBox(width: 6),
            ],
            Text(pct,
                key: const Key('dim.soc'),
                style: t(156, FontWeight.w800, charging ? charge : _ink,
                    spacing: -3)),
            Text('%', style: t(60, FontWeight.w700, _faint)),
          ]),
        ),
      ),
      if (leftLine != null) ...[
        const SizedBox(height: 14),
        Text(leftLine,
            key: const Key('dim.left'), style: t(30, FontWeight.w600, _ink)),
      ],
      if (charging) ...[
        const SizedBox(height: 22),
        _ChargeBar(
            key: const Key('dim.chargeBar'),
            level: (soc.value ?? 0) / 100,
            color: charge),
      ],
      const SizedBox(height: 22),
      Text(time,
          key: const Key('dim.clock'), style: t(26, FontWeight.w600, _faint)),
    ]);
  }
}

/// A bar filled to the SOC with a slow sheen running through the fill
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
          width: 440,
          height: 12,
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
    final w = size.width * .18;
    final sheen = Rect.fromLTWH(x - w / 2, 0, w, size.height).intersect(fill);
    if (sheen.width > 0) {
      canvas.drawRRect(
          RRect.fromRectAndRadius(sheen, r), Paint()..color = color);
    }
  }

  @override
  bool shouldRepaint(_BarPainter old) =>
      old.level != level || old.color != color;
}
