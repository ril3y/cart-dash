import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../control/control_center.dart';
import '../dash_controller.dart';
import '../info_side.dart';
import 'car_stage.dart';
import 'focus_cluster.dart';
import 'rail.dart';
import 'status_bar.dart';
import 'weather_alert_layer.dart';

/// 1280x720 shell (brief 2026-10-17, focus layout 2026-10-26), with the
/// driver info on the owner's side ([InfoSide], Settings › Display):
///
///     StatusBar 56 (gear and telltales on the info side)
///     left:  [ CarStage 544 | ContentPane 640  | Rail 96 ]   Home, and apps
///            [ Cluster 202  | ContentPane 982  | Rail 96 ]   a focused app
///     right: [ ContentPane 640  | CarStage 544 | Rail 96 ]
///            [ ContentPane 982  | Cluster 202  | Rail 96 ]
///
/// Home keeps the car stage beside its widgets. An app that wants focus
/// ([AppRegistry.wantsFocus]: Trips, Charging, Map...) takes the width
/// instead: the stage and its animation leave (unmounted, so nothing ticks)
/// and the [FocusCluster] keeps the speed in view (gear and the parking
/// brake are in the status bar in both layouts). The info slot's new
/// content eases in from its own screen edge on a switch; reduced motion
/// (`MediaQuery.disableAnimations`) switches at once. No bottom dock.
///
/// The rail stays at the far right on either side: it is navigation, not
/// driver info, and Home, Settings and the volume keep one place under the
/// hand whatever the owner picks (and the stage, on the right, then sits
/// beside it rather than splitting it from the pane).
class ShellScaffold extends StatelessWidget {
  const ShellScaffold({super.key});

  static const double stageWidth = CarStage.width;

  /// Left-slot entrance (the stage or the cluster) on a layout switch.
  static const Duration switchDuration = Duration(milliseconds: 280);

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final dash = context.dash;
    final focus = dash.focusLayout;
    final side = dash.settings.infoSide;
    final info = SizedBox(
      key: const Key('shell.info'),
      width: focus ? FocusCluster.width : stageWidth,
      child: _InfoSlot(focus: focus, side: side),
    );
    // Keyed, so a change of side moves them rather than rebuilding them.
    final pane = Expanded(
        key: const Key('shell.pane'),
        child: ContentPane(focus: focus, side: side));
    return PopScope(
      canPop: false,
      child: ColoredBox(
        color: p.background,
        child: DefaultTextStyle.merge(
          style: TextStyle(color: p.text),
          // Control Center: its state and panel layer (over the content
          // side only), and the pull-down on the top bar.
          // On the right the info sits against the rail, so the panel
          // keeps clear of both (it never covers the driving info).
          child: ControlCenterHost(
              infoWidth: (focus ? FocusCluster.width : stageWidth) +
                  switch (side) {
                    InfoSide.left => 0,
                    InfoSide.right => Rail.width,
                  },
              infoOnRight: side == InfoSide.right,
              top: StatusBar.height,
              child: Column(children: [
                const ControlCenterPull(child: StatusBar()),
                Expanded(
                  child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: switch (side) {
                        InfoSide.left => [info, pane, const Rail()],
                        InfoSide.right => [pane, info, const Rail()],
                      }),
                ),
              ])),
        ),
      ),
    );
  }
}

/// The stage, or the cluster while an app has focus. On a switch the new
/// one fades and slides in from the info side's screen edge (from the left
/// on the left, from the rail on the right); the first build (app start),
/// a change of side and reduced motion show it at once.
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
    final still =
        !_animate || (MediaQuery.maybeDisableAnimationsOf(context) ?? false);
    final focus = widget.focus;
    return ClipRect(
      child: TweenAnimationBuilder<double>(
        // A new key restarts the entrance.
        key: ValueKey(focus ? 'cluster' : 'stage'),
        tween: Tween(begin: still ? 1 : 0, end: 1),
        duration: still ? Duration.zero : ShellScaffold.switchDuration,
        curve: Curves.easeOutCubic,
        child: focus
            ? FocusCluster(side: widget.side)
            : CarStage(side: widget.side),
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
/// stage its inner edge is narrow (the stage's own margin is the gap);
/// focused, both edges are wide, clearing the cluster's hairline.
class ContentPane extends StatelessWidget {
  const ContentPane({super.key, this.focus = false, this.side = InfoSide.left});

  final bool focus;
  final InfoSide side;

  /// Beside the stage, the stage on the left ...
  static const EdgeInsets padding = EdgeInsets.fromLTRB(8, 8, 24, 20);

  /// ... and on the right (the pane then starts at the screen edge).
  static const EdgeInsets paddingStageRight = EdgeInsets.fromLTRB(24, 8, 8, 20);
  static const EdgeInsets focusPadding = EdgeInsets.fromLTRB(24, 8, 24, 20);

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    final id = dash.currentApp;
    return Padding(
      padding: focus
          ? focusPadding
          : switch (side) {
              InfoSide.left => padding,
              InfoSide.right => paddingStageRight,
            },
      child: Stack(children: [
        Positioned.fill(
          child: KeyedSubtree(
            key: ValueKey('pane.$id'),
            // A link into a section (the status bar's) starts it afresh.
            child: KeyedSubtree(
                key: ValueKey(dash.visit), child: AppHost(appId: id)),
          ),
        ),
        // A new weather warning: a banner while moving, a takeover parked.
        const Positioned.fill(child: WeatherAlertLayer()),
      ]),
    );
  }
}
