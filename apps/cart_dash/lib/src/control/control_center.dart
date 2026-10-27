import 'dart:async';
import 'dart:ui' show ImageFilter;

import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../dash_controller.dart';
import '../shell/status_bar.dart' show StatusBar;
import 'control_panel.dart';
import 'panel_brightness.dart';
import 'shade_guard.dart';
import 'system_bars.dart';

/// Cart Dash's own pull-down (docs/specs/2026-10-26-control-center.md):
/// quick tiles, the brightness and volume sliders, and the notifications.
///
/// Three pieces, so the shell only needs small hooks:
/// - [ControlCenterHost] around the shell's column owns the open state
///   (a [ControlCenter]), the shade guard and the brightness;
/// - [ControlCenterPull] around the top bar: a pull down that starts in
///   the bar opens it, following the finger;
/// - [ControlCenterLayer] over the body: the panel slides down over the
///   content side only, never over the driving info (the stage or the
///   driving HUD), whichever side that is ([infoOnRight], [keepOut]).
///
/// The panel follows the finger 1:1, like a phone's shade: [anim] holds how
/// many pixels of it are revealed (0 closed, [panelHeight] open, more is a
/// short rubber band). On release it settles open or closed by position
/// (half way) and flick speed, easing out over [settleDuration].
class ControlCenter extends ChangeNotifier {
  ControlCenter({required TickerProvider vsync})
      : anim = AnimationController.unbounded(vsync: vsync) {
    anim.addStatusListener((s) {
      if (s == AnimationStatus.completed && fullyOpen) onOpened?.call();
    });
  }

  static const settleDuration = Duration(milliseconds: 250);

  /// A flick faster than this (px/s) opens or closes whatever the position.
  static const double flingVelocity = 400;

  /// The rubber band past fully open never goes further than this (px).
  static const double rubberMax = 36;

  /// The panel's height until it has been laid out once.
  static const double defaultHeight = 600;

  /// Revealed pixels (unbounded above: the rubber band, see [reveal]).
  final AnimationController anim;

  /// Reduced motion (`MediaQuery.disableAnimations`): open and close at once.
  bool reduceMotion = false;

  /// Called once the panel has settled fully open.
  VoidCallback? onOpened;

  double _height = defaultHeight;
  bool _open = false;
  bool _dragging = false;

  /// Open, or opening (where it will settle).
  bool get isOpen => _open;

  /// A finger is on it.
  bool get dragging => _dragging;

  /// Settled fully open.
  bool get fullyOpen => _open && !_dragging && !anim.isAnimating;

  /// The panel's laid-out height (px).
  double get panelHeight => _height;
  set panelHeight(double h) {
    if (!h.isFinite || h <= 0 || h == _height) return;
    _height = h;
    if (!_open || _dragging) return;
    // Open, or opening: settle at the new height.
    if (anim.isAnimating) {
      _settle(true);
    } else {
      anim.value = h;
    }
  }

  /// 0 closed .. 1 open (the scrim and blur follow it).
  double get progress => (anim.value / _height).clamp(0.0, 1.0);

  /// How far the panel is drawn down (px): [anim] up to [panelHeight],
  /// then a rubber band that tends to [rubberMax].
  double get reveal {
    final v = anim.value;
    if (v <= _height) return v < 0 ? 0 : v;
    return _height + rubberBand(v - _height);
  }

  /// [over] px pulled past open, as drawn: 1:1 at first, never past
  /// [rubberMax].
  static double rubberBand(double over) =>
      rubberMax * (1 - 1 / (over / rubberMax + 1));

  void open() => _settle(true);
  void close() => _settle(false);
  void toggle() => _settle(!_open);

  /// Closed at once, no slide (Dim now: the saver pauses animations).
  void closeNow() {
    final changed = _open;
    _open = false;
    _dragging = false;
    anim.stop();
    anim.value = 0;
    if (changed) notifyListeners();
  }

  /// The finger moved [dy] px (down is positive) on the bar or the panel:
  /// the panel moves with it from the first pixel.
  void dragUpdate(double dy) {
    if (!_dragging) {
      _dragging = true;
      anim.stop();
    }
    anim.value = (anim.value + dy).clamp(0.0, double.infinity);
  }

  /// The finger lifted with [velocity] px/s (down is positive): a flick
  /// decides, else the position (open from half way).
  void dragEnd(double velocity) {
    _dragging = false;
    final bool open;
    if (velocity > flingVelocity) {
      open = true;
    } else if (velocity < -flingVelocity) {
      open = false;
    } else {
      open = progress >= .5;
    }
    _settle(open, velocity: velocity);
  }

