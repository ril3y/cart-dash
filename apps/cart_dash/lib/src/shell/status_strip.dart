import 'dart:async';

import 'package:cart_core/cart_core.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../bus_model.dart';
import '../dash_controller.dart';

/// 40 px strip: clock, lights, charger link, controller link, alerts,
/// source-mode badge.
class StatusStrip extends StatelessWidget {
  const StatusStrip({super.key});

  static const double height = 40;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final bus = context.bus;
    final dash = context.dash;
    final faults = bus.list(Keys.faultCodes).length;
    final alarms = bus.list(Keys.alarmCodes).length;
    return Container(
      height: height,
      padding: const EdgeInsets.symmetric(horizontal: 20),
      decoration: BoxDecoration(
        color: p.background,
        border: Border(bottom: BorderSide(color: p.line.withValues(alpha: .5))),
      ),
      child: Row(children: [
        _Clock(now: dash.now),
        const SizedBox(width: 20),
        if (bus.flag(Keys.bodyLights) ?? false) ...[
          Icon(Icons.highlight_rounded,
              key: const Key('status.lights'), size: 24, color: p.accent),
          const SizedBox(width: 16),
        ],
        _ChargerLink(
            state: bus.text(Keys.chargerLink),
            otherClient: bus.flag(Keys.chargerOtherClient) ?? false),
        const SizedBox(width: 18),
        _ControllerLink(state: bus.text(Keys.ctrlLink)),
        const SizedBox(width: 18),
        if (faults > 0)
          StatusChip(
              label: '$faults fault${faults == 1 ? '' : 's'}',
              icon: Icons.error_rounded,
              tone: ChipTone.fault)
        else if (alarms > 0)
          StatusChip(
              label: '$alarms alarm${alarms == 1 ? '' : 's'}',
              icon: Icons.warning_amber_rounded,
              tone: ChipTone.warn),
        const Spacer(),
        sourceBadge(dash.backend.config),
      ]),
    );
  }
}

/// SIM / REPLAY / LIVE (bridge counts as live); mixed sources show both,
/// controller first.
SourceBadge sourceBadge(SourceConfig c) {
  String word(SourceMode m) => switch (m) {
        SourceMode.sim => 'SIM',
        SourceMode.replay => 'REPLAY',
        SourceMode.bridge || SourceMode.live => 'LIVE',
      };
  final a = word(c.excar), b = word(c.charger);
  return SourceBadge(
    key: const Key('status.source'),
    label: a == b ? a : '$a · $b',
    live: a == 'LIVE' && b == 'LIVE',
  );
}

class _Clock extends StatefulWidget {
  const _Clock({required this.now});
  final DateTime Function() now;

  @override
  State<_Clock> createState() => _ClockState();
}

class _ClockState extends State<_Clock> {
  Timer? _t;

  @override
  void initState() {
    super.initState();
    _t = Timer.periodic(const Duration(seconds: 5), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.now();
    final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
    final m = t.minute.toString().padLeft(2, '0');
    return Text('$h:$m ${t.hour < 12 ? 'AM' : 'PM'}',
        key: const Key('status.clock'),
        style: context.type.label.copyWith(
            color: context.palette.text, fontWeight: FontWeight.w600));
  }
}

class _Link extends StatelessWidget {
  const _Link(this.icon, this.label, this.color, {super.key});
  final IconData icon;
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) =>
      Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 22, color: color),
        const SizedBox(width: 6),
        Text(label, style: context.type.caption.copyWith(color: color)),
      ]);
}

class _ChargerLink extends StatelessWidget {
  const _ChargerLink({required this.state, required this.otherClient});
  final String? state;
  final bool otherClient;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    const k = Key('status.charger');
    if (otherClient) {
      return _Link(Icons.phonelink_ring_rounded, 'Charger: phone', p.warn,
          key: k);
    }
    return switch (state) {
      'ready' =>
        _Link(Icons.bluetooth_connected_rounded, 'Charger', p.accent, key: k),
      'connecting' ||
      'reconnecting' =>
        _Link(Icons.bluetooth_searching_rounded, 'Charger…', p.textDim, key: k),
      'released' => _Link(
          Icons.bluetooth_disabled_rounded, 'Charger released', p.textDim,
          key: k),
      _ => _Link(Icons.bluetooth_rounded, 'No charger', p.textFaint, key: k),
    };
  }
}

class _ControllerLink extends StatelessWidget {
  const _ControllerLink({required this.state});
  final String? state;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    const k = Key('status.controller');
    return switch (state) {
      'connected' => _Link(
          Icons.settings_input_component_rounded, 'Controller', p.accent,
          key: k),
      'connecting' =>
        _Link(Icons.sync_rounded, 'Controller…', p.textDim, key: k),
      'lost' =>
        _Link(Icons.link_off_rounded, 'Controller lost', p.warn, key: k),
      'off' => _Link(Icons.key_off_rounded, 'Key off', p.textDim, key: k),
      _ => _Link(Icons.link_off_rounded, 'No controller', p.textFaint, key: k),
    };
  }
}
