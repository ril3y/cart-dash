import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../bus_model.dart';
import '../control/control_center.dart';
import '../dash_controller.dart';
import '../info_side.dart';
import '../messages/message_banner.dart';
import 'car_stage.dart';
import 'driving_hud.dart';
import 'pane.dart';
import 'rail.dart';
import 'status_bar.dart';
import 'weather_alert_layer.dart';

/// 1280x720 shell (brief 2026-10-17, focus layout 2026-10-26), with the
/// driver info on the owner's side ([InfoSide], Settings › Display):
///
///     StatusBar 56 (gear and telltales on the info side)
///     left:  [ CarStage 544 | ContentPane 640  | Rail 96 ]   Home, and apps
///            [ ContentPane 1184               | Rail 96 ]   a focused app
///              HUD top left, over the pane
///     right: [ ContentPane 640  | CarStage 544 | Rail 96 ]
///            [ ContentPane 1184               | Rail 96 ]
///                                HUD top right, over the pane
///
/// Home keeps the car stage beside its widgets. An app that wants focus
/// ([AppRegistry.wantsFocus]: Trips, Charging, Map...) takes the whole
/// width instead: the stage and its animation leave (unmounted, so nothing
/// ticks) and the [DrivingHud] floats in the info side's top corner over
/// the pane, keeping the speed in view (gear and the parking brake are in
/// the status bar in both layouts). The pane's apps keep clear of the
/// HUD's rect ([HudInsets]). The stage eases in from its own screen edge
/// on the way back to Home; reduced motion (`MediaQuery.disableAnimations`)
/// switches at once. The HUD never animates. No bottom dock.
///
/// The rail stays at the far right on either side: it is navigation, not
/// driver info, and Home, Settings and the volume keep one place under the
/// hand whatever the owner picks (and the stage, on the right, then sits
/// beside it rather than splitting it from the pane).
class ShellScaffold extends StatelessWidget {
  const ShellScaffold({super.key});

  static const double stageWidth = CarStage.width;

  /// The stage's entrance on a layout switch.
  static const Duration switchDuration = Duration(milliseconds: 280);

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final dash = context.dash;
    final focus = dash.focusLayout;
    final side = dash.settings.infoSide;
    final shell = LayoutBuilder(builder: (context, box) {
      final body = Size(box.maxWidth, box.maxHeight - StatusBar.height);
      final hud = focus ? DrivingHud.rectIn(body, side) : null;
      final info = SizedBox(
        key: const Key('shell.info'),
        width: focus ? 0 : stageWidth,
        child: _InfoSlot(focus: focus, side: side),
      );
      // Keyed, so a change of side moves them rather than rebuilding
      // them.
      final pane = Expanded(
          key: const Key('shell.pane'),
          child: ContentPane(focus: focus, side: side, hud: hud));
      // Control Center: its state and panel layer (an overlay across
      // the whole screen), and the pull-down on the top bar.
      return ControlCenterHost(
        top: StatusBar.height,
        child: Column(children: [
          const ControlCenterPull(child: StatusBar()),
          Expanded(
            child: Stack(children: [
              Positioned.fill(
                child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: switch (side) {
                      InfoSide.left => [info, pane, const Rail()],
                      InfoSide.right => [pane, info, const Rail()],
                    }),
              ),
              // Over the pane (and its weather banner): nothing in
              // the pane covers the speed.
              if (hud != null)
                Positioned.fromRect(rect: hud, child: const DrivingHud()),
            ]),
          ),
        ]),
      );
    });
    return PopScope(
      canPop: false,
      // The theme's scene behind everything, the cards floating over it.
      child: SceneBehind(
        side: side,
        child: DefaultTextStyle.merge(
          style: TextStyle(color: p.text),
          // A full-screen app (Charging) owns the screen while stopped;
          // moving brings the shell, and the speed, straight back.
          child: dash.fullScreenApp
              ? _WhenStopped(
                  stopped: FullScreenPane(appId: dash.currentApp),
                  moving: shell)
              : shell,
        ),
      ),
    );
  }
}

