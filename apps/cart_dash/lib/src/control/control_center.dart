import 'dart:io' show Platform;
import 'dart:ui' show ImageFilter;

import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../dash_controller.dart';
import 'control_panel.dart';
import 'panel_brightness.dart';
import 'shade_guard.dart';

/// Cart Dash's own pull-down (docs/specs/2026-10-26-control-center.md):
/// quick tiles, the brightness and volume sliders, and the notifications.
///
/// Three pieces, so the shell only needs small hooks:
/// - [ControlCenterHost] around the shell's column owns the open state
///   (a [ControlCenter]), the shade guard and the brightness;
/// - [ControlCenterPull] around the top bar: a pull down that starts in
///   our 56 px bar (below Android's edge zone) opens it, a fling too;
/// - [ControlCenterLayer] over the body: the panel slides down over the
///   content side only, never over the driving info (the stage or the
///   focus cluster), whichever side that is ([infoOnRight]).
class ControlCenter extends ChangeNotifier {
  ControlCenter({required TickerProvider vsync})
      : anim = AnimationController(
            vsync: vsync,
            duration: openDuration,
            reverseDuration: closeDuration);

  static const openDuration = Duration(milliseconds: 280);
  static const closeDuration = Duration(milliseconds: 200);

  /// A pull this far (px) opens it fully; it follows the finger.
  static const double dragDistance = 420;

  /// A flick faster than this (px/s) opens or closes whatever the distance.
  static const double flingVelocity = 500;

  /// 0 closed .. 1 open.
  final AnimationController anim;

  /// Reduced motion (`MediaQuery.disableAnimations`): open and close at once.
  bool reduceMotion = false;

  bool _open = false;

  /// Open, or opening (where it will settle).
  bool get isOpen => _open;

  void open() => _settle(true);
  void close() => _settle(false);

  /// Closed at once, no slide (Dim now: the saver pauses animations).
  void closeNow() {
    final changed = _open;
    _open = false;
    anim.value = 0;
    if (changed) notifyListeners();
  }
  void toggle() => _settle(!_open);

  /// The finger moved [dy] px (down is positive) on the bar or the panel.
  void dragUpdate(double dy) {
    anim.value = (anim.value + dy / dragDistance).clamp(0.0, 1.0);
  }

  /// The finger lifted with [velocity] px/s (down is positive).
  void dragEnd(double velocity) {
    if (velocity > flingVelocity) return _settle(true);
    if (velocity < -flingVelocity) return _settle(false);
    _settle(anim.value > .4);
  }

  void _settle(bool open) {
    final changed = open != _open;
    _open = open;
    if (reduceMotion) {
      anim.value = open ? 1 : 0;
    } else if (open) {
      anim.forward();
    } else {
      anim.reverse();
    }
    if (changed) notifyListeners();
  }

  @override
  void dispose() {
    anim.dispose();
    super.dispose();
  }
}

/// Collapses Android's shade; null off Android. Tests replace it.
ShadeGuard? Function() shadeGuardFactory =
    () => !kIsWeb && Platform.isAndroid ? ShadeGuard() : null;

/// Provides the [ControlCenter] (and the brightness the panel's slider
/// uses) to the top bar and the layer.
class ControlCenterScope extends InheritedNotifier<ControlCenter> {
  const ControlCenterScope(
      {super.key,
      required ControlCenter center,
      this.brightness,
      required super.child})
      : super(notifier: center);

  /// Null: no backlight control here (the slider is hidden).
  final PanelBrightness? brightness;

  static ControlCenterScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ControlCenterScope>();

  ControlCenter get center => notifier!;

  @override
  bool updateShouldNotify(ControlCenterScope oldWidget) =>
      super.updateShouldNotify(oldWidget) || oldWidget.brightness != brightness;
}

/// Owns the Control Center's state for the shell's lifetime: closes it
/// when another page opens, marks notices seen while it is open, and
/// starts the shade guard (Android).
///
/// It also lays the [ControlCenterLayer] over [child] from [top] down (the
/// shell's body, below the top bar), keeping clear of the driving info
/// ([infoWidth], on the right with [infoOnRight]).
class ControlCenterHost extends StatefulWidget {
  const ControlCenterHost(
      {super.key,
      required this.child,
      required this.infoWidth,
      this.infoOnRight = false,
      this.top = 56});
  final Widget child;
  final double infoWidth;
  final bool infoOnRight;
  final double top;

  @override
  State<ControlCenterHost> createState() => _ControlCenterHostState();
}

