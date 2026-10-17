import 'dart:async';

import 'package:cart_core/cart_core.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../bus_model.dart';
import '../dash_controller.dart';

/// 40 px strip (spec 6.3): clock, lights, charger link, controller link,
/// active-limit chip, faults and alarms, source-mode badge. On screen while
/// driving, so every text is >= 24 px (spec 7.1); while moving the link
/// labels collapse to their icons to leave room for the limit chip.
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
    final compact = bus.moving;
    final limit = bus.text(Keys.ctrlLimitReason);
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
            otherClient: bus.flag(Keys.chargerOtherClient) ?? false,
            compact: compact),
        const SizedBox(width: 18),
        _ControllerLink(state: bus.text(Keys.ctrlLink), compact: compact),
        const SizedBox(width: 18),
        if (limit != null) ...[
          LimitChip(
              key: const Key('status.limit'),
              reason: limit,
              stale: bus.stale(Keys.ctrlLimitReason),
              dense: true),
          const SizedBox(width: 10),
        ],
        if (faults > 0) ...[
          StatusChip(
              key: const Key('status.faults'),
              label: '$faults fault${faults == 1 ? '' : 's'}',
              icon: Icons.error_rounded,
              tone: ChipTone.fault,
              dense: true),
          const SizedBox(width: 10),
        ],
        if (alarms > 0)
          StatusChip(
              key: const Key('status.alarms'),
              label: '$alarms alarm${alarms == 1 ? '' : 's'}',
              icon: Icons.warning_amber_rounded,
              tone: ChipTone.warn,
              dense: true),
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
  const _Link(this.icon, this.label, this.color,
      {super.key, this.compact = false});
  final IconData icon;
  final String label;
  final Color color;

  /// Icon only (while moving); the label stays as the semantics label.
  final bool compact;

  @override
  Widget build(BuildContext context) => Semantics(
        label: label,
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 24, color: color),
          if (!compact) ...[
            const SizedBox(width: 6),
            Text(label,
                style: context.type.label.copyWith(color: color, height: 1.1)),
          ],
        ]),
      );
}

class _ChargerLink extends StatelessWidget {
  const _ChargerLink(
      {required this.state, required this.otherClient, this.compact = false});
  final String? state;
  final bool otherClient;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    const k = Key('status.charger');
    if (otherClient) {
      return _Link(Icons.phonelink_ring_rounded, 'Charger: phone', p.warn,
          key: k, compact: compact);
    }
    return switch (state) {
      'ready' => _Link(Icons.bluetooth_connected_rounded, 'Charger', p.accent,
          key: k, compact: compact),
      'connecting' || 'reconnecting' => _Link(
          Icons.bluetooth_searching_rounded, 'Charger…', p.textDim,
          key: k, compact: compact),
      'released' => _Link(
          Icons.bluetooth_disabled_rounded, 'Charger released', p.textDim,
          key: k, compact: compact),
      _ => _Link(Icons.bluetooth_rounded, 'No charger', p.textFaint,
          key: k, compact: compact),
    };
  }
}

class _ControllerLink extends StatelessWidget {
  const _ControllerLink({required this.state, this.compact = false});
  final String? state;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    const k = Key('status.controller');
    return switch (state) {
      'connected' => _Link(
          Icons.settings_input_component_rounded, 'Controller', p.accent,
          key: k, compact: compact),
      'connecting' => _Link(Icons.sync_rounded, 'Controller…', p.textDim,
          key: k, compact: compact),
      'lost' => _Link(Icons.link_off_rounded, 'Controller lost', p.warn,
          key: k, compact: compact),
      'off' => _Link(Icons.key_off_rounded, 'Key off', p.textDim,
          key: k, compact: compact),
      _ => _Link(Icons.link_off_rounded, 'No controller', p.textFaint,
          key: k, compact: compact),
    };
  }
}
