import 'package:cart_core/cart_core.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../bus_model.dart';
import '../dash_controller.dart';
import 'car_card.dart';
import 'status_strip.dart';

/// 1280x720 shell: StatusStrip 40 / [CarCard 440 | AppPane 840] / Dock 72.
class ShellScaffold extends StatelessWidget {
  const ShellScaffold({super.key});

  static const double dockHeight = 72;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return PopScope(
      canPop: false,
      child: ColoredBox(
        color: p.background,
        child: const Column(children: [
          StatusStrip(),
          Expanded(
            child:
                Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              SizedBox(width: CarCard.width, child: CarCard()),
              Expanded(child: AppPane()),
            ]),
          ),
          Dock(),
        ]),
      ),
    );
  }
}

/// The open app. Apps not marked `showWhileMoving` are replaced by a
/// placeholder above 2 mph in either direction (Battery, Faults, Apps and
/// Settings among the built-ins).
class AppPane extends StatelessWidget {
  const AppPane({super.key});

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    final app = dash.registry[dash.currentApp]!;
    // Either direction: reverse speed is negative.
    final moving = context.bus.speedMagnitude > 2;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 12, 16, 12),
      child: KeyedSubtree(
        key: ValueKey('pane.${app.id}'),
        child: moving && !app.showWhileMoving
            ? Center(
                key: const Key('pane.hidden'),
                child: Text('${app.label} is hidden while driving',
                    style: context.type.title))
            : AppHost(appId: app.id),
      ),
    );
  }
}

class Dock extends StatelessWidget {
  const Dock({super.key});

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final dash = context.dash;
    final bus = context.bus;
    final faults = bus.list(Keys.faultCodes).isNotEmpty;
    final alarms = bus.list(Keys.alarmCodes).isNotEmpty;
    return Container(
      height: ShellScaffold.dockHeight,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: p.surface,
        border: Border(top: BorderSide(color: p.line.withValues(alpha: .6))),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          for (final a in dash.registry.enabled)
            DockButton(
              key: Key('dock.${a.id}'),
              icon: a.icon,
              label: a.label,
              selected: a.id == dash.currentApp,
              badge: a.id == 'builtin.faults'
                  ? (faults ? p.fault : (alarms ? p.warn : null))
                  : null,
              onTap: () => context.dashRead.open(a.id),
            ),
        ],
      ),
    );
  }
}