class _ControlCenterHostState extends State<ControlCenterHost>
    with SingleTickerProviderStateMixin {
  late final ControlCenter _center = ControlCenter(vsync: this);
  final ShadeGuard? _shade = shadeGuardFactory();
  final PanelBrightness? _brightness = panelBrightnessFactory();
  DashController? _dash;
  (String, String?)? _page;

  @override
  void initState() {
    super.initState();
    _shade?.start();
    _brightness?.load();
    _center.anim.addStatusListener(_status);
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

  void _status(AnimationStatus s) {
    if (s == AnimationStatus.completed) _dash?.notices.markAllSeen();
  }

  void _noticesChanged() {
    // A notice posted while the panel is open is seen at once.
    if (_center.anim.isCompleted) _dash?.notices.markAllSeen();
  }

  @override
  void dispose() {
    _dash?.removeListener(_dashChanged);
    _dash?.notices.removeListener(_noticesChanged);
    _shade?.stop();
    _brightness?.dispose();
    _center.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ControlCenterScope(
        center: _center,
        brightness: _brightness,
        child: Stack(children: [
          Positioned.fill(child: widget.child),
          Positioned(
            left: 0,
            right: 0,
            top: widget.top,
            bottom: 0,
            child: ControlCenterLayer(
                infoWidth: widget.infoWidth, infoOnRight: widget.infoOnRight),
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
    return GestureDetector(
      key: const Key('control.pull'),
      // Drag only: the bar's icons keep their own labels.
      excludeFromSemantics: true,
      behavior: HitTestBehavior.translucent,
      onVerticalDragUpdate: (d) => c.dragUpdate(d.delta.dy),
      onVerticalDragEnd: (d) => c.dragEnd(d.velocity.pixelsPerSecond.dy),
      onVerticalDragCancel: () => c.dragEnd(0),
      child: child,
    );
  }
}

/// Where the Control Center may draw in an [area] (the shell below the top
/// bar): everything but the driving-info strip ([infoWidth] px on the left,
/// or on the right with [infoOnRight]).
Rect controlCenterRegion(Size area,
    {required double infoWidth, bool infoOnRight = false}) {
  final w = (area.width - infoWidth).clamp(0.0, area.width);
  return infoOnRight
      ? Rect.fromLTWH(0, 0, w, area.height)
      : Rect.fromLTWH(area.width - w, 0, w, area.height);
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
      {super.key, required this.infoWidth, this.infoOnRight = false});

  /// Width of the always-on driving info (the stage on Home, the focus
  /// cluster when an app is focused).
  final double infoWidth;

  /// The driving info is on the right (the driver-info-side setting).
  final bool infoOnRight;

  @override
  Widget build(BuildContext context) {
    final scope = ControlCenterScope.maybeOf(context);
    if (scope == null) return const SizedBox.shrink();
    final c = scope.center;
    return LayoutBuilder(builder: (context, box) {
      final region = controlCenterRegion(box.biggest,
          infoWidth: infoWidth, infoOnRight: infoOnRight);
      final panel = controlCenterPanelRect(region, region.height);
      return AnimatedBuilder(
        animation: c.anim,
        builder: (context, _) {
          final t = c.anim.value;
          if (t <= 0) return const SizedBox.shrink();
          final eased = Curves.easeOutCubic.transform(t);
          return Stack(children: [
            // Tap outside the panel (on the content side) closes it.
            Positioned.fromRect(
              rect: region,
              child: GestureDetector(
                key: const Key('control.scrim'),
                behavior: HitTestBehavior.opaque,
                onTap: c.close,
                onVerticalDragUpdate: (d) => c.dragUpdate(d.delta.dy),
                onVerticalDragEnd: (d) =>
                    c.dragEnd(d.velocity.pixelsPerSecond.dy),
                child: ColoredBox(
                    color: Colors.black.withValues(alpha: .28 * eased)),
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
                  child: FractionalTranslation(
                    translation: Offset(0, eased - 1),
                    child: _PanelShell(
                        center: c,
                        brightness: scope.brightness,
                        maxHeight: region.height - kPanelMargin),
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

/// The panel's glass: blurred, the palette's surface, rounded at the
/// bottom, with the grab handle. Dragging it up closes.
class _PanelShell extends StatelessWidget {
  const _PanelShell(
      {required this.center,
      required this.brightness,
      required this.maxHeight});
  final ControlCenter center;
  final PanelBrightness? brightness;
  final double maxHeight;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    const radius = BorderRadius.vertical(bottom: Radius.circular(28));
    return GestureDetector(
      key: const Key('control.panel'),
      excludeFromSemantics: true,
      behavior: HitTestBehavior.opaque,
      onVerticalDragUpdate: (d) => center.dragUpdate(d.delta.dy),
      onVerticalDragEnd: (d) => center.dragEnd(d.velocity.pixelsPerSecond.dy),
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
            filter: ImageFilter.blur(sigmaX: 22, sigmaY: 22),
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