/// [stopped] while the cart is stopped, else [moving]. Listens to the bus
/// without depending on it, so the shell rebuilds on the moving edge only,
/// not on every reading.
class _WhenStopped extends StatefulWidget {
  const _WhenStopped({required this.stopped, required this.moving});
  final Widget stopped;
  final Widget moving;

  @override
  State<_WhenStopped> createState() => _WhenStoppedState();
}

class _WhenStoppedState extends State<_WhenStopped> {
  BusModel? _bus;
  bool _moving = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bus = context.getInheritedWidgetOfExactType<BusScope>()?.notifier;
    if (identical(bus, _bus)) return;
    _bus?.removeListener(_onBus);
    _bus = bus?..addListener(_onBus);
    _moving = bus?.moving ?? false;
  }

  void _onBus() {
    final moving = _bus!.moving;
    if (moving != _moving) setState(() => _moving = moving);
  }

  @override
  void dispose() {
    _bus?.removeListener(_onBus);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      _moving ? widget.moving : widget.stopped;
}

/// A full-screen app ([AppEntry.fullScreen]): its pane across the whole
/// screen: no top bar, rail, stage or HUD. Its back chevron (and the head
/// unit's Home key) goes Home. Apps read [FullScreen.of] to show what the
/// stage and top bar would have (Charging adds the SOC).
class FullScreenPane extends StatelessWidget {
  const FullScreenPane({super.key, required this.appId});
  final String appId;

  static const EdgeInsets padding = EdgeInsets.fromLTRB(16, 16, 16, 16);

  @override
  Widget build(BuildContext context) => Padding(
        key: const Key('shell.fullScreen'),
        padding: padding,
        child: PaneCard(
          appId: appId,
          child: FullScreen(
            child: Stack(children: [
              Positioned.fill(
                child: KeyedSubtree(
                  key: ValueKey('pane.$appId'),
                  child: KeyedSubtree(
                      key: ValueKey(context.dash.visit),
                      child: AppHost(appId: appId)),
                ),
              ),
              const Positioned.fill(child: WeatherAlertLayer()),
              const Positioned.fill(child: MessageBannerLayer()),
            ]),
          ),
        ),
      );
}

/// The stage, or nothing while an app has focus (the slot is then 0 px
/// wide). On the way back the stage fades and slides in from the info
/// side's screen edge (from the left on the left, from the rail on the
/// right); the first build (app start), a change of side and reduced motion
/// show it at once.
class _InfoSlot extends StatefulWidget {
  const _InfoSlot({required this.focus, required this.side});
  final bool focus;
  final InfoSide side;

  @override
  State<_InfoSlot> createState() => _InfoSlotState();
}

class _InfoSlotState extends State<_InfoSlot> {
  bool _animate = false;

  @override
  void didUpdateWidget(_InfoSlot old) {
    super.didUpdateWidget(old);
    if (old.focus != widget.focus) _animate = true;
  }

  /// Where the entrance starts, as a fraction of the slot's width.
  double get _from => switch (widget.side) {
        InfoSide.left => -.08,
        InfoSide.right => .08,
      };

  @override
  Widget build(BuildContext context) {
    final focus = widget.focus;
    if (focus) return const SizedBox.shrink();
    final still =
        !_animate || (MediaQuery.maybeDisableAnimationsOf(context) ?? false);
    return ClipRect(
      child: TweenAnimationBuilder<double>(
        // A new key restarts the entrance.
        key: const ValueKey('stage'),
        tween: Tween(begin: still ? 1 : 0, end: 1),
        duration: still ? Duration.zero : ShellScaffold.switchDuration,
        curve: Curves.easeOutCubic,
        child: CarStage(side: widget.side),
        // Always the same wrappers, so the child is never remounted (at
        // t == 1 neither adds a layer).
        builder: (context, t, child) => Opacity(
          opacity: t,
          child: FractionalTranslation(
              translation: Offset((1 - t) * _from, 0), child: child),
        ),
      ),
    );
  }
}

