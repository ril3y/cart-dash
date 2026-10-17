import 'package:cart_core/cart_core.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../bus_model.dart';
import '../cart_profile.dart';
import '../dash_controller.dart';
import '../settings.dart';

/// Body colours offered by the picker (white = the render as-is).
const kCartColors = <String, Color>{
  'White': Color(0xFFFFFFFF),
  'Black': Color(0xFF2B2D30),
  'Silver': Color(0xFFB9BEC5),
  'Champagne': Color(0xFFD9C6A3),
  'Red': Color(0xFFC6262E),
  'Blue': Color(0xFF2C5DB8),
  'Green': Color(0xFF2E7D4F),
  'Yellow': Color(0xFFE8C02E),
};

/// Settings: display (day/night, cart colour), sources, lights simulator,
/// release charger, about.
class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return ListView(children: const [
      _DisplaySection(),
      SizedBox(height: 14),
      _VehicleSection(),
      SizedBox(height: 14),
      _SourcesSection(),
      SizedBox(height: 14),
      _AboutSection(),
    ]);
  }
}

class _Section extends StatelessWidget {
  const _Section({required this.title, required this.children});
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => CartPanel(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: context.type.title),
          const SizedBox(height: 10),
          ...children,
        ]),
      );
}

class _Row extends StatelessWidget {
  const _Row({required this.label, this.sub, required this.trailing});
  final String label;
  final String? sub;
  final Widget trailing;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(children: [
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(label, style: context.type.body),
              if (sub != null) Text(sub!, style: context.type.caption),
            ]),
          ),
          const SizedBox(width: 12),
          trailing,
        ]),
      );
}

class _DisplaySection extends StatelessWidget {
  const _DisplaySection();

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final s = context.dash.settings;
    return _Section(title: 'Display', children: [
      _Row(
        label: 'Theme',
        sub: 'Auto: night with the headlights on, or 7 PM to 7 AM',
        trailing: SegmentedButton<ThemeChoice>(
          key: const Key('settings.theme'),
          segments: const [
            ButtonSegment(value: ThemeChoice.auto, label: Text('Auto')),
            ButtonSegment(value: ThemeChoice.day, label: Text('Day')),
            ButtonSegment(value: ThemeChoice.night, label: Text('Night')),
          ],
          selected: {s.theme},
          onSelectionChanged: (v) => s.theme = v.single,
        ),
      ),
      const SizedBox(height: 6),
      Text('Cart colour', style: context.type.body),
      const SizedBox(height: 8),
      Wrap(spacing: 12, runSpacing: 10, children: [
        for (final e in kCartColors.entries)
          Semantics(
            label: e.key,
            selected: s.cartColor.toARGB32() == e.value.toARGB32(),
            button: true,
            child: GestureDetector(
              key: Key('settings.color.${e.key}'),
              onTap: () => s.cartColor = e.value,
              child: Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(
                  color: e.value,
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: s.cartColor.toARGB32() == e.value.toARGB32()
                        ? p.accent
                        : p.line,
                    width: s.cartColor.toARGB32() == e.value.toARGB32() ? 4 : 2,
                  ),
                ),
              ),
            ),
          ),
      ]),
      const SizedBox(height: 10),
      Row(children: [
        Text('Custom hue', style: context.type.caption),
        Expanded(
          child: Slider(
            key: const Key('settings.hue'),
            value: HSVColor.fromColor(s.cartColor).hue,
            max: 359,
            onChanged: (h) =>
                s.cartColor = HSVColor.fromAHSV(1, h, .75, .80).toColor(),
          ),
        ),
        Text(hexColor(s.cartColor), style: context.type.caption),
      ]),
      Text(
          'Recolour tints the body-paint mask from cart-gfx (hood, cowl and '
          'side panels; never the seats or roof). Edges are approximate.',
          style: context.type.caption.copyWith(color: p.textFaint)),
    ]);
  }
}

class _VehicleSection extends StatefulWidget {
  const _VehicleSection();

  @override
  State<_VehicleSection> createState() => _VehicleSectionState();
}

