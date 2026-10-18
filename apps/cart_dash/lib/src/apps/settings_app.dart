import 'package:cart_core/cart_core.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../bus_model.dart';
import '../cart_profile.dart';
import '../dash_controller.dart';
import '../settings.dart';
import '../shell/pane.dart';
import '../wifi/wifi_page.dart';
import '../wifi/wifi_source.dart';
import 'faults_page.dart';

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

/// Settings (parked only): a list of pages (Faults first, with the active
/// count; Display; Home; Charger; Data sources; About). The status-bar fault
/// icon opens Faults directly.
class SettingsPane extends StatelessWidget {
  const SettingsPane({super.key});

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    void back() => dash.openSettings();
    return switch (dash.settingsPage) {
      'faults' => FaultsPage(onBack: back),
      'wifi' when dash.wifi != null => WifiPage(wifi: dash.wifi!, onBack: back),
      'display' =>
        _Page(title: 'Display', onBack: back, child: const _DisplaySection()),
      'home' => _Page(title: 'Home', onBack: back, child: const _HomeSection()),
      'charger' =>
        _Page(title: 'Charger', onBack: back, child: const _ChargerSection()),
      'sources' => _Page(
          title: 'Data sources', onBack: back, child: const _SourcesSection()),
      'about' =>
        _Page(title: 'About', onBack: back, child: const _AboutSection()),
      _ => const _Root(),
    };
  }
}

class _Root extends StatelessWidget {
  const _Root();

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final dash = context.dash;
    final bus = context.bus;
    final faults = bus.list(Keys.faultCodes).length;
    final alarms = bus.list(Keys.alarmCodes).length;
    final active = [
      if (faults > 0) '$faults fault${faults == 1 ? '' : 's'}',
      if (alarms > 0) '$alarms alarm${alarms == 1 ? '' : 's'}',
    ].join(' · ');
    final released =
        bus.flag(Keys.chargerReleased) ?? dash.backend.chargerReleased;
    final c = dash.backend.config;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const PaneHeader(title: 'Settings'),
      const SizedBox(height: 8),
      _Entry('faults', Icons.report_gmailerrorred_rounded, 'Faults',
          value: active.isEmpty ? 'None active' : active,
          valueColor: faults > 0 ? p.fault : (alarms > 0 ? p.warn : null)),
      if (dash.wifi != null)
        ValueListenableBuilder<WifiState>(
          valueListenable: dash.wifi!.state,
          builder: (context, w, _) => _Entry(
              'wifi', Icons.wifi_rounded, 'Wi-Fi',
              value: !w.enabled ? 'Off' : (w.ssid ?? 'Not connected')),
        ),
      _Entry('display', Icons.contrast_rounded, 'Display',
          value: switch (dash.settings.theme) {
            ThemeChoice.auto => 'Auto',
            ThemeChoice.day => 'Day',
            ThemeChoice.night => 'Night',
          }),
      _Entry('home', Icons.dashboard_customize_outlined, 'Home',
          value: switch (dash.homeLayout.visible.length) {
            1 => '1 widget',
            final n => '$n widgets',
          }),
      _Entry('charger', Icons.ev_station_rounded, 'Charger',
          value: released ? 'Released' : null),
      _Entry('sources', Icons.sensors_rounded, 'Data sources',
          value: c.excar == c.charger
              ? _mode(c.excar)
              : '${_mode(c.excar)} · ${_mode(c.charger)}'),
      _Entry('about', Icons.info_outline_rounded, 'About'),
    ]);
  }

  static String _mode(SourceMode m) => switch (m) {
        SourceMode.sim => 'Simulated',
        SourceMode.replay => 'Replay',
        SourceMode.bridge => 'Bridge',
        SourceMode.live => 'Live',
      };
}