  void _settle(bool open, {double velocity = 0}) {
    final changed = open != _open;
    _open = open;
    _dragging = false;
    final target = open ? _height : 0.0;
    if (reduceMotion) {
      anim.stop();
      anim.value = target;
      if (open) onOpened?.call();
    } else if (anim.value != target) {
      final distance = (anim.value - target).abs();
      // A flick finishes about as fast as it was going (the ease-out starts
      // at three times the average speed); never slower than the default.
      var ms = settleDuration.inMilliseconds.toDouble();
      if (velocity.abs() > flingVelocity) {
        ms = (3 * distance / velocity.abs() * 1000).clamp(120.0, ms);
      }
      // Fully open: the status listener calls [onOpened].
      anim.animateTo(target,
          duration: Duration(milliseconds: ms.round()),
          curve: Curves.easeOutCubic);
    } else if (open) {
      onOpened?.call();
    }
    if (changed) notifyListeners();
  }

  @override
  void dispose() {
    anim.dispose();
    super.dispose();
  }
}

/// Tests: replaces the head unit's shade guard (`HeadUnit.shadeGuard()`,
/// collapses Android's shade; none off Android).
ShadeGuard? Function()? shadeGuardFactory;

/// Provides the [ControlCenter] (and the brightness the panel's slider
/// uses) to the top bar and the layer.
class ControlCenterScope extends InheritedNotifier<ControlCenter> {
  const ControlCenterScope(
      {super.key,
      required ControlCenter center,
      this.brightness,
      this.statusBar,
      required super.child})
      : super(notifier: center);

  /// Null: no backlight control here (the slider and Dim are hidden).
  final BrightnessDimmer? brightness;

  /// Hiding Android's status bar (Settings › Display); null off Android.
  final StatusBarHider? statusBar;

  static ControlCenterScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ControlCenterScope>();

  ControlCenter get center => notifier!;

  @override
  bool updateShouldNotify(ControlCenterScope oldWidget) =>
      super.updateShouldNotify(oldWidget) ||
      oldWidget.brightness != brightness ||
      oldWidget.statusBar != statusBar;
}

/// Owns the Control Center's state for the shell's lifetime: closes it
/// when another page opens, marks notices seen while it is open, and
/// starts the shade guard (Android).
///
/// It also lays the [ControlCenterLayer] over [child] from [top] down (the
/// shell's body, below the top bar), keeping clear of the driving info
/// ([infoWidth], on the right with [infoOnRight]) and of the driving HUD
/// ([keepOut], in the layer's coordinates: the body below [top]).
class ControlCenterHost extends StatefulWidget {
  const ControlCenterHost(
      {super.key,
      required this.child,
      required this.infoWidth,
      this.infoOnRight = false,
      this.keepOut,
      this.top = StatusBar.height});
  final Widget child;
  final double infoWidth;
  final bool infoOnRight;
  final Rect? keepOut;
  final double top;

  @override
  State<ControlCenterHost> createState() => _ControlCenterHostState();
}

