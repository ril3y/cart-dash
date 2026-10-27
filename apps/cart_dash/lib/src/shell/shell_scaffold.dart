import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../control/control_center.dart';
import '../dash_controller.dart';
import 'car_stage.dart';
import 'focus_cluster.dart';
import 'rail.dart';
import 'status_bar.dart';
import 'weather_alert_layer.dart';

/// 1280x720 shell (brief 2026-10-17, focus layout 2026-10-26):
///
///     StatusBar 56 (gear and telltales at its left)
///     [ CarStage 544  | ContentPane 640    | Rail 96 ]   Home, and apps
///                                                         without focus
///     [ Cluster 176 | ContentPane 1008     | Rail 96 ]   a focused app
///
/// Home keeps the car stage beside its widgets. An app that wants focus
/// ([AppRegistry.wantsFocus]: Trips, Charging, Map...) takes the width
/// instead: the stage and its animation leave (unmounted, so nothing ticks)
/// and the [FocusCluster] keeps speed and SOC in view (gear and the
/// parking brake are in the status bar in both layouts). The left slot's new content eases in on a switch; reduced motion
/// (`MediaQuery.disableAnimations`) switches at once. No bottom dock.
class ShellScaffold extends StatelessWidget {
  const ShellScaffold({super.key});

  static const double stageWidth = CarStage.width;

  /// Left-slot entrance (the stage or the cluster) on a layout switch.
  static const Duration switchDuration = Duration(milliseconds: 280);

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final dash = context.dash;
    // Settings › Display keeps the stage: its colour swatches recolour the
    // cart there.
    final focus = dash.registry.wantsFocus(dash.currentApp) &&
        !(dash.currentApp == kSettingsAppId && dash.settingsPage == 'display');
    return PopScope(
      canPop: false,
      child: ColoredBox(
        color: p.background,
        child: DefaultTextStyle.merge(
          style: TextStyle(color: p.text),
          // Control Center: its state and panel layer (over the content
          // side only), and the pull-down on the top bar.
          child: ControlCenterHost(
            infoWidth: focus ? FocusCluster.width : stageWidth,
            top: StatusBar.height,
            child: Column(children: [
            const ControlCenterPull(child: StatusBar()),
            Expanded(
              child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      width: focus ? FocusCluster.width : stageWidth,
                      child: _LeftSlot(focus: focus),
                    ),
                    Expanded(child: ContentPane(focus: focus)),
                    const Rail(),
                  ]),
            ),
          ])),
        ),
      ),
    );
  }
}

/// The stage, or the cluster while an app has focus. On a switch the new
/// one fades and slides in from the left; the first build (app start) and
/// reduced motion show it at once.
class _LeftSlot extends StatefulWidget {
  const _LeftSlot({required this.focus});
  final bool focus;

  @override
  State<_LeftSlot> createState() => _LeftSlotState();
}

class _LeftSlotState extends State<_LeftSlot> {
  bool _animate = false;

  @override
  void didUpdateWidget(_LeftSlot old) {
    super.didUpdateWidget(old);
    if (old.focus != widget.focus) _animate = true;
  }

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
        child: focus ? const FocusCluster() : const CarStage(),
        // Always the same wrappers, so the child is never remounted (at
        // t == 1 neither adds a layer).
        builder: (context, t, child) => Opacity(
          opacity: t,
          child: FractionalTranslation(
              translation: Offset((t - 1) * .08, 0), child: child),
        ),
      ),
    );
  }
}

/// The open app's pane: the same whether parked or moving. Focused, it
/// gains a left margin to clear the cluster's hairline.
class ContentPane extends StatelessWidget {
  const ContentPane({super.key, this.focus = false});

  final bool focus;

  static const EdgeInsets padding = EdgeInsets.fromLTRB(8, 8, 24, 20);
  static const EdgeInsets focusPadding = EdgeInsets.fromLTRB(24, 8, 24, 20);

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    final id = dash.currentApp;
    return Padding(
      padding: focus ? focusPadding : padding,
      child: Stack(children: [
        Positioned.fill(
          child: KeyedSubtree(
            key: ValueKey('pane.$id'),
            child: AppHost(appId: id),
          ),
        ),
        // A new weather warning: a banner while moving, a takeover parked.
        const Positioned.fill(child: WeatherAlertLayer()),
      ]),
    );
  }
}