class _Entry extends StatelessWidget {
  const _Entry(this.page, this.icon, this.label, {this.value, this.valueColor});
  final String page;
  final IconData icon;
  final String label;
  final String? value;
  final Color? valueColor;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: CartTile(
        key: Key('settings.page.$page'),
        semanticLabel: label,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        onTap: () => context.dashRead.openSettings(page),
        child: SizedBox(
          height: 68,
          child: Row(children: [
            Icon(icon, size: 28, color: p.text),
            const SizedBox(width: 16),
            Expanded(
              child: Text(label,
                  style: t.body.copyWith(fontWeight: FontWeight.w600)),
            ),
            if (value != null)
              Text(value!,
                  key: Key('settings.page.$page.value'),
                  style: t.small.copyWith(
                      color: valueColor ?? p.textDim,
                      fontWeight: valueColor == null
                          ? FontWeight.w500
                          : FontWeight.w700)),
            const SizedBox(width: 6),
            Icon(Icons.chevron_right_rounded, size: 30, color: p.textFaint),
          ]),
        ),
      ),
    );
  }
}

class _Page extends StatelessWidget {
  const _Page({required this.title, required this.onBack, required this.child});
  final String title;
  final VoidCallback onBack;
  final Widget child;

  @override
  Widget build(BuildContext context) =>
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        PaneHeader(title: title, back: true, onBack: onBack),
        const SizedBox(height: 8),
        Expanded(child: ListView(children: [child])),
      ]);
}

/// A setting: label (and note) above, its control below, full width.
class _Row extends StatelessWidget {
  const _Row({required this.label, this.sub, required this.child});
  final String label;
  final String? sub;
  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 22),
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(label,
              style: context.type.body.copyWith(fontWeight: FontWeight.w600)),
          if (sub != null) Text(sub!, style: context.type.caption),
          const SizedBox(height: 10),
          child,
        ]),
      );
}

/// A setting with a switch on the right.
class _SwitchRow extends StatelessWidget {
  const _SwitchRow({required this.label, this.sub, required this.toggle});
  final String label;
  final String? sub;
  final Widget toggle;

  @override
  Widget build(BuildContext context) => Padding(
        padding: EdgeInsets.zero,
        child: Row(children: [
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(label,
                  style:
                      context.type.body.copyWith(fontWeight: FontWeight.w600)),
              if (sub != null) Text(sub!, style: context.type.caption),
            ]),
          ),
          const SizedBox(width: 12),
          toggle,
        ]),
      );
}

class _DisplaySection extends StatelessWidget {
  const _DisplaySection();

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final s = context.dash.settings;
    bool sel(Color c) => s.cartColor.toARGB32() == c.toARGB32();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _Row(
        label: 'Cart name',
        sub: 'Shown at the top of the screen',
        child: TextFormField(
          key: const Key('settings.cartName'),
          initialValue: s.cartName ?? context.dash.profile.wordmark,
          textCapitalization: TextCapitalization.words,
          maxLength: 24,
          onFieldSubmitted: (v) => s.cartName = v,
          onChanged: (v) => s.cartName = v,
        ),
      ),
      _Row(
        label: 'Theme',
        sub: 'Auto: night with the headlights on, or 7 PM to 7 AM',
        child: SegmentedButton<ThemeChoice>(
          key: const Key('settings.theme'),
          showSelectedIcon: false,
          segments: const [
            ButtonSegment(value: ThemeChoice.auto, label: Text('Auto')),
            ButtonSegment(value: ThemeChoice.day, label: Text('Day')),
            ButtonSegment(value: ThemeChoice.night, label: Text('Night')),
          ],
          selected: {s.theme},
          onSelectionChanged: (v) => s.theme = v.single,
        ),
      ),
      _Row(
        label: 'Cart colour',
        sub: 'Tints the body paint on the stage (never the seats or roof)',
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Wrap(children: [
            for (final e in kCartColors.entries)
              Semantics(
                label: e.key,
                selected: sel(e.value),
                button: true,
                child: GestureDetector(
                  key: Key('settings.color.${e.key}'),
                  behavior: HitTestBehavior.opaque,
                  onTap: () => s.cartColor = e.value,
                  child: SizedBox(
                    width: 64,
                    height: 64,
                    child: Center(
                      child: Container(
                        width: 54,
                        height: 54,
                        padding: const EdgeInsets.all(4),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(
                              color:
                                  sel(e.value) ? p.accent : Colors.transparent,
                              width: 3),
                        ),
                        child: Container(
                          decoration: BoxDecoration(
                            color: e.value,
                            shape: BoxShape.circle,
                            border: Border.all(color: p.line, width: 1.5),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ]),
          const SizedBox(height: 10),
          Row(children: [
            Text('Custom', style: context.type.caption),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Slider(
                  key: const Key('settings.hue'),
                  value: HSVColor.fromColor(s.cartColor).hue,
                  max: 359,
                  onChanged: (h) =>
                      s.cartColor = HSVColor.fromAHSV(1, h, .75, .80).toColor(),
                ),
              ),
            ),
            Text(hexColor(s.cartColor), style: context.type.caption),
          ]),
        ]),
      ),
    ]);
  }
}