class _ControlCenterHostState extends State<ControlCenterHost>
    with SingleTickerProviderStateMixin {
  late final ControlCenter _center = ControlCenter(vsync: this);
  late final ShadeGuard? _shade;
  late final BrightnessDimmer? _brightness;
  late final StatusBarHider? _statusBar;
  DashController? _dash;
  (String, String?)? _page;

  @override
  void initState() {
    super.initState();
    // From the head unit; the test hooks win when set.
    final unit = DashScope.read(context).headUnit;
    _shade =
        shadeGuardFactory != null ? shadeGuardFactory!() : unit?.shadeGuard();
    final brightness = panelBrightnessFactory != null
        ? panelBrightnessFactory!()
        : unit?.panelBrightness();
    _brightness = brightness == null ? null : BrightnessDimmer(brightness);
    final bars =
        systemBarsFactory != null ? systemBarsFactory!() : unit?.systemBars();
    _statusBar = bars == null ? null : StatusBarHider(bars);
    _shade?.start();
    unawaited(_statusBar?.load());
    unawaited(_brightness?.load());
    _center.onOpened = () => _dash?.notices.markAllSeen();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _center.reduceMotion =
        MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final dash = DashScope.read(context);
    if (!identical(dash, _dash)) {
      _dash?.removeListener(_dashChanged);
      _dash?.notices.removeListener(_noticesChanged);
      _dash = dash;
      _page = (dash.currentApp, dash.settingsPage);
      dash.addListener(_dashChanged);
      dash.notices.addListener(_noticesChanged);
    }
  }

  /// Another page opened (a tile, a notice, the rail): close.
  void _dashChanged() {
    final d = _dash!;
    final page = (d.currentApp, d.settingsPage);
    if (page == _page) return;
    _page = page;
    if (_center.isOpen) _center.close();
  }

  void _noticesChanged() {
    // A notice posted while the panel is open is seen at once.
    if (_center.fullyOpen) _dash?.notices.markAllSeen();
  }

  @override
  void dispose() {
    _dash?.removeListener(_dashChanged);
    _dash?.notices.removeListener(_noticesChanged);
    _shade?.stop();
    _statusBar?.dispose();
    _brightness?.dispose();
    _center.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ControlCenterScope(
        center: _center,
        brightness: _brightness,
        statusBar: _statusBar,
        child: Stack(children: [
          Positioned.fill(child: widget.child),
          Positioned(
            left: 0,
            right: 0,
            top: widget.top,
            bottom: 0,
            child: ControlCenterLayer(
                infoWidth: widget.infoWidth,
                infoOnRight: widget.infoOnRight,
                keepOut: widget.keepOut),
          ),
        ]),
      );
}

/// The open gesture on the top bar: a pull down (or a downward flick)
/// that starts in the bar. Taps still reach the bar's icons.
class ControlCenterPull extends StatelessWidget {
  const ControlCenterPull({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scope = ControlCenterScope.maybeOf(context);
    if (scope == null) return child;
    final c = scope.center;
    return ControlCenterDrag(
      key: const Key('control.pull'),
      center: c,
      child: child,
    );
  }
}

/// A vertical drag that moves the Control Center: it takes over after a
/// small slop ([touchSlop]) and reports the movement from where the finger
/// went down, so the panel is under the finger from the first pixel. Taps
/// still reach what is below.
class ControlCenterDrag extends StatelessWidget {
  const ControlCenterDrag(
      {super.key,
      required this.center,
      required this.child,
      this.behavior = HitTestBehavior.translucent,
      this.onTap});
  final ControlCenter center;
  final Widget child;
  final HitTestBehavior behavior;
  final VoidCallback? onTap;

  /// Less than the platform's 18 px: a pull should feel immediate.
  static const double touchSlop = 8;

  @override
  Widget build(BuildContext context) {
    final c = center;
    return RawGestureDetector(
      behavior: behavior,
      // Drag only: what is below keeps its own labels.
      excludeFromSemantics: true,
      gestures: {
        VerticalDragGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<VerticalDragGestureRecognizer>(
          VerticalDragGestureRecognizer.new,
          (r) => r
            ..dragStartBehavior = DragStartBehavior.down
            ..gestureSettings =
                const DeviceGestureSettings(touchSlop: touchSlop)
            ..onUpdate = ((d) => c.dragUpdate(d.delta.dy))
            ..onEnd = ((d) => c.dragEnd(d.velocity.pixelsPerSecond.dy))
            ..onCancel = (() => c.dragEnd(0)),
        ),
        if (onTap != null)
          TapGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
            TapGestureRecognizer.new,
            (r) => r.onTap = onTap,
          ),
      },
      child: child,
    );
  }
}

/// Where the Control Center may draw in an [area] (the shell below the top
/// bar): everything but the driving-info strip ([infoWidth] px on the left,
/// or on the right with [infoOnRight]), and the columns beside a [keepOut]
/// rect (the driving HUD over a focused app): the region stops short of it
/// on its side, so neither the scrim nor the panel ever covers it.
Rect controlCenterRegion(Size area,
    {required double infoWidth, bool infoOnRight = false, Rect? keepOut}) {
  final w = (area.width - infoWidth).clamp(0.0, area.width);
  var r = infoOnRight
      ? Rect.fromLTWH(0, 0, w, area.height)
      : Rect.fromLTWH(area.width - w, 0, w, area.height);
  if (keepOut != null && r.overlaps(keepOut)) {
    // Keep the wider side of the region beside the rect.
    final leftPart = keepOut.left - r.left, rightPart = r.right - keepOut.right;
    r = leftPart >= rightPart
        ? Rect.fromLTRB(r.left, r.top, keepOut.left, r.bottom)
        : Rect.fromLTRB(keepOut.right, r.top, r.right, r.bottom);
  }
  return r;
}

/// The panel's horizontal extent inside [region]: [kPanelMargin] from its
/// edges, at most [kPanelMaxWidth], centred.
Rect controlCenterPanelRect(Rect region, double height) {
  final w = (region.width - 2 * kPanelMargin).clamp(0.0, kPanelMaxWidth);
  return Rect.fromLTWH(region.left + (region.width - w) / 2, 0, w,
      height.clamp(0, region.height));
}

const double kPanelMargin = 12;
const double kPanelMaxWidth = 780;

/// The panel over the body (below the top bar), drawn only while open or
/// moving. It never covers the driving info: the scrim and the panel stay
/// inside [controlCenterRegion].
class ControlCenterLayer extends StatelessWidget {
  const ControlCenterLayer(
      {super.key,
      required this.infoWidth,
      this.infoOnRight = false,
      this.keepOut});

  /// Width of the always-on driving info strip (the stage on Home; 0, or
  /// the rail on the right, when an app is focused).
  final double infoWidth;

  /// The driving info is on the right (the driver-info-side setting).
  final bool infoOnRight;

  /// The driving HUD over a focused app: never covered.
  final Rect? keepOut;

  @override
  Widget build(BuildContext context) {
    final scope = ControlCenterScope.maybeOf(context);
    if (scope == null) return const SizedBox.shrink();
    final c = scope.center;
    return LayoutBuilder(builder: (context, box) {
      final region = controlCenterRegion(box.biggest,
          infoWidth: infoWidth, infoOnRight: infoOnRight, keepOut: keepOut);
      final panel = controlCenterPanelRect(region, region.height);
      return AnimatedBuilder(
        animation: c.anim,
        builder: (context, _) {
          final down = c.reveal;
          if (down <= 0 && !c.dragging && !c.isOpen) {
            return const SizedBox.shrink();
          }
          final t = c.progress;
          return Stack(children: [
            // Tap outside the panel (on the content side) closes it; a drag
            // there moves it too.
            Positioned.fromRect(
              rect: region,
              child: ControlCenterDrag(
                key: const Key('control.scrim'),
                center: c,
                behavior: HitTestBehavior.opaque,
                onTap: c.close,
                child:
                    ColoredBox(color: Colors.black.withValues(alpha: .28 * t)),
              ),
            ),
            Positioned(
              left: panel.left,
              top: 0,
              width: panel.width,
              bottom: kPanelMargin,
              child: ClipRect(
                child: Align(
                  alignment: Alignment.topCenter,
                  child: _SizeReporter(
                    onHeight: (h) => c.panelHeight = h,
                    child: Transform.translate(
                      offset: Offset(0, down - c.panelHeight),
                      child: _PanelShell(
                          center: c,
                          brightness: scope.brightness,
                          blur: t,
                          maxHeight: region.height - kPanelMargin),
                    ),
                  ),
                ),
              ),
            ),
          ]);
        },
      );
    });
  }
}

/// Reports its child's laid-out height after the frame (the panel's
/// height is what "fully open" means).
class _SizeReporter extends SingleChildRenderObjectWidget {
  const _SizeReporter({required this.onHeight, required super.child});
  final ValueChanged<double> onHeight;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderSizeReporter(onHeight);

  @override
  void updateRenderObject(
          BuildContext context, _RenderSizeReporter renderObject) =>
      renderObject.onHeight = onHeight;
}

class _RenderSizeReporter extends RenderProxyBox {
  _RenderSizeReporter(this.onHeight);
  ValueChanged<double> onHeight;
  double? _last;

  @override
  void performLayout() {
    super.performLayout();
    final h = size.height;
    if (h == _last) return;
    _last = h;
    WidgetsBinding.instance.addPostFrameCallback((_) => onHeight(h));
  }
}

/// The panel's glass: blurred, the palette's surface, rounded at the
/// bottom, with the grab handle. A drag anywhere on it moves it.
class _PanelShell extends StatelessWidget {
  const _PanelShell(
      {required this.center,
      required this.brightness,
      required this.blur,
      required this.maxHeight});
  final ControlCenter center;
  final BrightnessDimmer? brightness;

  /// 0..1: the backdrop blur follows the pull.
  final double blur;
  final double maxHeight;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    const radius = BorderRadius.vertical(bottom: Radius.circular(28));
    return ControlCenterDrag(
      key: const Key('control.panel'),
      center: center,
      behavior: HitTestBehavior.opaque,
      child: DecoratedBox(
        decoration: BoxDecoration(borderRadius: radius, boxShadow: [
          BoxShadow(
              color: p.shadow.withValues(alpha: p.isNight ? .6 : .22),
              blurRadius: 30,
              offset: const Offset(0, 12)),
        ]),
        child: ClipRRect(
          borderRadius: radius,
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 22 * blur, sigmaY: 22 * blur),
            child: Container(
              constraints: BoxConstraints(maxHeight: maxHeight),
              decoration: BoxDecoration(
                color: Color.alphaBlend(p.surface.withValues(alpha: .9),
                    p.background.withValues(alpha: .6)),
                borderRadius: radius,
                border: Border(
                    left: BorderSide(color: p.line),
                    right: BorderSide(color: p.line),
                    bottom: BorderSide(color: p.line)),
              ),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Flexible(
                    child: ControlPanel(
                        brightness: brightness, onClose: center.close)),
                // The grab handle.
                Padding(
                  padding: const EdgeInsets.only(top: 4, bottom: 10),
                  child: Container(
                    key: const Key('control.handle'),
                    width: 64,
                    height: 5,
                    decoration: BoxDecoration(
                        color: p.textFaint,
                        borderRadius: BorderRadius.circular(3)),
                  ),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
