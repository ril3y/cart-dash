import 'dart:async';

import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import 'bus_model.dart';
import 'dash_controller.dart';
import 'head_unit_frame.dart';
import 'settings.dart';
import 'shell/dim_layer.dart';
import 'shell/shell_scaffold.dart';
import 'time/wall_clock.dart';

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
        builder: (context, _) => _Schedule(
          now: controller.now,
          builder: (context, scheduleNight) => ValueListenableBuilder<bool?>(
            valueListenable: controller.bus.lights,
            builder: (context, lights, _) {
              final night = switch (controller.settings.theme) {
                ThemeChoice.night => true,
                ThemeChoice.day => false,
                ThemeChoice.auto => (lights ?? false) || scheduleNight,
              };
              final palette = night ? CartPalette.night : CartPalette.day;
              final shell = BusScope(
                model: controller.bus,
                child: CartTheme(
                    palette: palette,
                    child: const DimLayer(child: ShellScaffold())),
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
      ),
    );
  }
}

/// Re-checks the fixed day/night schedule once a minute.
class _Schedule extends StatefulWidget {
  const _Schedule({required this.now, required this.builder});
  final DateTime Function() now;
  final Widget Function(BuildContext context, bool night) builder;

  @override
  State<_Schedule> createState() => _ScheduleState();
}

class _ScheduleState extends State<_Schedule> {
  Timer? _t;
  late bool _night = nightBySchedule(displayClock.wall(widget.now()));

  @override
  void initState() {
    super.initState();
    _t = Timer.periodic(const Duration(minutes: 1), (_) {
      final n = nightBySchedule(displayClock.wall(widget.now()));
      if (n != _night) setState(() => _night = n);
    });
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _night);
}