/// The open app's pane: the same whether parked or moving. Beside the
/// stage its inner edge is narrower (the stage's own margin is the gap);
/// focused, it has the whole width beside the rail, the [DrivingHud] over
/// its info-side corner ([hud], in the shell body's coordinates, handed to
/// the app as [HudInsets]). The padding is where the theme's scene shows
/// around the app's [PaneCard].
class ContentPane extends StatelessWidget {
  const ContentPane(
      {super.key, this.focus = false, this.side = InfoSide.left, this.hud});

  final bool focus;
  final InfoSide side;

  /// The HUD's reserved rect in the shell body (the pane starts at the
  /// body's left edge when focused); null without a HUD.
  final Rect? hud;

  /// Beside the stage, the stage on the left ...
  static const EdgeInsets padding = EdgeInsets.fromLTRB(12, 8, 12, 16);

  /// ... and on the right (the pane then starts at the screen edge).
  static const EdgeInsets paddingStageRight =
      EdgeInsets.fromLTRB(12, 8, 12, 16);
  static const EdgeInsets focusPadding = EdgeInsets.fromLTRB(16, 8, 16, 16);

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    final id = dash.currentApp;
    final pad = focus
        ? focusPadding
        : switch (side) {
            InfoSide.left => padding,
            InfoSide.right => paddingStageRight,
          };
    return Padding(
      padding: pad,
      child: PaneCard(
        appId: id,
        child: LayoutBuilder(builder: (context, box) {
          // The app's origin in the shell body: the padding, then the
          // card's own.
          final inset = PaneCard.paddingFor(id);
          final origin = Offset(pad.left + inset.left, pad.top + inset.top);
          final area = switch (hud) {
            final r? when focus => HudArea(
                rect: r.shift(-origin),
                paneSize: box.biggest,
                side: side,
                // The shell fills the screen; its body starts under the
                // bar.
                screenRect: r.shift(const Offset(0, StatusBar.height))),
            _ => HudArea.none,
          };
          return HudInsets(
            area: area,
            child: Stack(children: [
              Positioned.fill(
                child: KeyedSubtree(
                  key: ValueKey('pane.$id'),
                  // A link into a section (the status bar's) starts it
                  // afresh.
                  child: KeyedSubtree(
                      key: ValueKey(dash.visit), child: AppHost(appId: id)),
                ),
              ),
              // A new weather warning: a banner while moving, a takeover
              // parked.
              const Positioned.fill(child: WeatherAlertLayer()),
              // A message: a banner across the pane's top, beside the HUD.
              const Positioned.fill(child: MessageBannerLayer()),
            ]),
          );
        }),
      ),
    );
  }
}

/// The shell's ground: the palette's background with the theme's scene on
/// it ([ShellScenery], its own repaint boundary), behind [child].
class SceneBehind extends StatelessWidget {
  const SceneBehind({super.key, required this.side, required this.child});
  final InfoSide side;
  final Widget child;

  @override
  Widget build(BuildContext context) => ColoredBox(
        color: context.palette.background,
        child: Stack(fit: StackFit.expand, children: [
          ShellScenery(side: side),
          child,
        ]),
      );
}

/// An app's pane floating over the theme's scene: a see-through card
/// ([SceneGlass.pane]; nearly solid for the data-heavy [densePanes]) with
/// [padding] inside. Home has no card of its own: its widgets are the
/// cards, with the scene between them.
class PaneCard extends StatelessWidget {
  const PaneCard({super.key, required this.appId, required this.child});
  final String appId;
  final Widget child;

  static const EdgeInsets padding = EdgeInsets.fromLTRB(8, 2, 8, 6);

  /// Tables: the card is nearly solid.
  static const Set<String> densePanes = {
    'builtin.controller',
    'builtin.trip',
  };

  /// The room inside [appId]'s card (none for Home).
  static EdgeInsets paddingFor(String appId) =>
      appId == kHomeAppId ? EdgeInsets.zero : padding;

  @override
  Widget build(BuildContext context) {
    if (appId == kHomeAppId) return child;
    return DecoratedBox(
      key: const Key('shell.paneCard'),
      decoration: BoxDecoration(
        color: context.palette.glassPane(dense: densePanes.contains(appId)),
        borderRadius: BorderRadius.circular(CartMetrics.tileRadius),
      ),
      child: Padding(padding: padding, child: child),
    );
  }
}
