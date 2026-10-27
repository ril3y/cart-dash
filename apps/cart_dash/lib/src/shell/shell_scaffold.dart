import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../dash_controller.dart';
import 'car_stage.dart';
import 'rail.dart';
import 'status_bar.dart';
import 'weather_alert_layer.dart';

/// 1280x720 shell (brief 2026-10-17):
///
///     StatusBar 56
///     [ CarStage 640 | ContentPane 544 | Rail 96 ]
///
/// The car stage is always visible; Home tiles and the rail open apps in
/// the content pane. No bottom dock.
class ShellScaffold extends StatelessWidget {
  const ShellScaffold({super.key});

  static const double stageWidth = 640;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return PopScope(
      canPop: false,
      child: ColoredBox(
        color: p.background,
        child: DefaultTextStyle.merge(
          style: TextStyle(color: p.text),
          child: const Column(children: [
            StatusBar(),
            Expanded(
              child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(width: stageWidth, child: CarStage()),
                    Expanded(child: ContentPane()),
                    Rail(),
                  ]),
            ),
          ]),
        ),
      ),
    );
  }
}

/// The open app's pane: the same whether parked or moving.
class ContentPane extends StatelessWidget {
  const ContentPane({super.key});

  static const EdgeInsets padding = EdgeInsets.fromLTRB(8, 8, 24, 20);

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    final id = dash.currentApp;
    return Padding(
      padding: padding,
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