class _ChargerSection extends StatefulWidget {
  const _ChargerSection();

  @override
  State<_ChargerSection> createState() => _ChargerSectionState();
}

class _ChargerSectionState extends State<_ChargerSection> {
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    final bus = context.bus;
    final b = dash.backend;
    final released = bus.flag(Keys.chargerReleased) ?? b.chargerReleased;
    Future<void> set(bool v) async {
      setState(() => _busy = true);
      try {
        await b.setChargerReleased(v);
      } finally {
        if (mounted) setState(() => _busy = false);
      }
    }

    return CartTile(
      padding: const EdgeInsets.fromLTRB(20, 16, 12, 16),
      onTap: _busy ? null : () => set(!released),
      child: _SwitchRow(
        label: 'Release charger',
        sub: 'Drops the charger link so the phone app can connect',
        toggle: Switch(
          key: const Key('settings.release'),
          value: released,
          onChanged: _busy ? null : set,
        ),
      ),
    );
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
          showSelectedIcon: false,
          segments: [
            for (final (v, l) in opts) ButtonSegment(value: v, label: Text(l)),
          ],
          selected: {value},
          onSelectionChanged: (v) => setState(() => set(v.single)),
        );
    final changed = d.toString() != current.toString();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _Row(
        label: 'Controller',
        sub:
            'Bridge = tools/excar_tcp_bridge.py on ${d.bridgeHost}:${d.bridgePort}',
        child: seg<SourceMode>(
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
        sub: 'Live = the Lester charger over Bluetooth',
        child: seg<SourceMode>(
            'settings.charger',
            const [(SourceMode.sim, 'Sim'), (SourceMode.live, 'Live')],
            d.charger,
            (v) => _draft = d.copyWith(charger: v)),
      ),
      _Row(
        label: 'Simulator scenario',
        child: seg<SimScenario>(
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
        const SizedBox(width: 12),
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
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Cart Dash 0.1.0 · M0 (simulators, no hardware)',
          style: t.body.copyWith(fontWeight: FontWeight.w600)),
      Text('Cart: ${dash.profile.name}', style: t.small),
      const SizedBox(height: 14),
      Text(
          'Read-only: the dash never writes to the motor controller. Charger '
          'commands are start, stop and equalize only, each confirmed by a '
          'hold on the Charging page; in this build they are logged, not '
          'sent.',
          style: t.small),
      const SizedBox(height: 10),
      Text(
          'Art: cart-gfx renders (ComfyUI), stand-ins. Font: Montserrat, SIL '
          'Open Font License 1.1. Icons: Material Symbols.',
          style: t.small),
      const SizedBox(height: 10),
      Text(
          'Not affiliated with or endorsed by the makers of the cart, its '
          'controller or its charger.',
          style: t.small),
    ]);
  }
}

class _HomeSection extends StatelessWidget {
  const _HomeSection();

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    final n = dash.homeLayout.visible.length;
    return _Row(
      label: 'Widgets',
      sub: '$n on Home. You can also long-press Home to edit it.',
      child: TextButton(
        key: const Key('settings.home.edit'),
        style: TextButton.styleFrom(minimumSize: const Size(64, 64)),
        onPressed: dash.editHome,
        child: const Text('Edit widgets'),
      ),
    );
  }
}