class _VehicleSectionState extends State<_VehicleSection> {
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    final bus = context.bus;
    final b = dash.backend;
    final sim = b.simLights;
    final released = bus.flag(Keys.chargerReleased) ?? b.chargerReleased;
    return _Section(title: 'Cart', children: [
      _Row(
        label: 'Headlights (simulated)',
        sub: sim == null
            ? 'Read from the head unit\'s ILL input'
            : 'Stands in for the head unit\'s ILL input',
        trailing: Switch(
          key: const Key('settings.lights'),
          value: bus.flag(Keys.bodyLights) ?? false,
          onChanged: sim == null ? null : (v) => b.setSimLights(v),
        ),
      ),
      _Row(
        label: 'Release charger',
        sub: 'Drops the charger link so the phone app can connect',
        trailing: Switch(
          key: const Key('settings.release'),
          value: released,
          onChanged: _busy
              ? null
              : (v) async {
                  setState(() => _busy = true);
                  try {
                    await b.setChargerReleased(v);
                  } finally {
                    if (mounted) setState(() => _busy = false);
                  }
                },
        ),
      ),
    ]);
  }
}

class _SourcesSection extends StatefulWidget {
  const _SourcesSection();

  @override
  State<_SourcesSection> createState() => _SourcesSectionState();
}

class _SourcesSectionState extends State<_SourcesSection> {
  SourceConfig? _draft;

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    final current = dash.backend.config;
    final d = _draft ?? current;
    final t = context.type;
    Widget seg<T extends Object>(String key, List<(T, String)> opts, T value,
            void Function(T) set) =>
        SegmentedButton<T>(
          key: Key(key),
          segments: [
            for (final (v, l) in opts) ButtonSegment(value: v, label: Text(l)),
          ],
          selected: {value},
          onSelectionChanged: (v) => setState(() => set(v.single)),
        );
    final changed = d.toString() != current.toString();
    return _Section(title: 'Sources', children: [
      _Row(
        label: 'Controller',
        sub:
            'Bridge = tools/excar_tcp_bridge.py on ${d.bridgeHost}:${d.bridgePort}',
        trailing: seg<SourceMode>(
            'settings.excar',
            const [
              (SourceMode.sim, 'Sim'),
              (SourceMode.replay, 'Replay'),
              (SourceMode.bridge, 'Bridge'),
            ],
            d.excar,
            (v) => _draft = d.copyWith(excar: v)),
      ),
      _Row(
        label: 'Charger',
        sub: 'Live BLE is not wired into this build yet',
        trailing: seg<SourceMode>(
            'settings.charger',
            const [(SourceMode.sim, 'Sim'), (SourceMode.live, 'Live')],
            d.charger,
            (v) => _draft = d.copyWith(charger: v)),
      ),
      _Row(
        label: 'Simulator scenario',
        trailing: seg<SimScenario>(
            'settings.scenario',
            const [
              (SimScenario.drive, 'Drive'),
              (SimScenario.charging, 'Charging')
            ],
            d.scenario,
            (v) => _draft = d.copyWith(scenario: v)),
      ),
      Row(children: [
        Expanded(
          child: Text(dash.sourceError ?? 'Now: ${_describe(current)}',
              key: const Key('settings.sourceStatus'),
              style: t.caption.copyWith(
                  color:
                      dash.sourceError != null ? context.palette.warn : null)),
        ),
        FilledButton(
          key: const Key('settings.applySources'),
          onPressed: changed
              ? () async {
                  await dash.applySources(d);
                  if (mounted) setState(() => _draft = null);
                }
              : null,
          child: const Text('Apply'),
        ),
      ]),
    ]);
  }

  static String _describe(SourceConfig c) =>
      'controller ${c.excar.name}, charger ${c.charger.name}, '
      'scenario ${c.scenario.name}';
}

class _AboutSection extends StatelessWidget {
  const _AboutSection();

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final dash = context.dash;
    return _Section(title: 'About', children: [
      Text('Cart Dash 0.1.0 · M0 (simulators, no hardware)', style: t.small),
      Text('Cart: ${dash.profile.name}', style: t.small),
      Text(
          'Read-only: the dash never writes to the motor controller. Charger '
          'commands are start, stop and equalize only, each confirmed by a '
          'hold; in this build they are logged, not sent.',
          style: t.caption),
      const SizedBox(height: 6),
      Text(
          'Art: cart-gfx renders (ComfyUI). Font: Inter, SIL Open Font '
          'License 1.1. Icons: Material Symbols.',
          style: t.caption),
      Text(
          'Not affiliated with or endorsed by the makers of the cart, its '
          'controller or its charger.',
          style: t.caption),
    ]);
  }
}
