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

/// Root widget: scopes, the theme (the owner's [ThemePack], its day or
/// night palette), the head-unit frame and the shell.
///
/// Day or night: forced by the owner, or [ThemeChoice.auto] ([autoNight]):
/// night with the headlights on, else at the real civil dusk and dawn when
/// the sun is known (`SkyContext.civilNight`, which changes only then),
/// else the fixed schedule. The sun context is refreshed on the same
/// minute tick that re-checks the schedule.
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
        // The controller forwards every settings change already.
        listenable: controller,
        builder: (context, _) => _Schedule(
          now: controller.now,
          onMinute: controller.sky.update,
          builder: (context, scheduleNight) => ValueListenableBuilder<bool?>(
            valueListenable: controller.sky.civilNight,
            builder: (context, sunNight, _) => ValueListenableBuilder<bool?>(
              valueListenable: controller.bus.lights,
              builder: (context, lights, _) {
                final night = switch (controller.settings.theme) {
                  ThemeChoice.night => true,
                  ThemeChoice.day => false,
                  ThemeChoice.auto => autoNight(
                      lights: lights ?? false,
                      sunNight: sunNight,
                      scheduleNight: scheduleNight),
                };
                final pack = controller.settings.themePack;
                final palette = pack.palette(night: night);

                return MaterialApp(
                  title: 'Cart Dash',
                  debugShowCheckedModeBanner: false,
                  theme: cartMaterialTheme(palette),
                  // The dim layer wraps the navigator, not just the home
                  // route: a dialog (on the root navigator) is then under
                  // the idle timer's touch listener and the saver's shield
                  // like everything else, and sees the dash's theme.
                  builder: (context, navigator) {
                    final screen = BusScope(
                      model: controller.bus,
                      child: CartTheme(
                          palette: palette,
                          pack: pack,
                          // Material: the saver's text (above the
                          // navigator now) needs a text baseline.
                          child: Material(
                              type: MaterialType.transparency,
                              child: Stack(fit: StackFit.expand, children: [
                                // Retain the Navigator and its routes even when a stopped
                                // source makes all underlying controls unavailable.
                                Offstage(
                                  offstage: controller.sourcesDisconnected,
                                  child: ExcludeFocus(
                                    excluding: controller.sourcesDisconnected ||
                                        controller.switchingSources,
                                    child: TickerMode(
                                      enabled: !controller.sourcesDisconnected,
                                      child: AbsorbPointer(
                                        absorbing: controller.switchingSources,
                                        child: DimLayer(child: navigator!),
                                      ),
                                    ),
                                  ),
                                ),
                                if (controller.sourcesDisconnected)
                                  _DisconnectedSources(controller),
                              ]))),
                    );
                    return frame ? HeadUnitFrame(child: screen) : screen;
                  },
                  home: Material(
                    type: MaterialType.transparency,
                    child: switch (controller.storageIssue) {
                      final reason? => Column(children: [
                          Material(
                            color: palette.surfaceHigh,
                            child: SizedBox(
                              width: double.infinity,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 12, vertical: 4),
                                child: Tooltip(
                                  message: reason,
                                  child: Text(
                                    'History is not being saved. Using the bundled cart setup. $reason',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(color: palette.warn),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const Expanded(child: ShellScaffold()),
                        ]),
                      null => const ShellScaffold(),
                    },
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _DisconnectedSources extends StatelessWidget {
  const _DisconnectedSources(this.controller);
  final DashController controller;

  @override
  Widget build(BuildContext context) => Center(
          child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text('Data sources disconnected'),
          if (controller.sourceError != null) Text(controller.sourceError!),
          if (controller.sourceRestartRequired)
            const Text('Restart Cart Dash to reconnect the data sources.')
          else ...[
            FilledButton(
              onPressed:
                  controller.switchingSources ? null : controller.retrySources,
              child: const Text('Retry source switch'),
            ),
            TextButton(
              onPressed: controller.switchingSources
                  ? null
                  : controller.usePreviousSources,
              child: const Text('Use previous sources'),
            ),
          ],
        ],
      ));
}

/// Re-checks the fixed day/night schedule once a minute, and calls
/// [onMinute] (the sun context's update) on the same tick.
class _Schedule extends StatefulWidget {
  const _Schedule(
      {required this.now, required this.builder, required this.onMinute});
  final DateTime Function() now;
  final VoidCallback onMinute;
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
      widget.onMinute();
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
