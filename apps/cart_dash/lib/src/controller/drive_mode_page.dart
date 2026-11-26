import 'dart:async';

import 'package:cart_core/cart_core.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../dash_controller.dart';

/// Controller › Mode: Chill, Standard, Sport and Ludicrous. Shows what the
/// controller is in (a fresh read), and changes it only after the owner
/// confirms, with the cart stopped, park brake on and pedal released
/// (docs/specs/2026-11-26-drive-modes.md, section 10). In a read-only build
/// (the default) the mode is shown and the buttons are off.
class DriveModePage extends StatefulWidget {
  const DriveModePage({super.key});

  @override
  State<DriveModePage> createState() => _DriveModePageState();
}

/// One line per mode for the buttons.
const Map<DriveMode, String> kDriveModeBlurb = {
  DriveMode.chill: 'Gentle pedal and a slower ramp; same top speed',
  DriveMode.standard: "The controller's own tune (recorded baseline)",
  DriveMode.sport: 'Quicker pedal and ramp; 30 mph cap',
  DriveMode.ludicrous:
      'Sharpest pedal and ramp; 30 mph cap. Needs a LiFePO4 pack to make a '
          'real difference (the flooded pack limits power)',
};

class _DriveModePageState extends State<DriveModePage> {
  DriveModeService? _svc;
  StreamSubscription<DriveModeState>? _sub;
  DriveModeState? _state;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final svc = DriveModeScope.of(context);
    if (identical(svc, _svc)) return;
    unawaited(_sub?.cancel());
    _svc = svc;
    if (svc == null) return;
    _state = svc.state;
    _sub = svc.changes.listen((s) {
      if (mounted) setState(() => _state = s);
    });
    unawaited(svc.refresh());
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    super.dispose();
  }

  bool get _canChange => switch (_state) {
        DriveModeVerified() => true,
        _ => false,
      };

  DriveMode? get _current => switch (_state) {
        DriveModeVerified(:final mode) => mode,
        DriveModeUnavailable(:final mode) => mode,
        _ => null,
      };

  Future<void> _choose(DriveMode m) async {
    final svc = _svc;
    if (svc == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        key: const Key('mode.confirm'),
        title: Text('Change to ${m.label}?'),
        content: Text('${kDriveModeBlurb[m]}.\n\n'
            'The cart must be stopped, with the park brake on, the pedal '
            'released and the throttle switch off. Cart Dash writes the '
            "throttle curve, ramp and speed cap to the controller's working "
            'memory (never its saved settings) and checks every value it '
            'writes. If a change fails part-way it puts the old values back '
            'only while that is still safe; otherwise the controller may hold '
            'mixed settings and Cart Dash blocks further changes. Whether '
            'turning the key off restores the factory tune is not yet '
            'verified.'),
        actions: [
          TextButton(
              key: const Key('mode.cancel'),
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel')),
          FilledButton(
              key: const Key('mode.go'),
              onPressed: () => Navigator.pop(context, true),
              child: Text('Change to ${m.label}')),
        ],
      ),
    );
    if (ok ?? false) await svc.apply(m);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final s = _state;
    final (String headline, String? detail, Color tone) = switch (s) {
      null => ('Not available', null, p.textDim),
      DriveModeVerified(:final mode, :final note) => (mode.label, note, p.text),
      DriveModeUnavailable(:final reason, :final mode) => (
          mode?.label ?? 'Unknown',
          'Changes unavailable: $reason',
          p.textDim
        ),
      DriveModeUnknownTune() => (
          'Unknown tune',
          'The controller holds settings that match no mode. Cart Dash '
              'leaves them alone.',
          p.warn
        ),
      DriveModeApplying(:final label) => ('Changing to $label…', null, p.text),
      DriveModeProbe(:final note) => (
          'Probe (parked test)',
          'Standard with the half-pedal point at 36 % instead of 35 %. Only '
              "the test's restore command changes it back."
              '${note == null ? '' : ' $note'}',
          p.warn
        ),
      DriveModeMixed(:final reason) => (
          'Mixed settings',
          '$reason. The controller may hold a mix of settings; changes '
              'stay blocked until a read matches a mode again.',
          p.warn
        ),
    };
    final current = _current;
    return ListView(children: [
      Row(children: [
        Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Drive mode', style: t.label),
            const SizedBox(height: 4),
            Text(headline,
                key: const Key('mode.headline'),
                style: t.title.copyWith(color: tone)),
            if (detail != null) ...[
              const SizedBox(height: 4),
              Text(detail,
                  key: const Key('mode.detail'),
                  style: t.small.copyWith(color: p.textDim)),
            ],
          ]),
        ),
        IconButton(
          key: const Key('mode.refresh'),
          tooltip: 'Read again',
          onPressed: _svc == null ? null : () => unawaited(_svc!.refresh()),
          icon: const Icon(Icons.refresh_rounded),
        ),
      ]),
      const SizedBox(height: 16),
      for (final m in DriveMode.values)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: _ModeButton(
            mode: m,
            selected: m == current,
            enabled: _canChange && m != current,
            onTap: () => _choose(m),
          ),
        ),
    ]);
  }
}

class _ModeButton extends StatelessWidget {
  const _ModeButton({
    required this.mode,
    required this.selected,
    required this.enabled,
    required this.onTap,
  });
  final DriveMode mode;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    return OutlinedButton(
      key: Key('mode.${mode.name}'),
      onPressed: enabled ? onTap : null,
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        side: BorderSide(
            color: selected ? p.accent : p.line, width: selected ? 2 : 1),
        alignment: Alignment.centerLeft,
      ),
      child: Row(children: [
        Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(mode.label, style: t.body.copyWith(color: p.text)),
            const SizedBox(height: 2),
            Text(kDriveModeBlurb[mode]!,
                style: t.small.copyWith(color: p.textDim)),
          ]),
        ),
        if (selected) Icon(Icons.check_circle_rounded, color: p.accent),
      ]),
    );
  }
}
