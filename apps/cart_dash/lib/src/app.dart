import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import 'bus_model.dart';
import 'dash_controller.dart';
import 'head_unit_frame.dart';
import 'settings.dart';
import 'shell/shell_scaffold.dart';

/// Root widget: scopes, day/night theme, the head-unit frame and the shell.
class DashApp extends StatelessWidget {
  const DashApp({super.key, required this.controller, this.frame = true});

  final DashController controller;

  /// Wrap in [HeadUnitFrame] (1280x720 at ratio 1.0).
  final bool frame;

  @override
  Widget build(BuildContext context) {
    return DashScope(
      controller: controller,
      child: ListenableBuilder(
        listenable: Listenable.merge([controller, controller.settings]),
        builder: (context, _) => ValueListenableBuilder<bool?>(
          valueListenable: controller.bus.lights,
          builder: (context, lights, _) {
            final night = switch (controller.settings.theme) {
              ThemeChoice.night => true,
              ThemeChoice.day => false,
              ThemeChoice.auto => lights ?? false,
            };
            final palette = night ? CartPalette.night : CartPalette.day;
            final shell = BusScope(
              model: controller.bus,
              child: CartTheme(palette: palette, child: const ShellScaffold()),
            );
            return MaterialApp(
              title: 'Cart Dash',
              debugShowCheckedModeBanner: false,
              theme: cartMaterialTheme(palette),
              home: Material(
                type: MaterialType.transparency,
                child: frame ? HeadUnitFrame(child: shell) : shell,
              ),
            );
          },
        ),
      ),
    );
  }
}
