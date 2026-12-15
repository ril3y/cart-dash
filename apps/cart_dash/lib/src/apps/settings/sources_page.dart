// Settings › Data sources, with the developer adb switch.
part of '../settings_app.dart';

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
    String? unavailable(DashDeviceRole role) {
      final device = dash.backend.deviceFor(role);
      if (device?.state == DashDeviceState.absent) return 'Not on this cart';
      if (role == DashDeviceRole.charger &&
          device != null &&
          device.kind != 'lester') {
        return 'Not in this build';
      }
      return null;
    }

    final controller = unavailable(DashDeviceRole.controller);
    final charger = unavailable(DashDeviceRole.charger);
    final relay = unavailable(DashDeviceRole.relay);
    Widget seg<T extends Object>(
            String key, List<(T, String)> opts, T value, void Function(T) set,
            {bool enabled = true}) =>
        SegmentedButton<T>(
          key: Key(key),
          showSelectedIcon: false,
          segments: [
            for (final (v, l) in opts) ButtonSegment(value: v, label: Text(l)),
          ],
          selected: {value},
          onSelectionChanged:
              enabled ? (v) => setState(() => set(v.single)) : null,
        );
    final changed = d.toString() != current.toString();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _Row(
        label: 'Controller',
        sub: controller ??
            'Live = the FTDI cable on the head unit; Bridge = '
                'tools/excar_tcp_bridge.py on ${d.bridgeHost}:${d.bridgePort}',
        child: seg<SourceMode>(
            'settings.excar',
            const [
              (SourceMode.sim, 'Sim'),
              (SourceMode.replay, 'Replay'),
              (SourceMode.bridge, 'Bridge'),
              (SourceMode.live, 'Live'),
            ],
            d.excar,
            (v) => _draft = d.copyWith(excar: v),
            enabled: controller == null),
      ),
      _Row(
        label: 'Charger',
        sub: charger ?? 'Live = the Lester charger over Bluetooth',
        child: seg<SourceMode>(
            'settings.charger',
            const [(SourceMode.sim, 'Sim'), (SourceMode.live, 'Live')],
            d.charger,
            (v) => _draft = d.copyWith(charger: v),
            enabled: charger == null),
      ),
      _Row(
        label: 'Relay box',
        sub: relay ??
            'Accessories and the mesh radio. Live = the box on the head '
                "unit's USB; Sim = a scripted box with six relays",
        child: seg<RelayMode>(
            'settings.relay',
            const [
              (RelayMode.off, 'Off'),
              (RelayMode.sim, 'Sim'),
              (RelayMode.live, 'Live'),
            ],
            d.relay,
            (v) => _draft = d.copyWith(relay: v),
            enabled: relay == null),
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
          onPressed: changed && !dash.switchingSources
              ? () async {
                  await dash.applySources(d);
                  if (mounted && dash.sourceError == null) {
                    setState(() => _draft = null);
                  }
                }
              : null,
          child: const Text('Apply'),
        ),
      ]),
    ]);
  }

  static String _describe(SourceConfig c) =>
      'controller ${c.excar.name}, charger ${c.charger.name}, '
      'scenario ${c.scenario.name}, relay box ${c.relay.name}';
}

String _sourceWord(SourceMode m) => switch (m) {
      SourceMode.live => 'live',
      SourceMode.bridge => 'live (bridge)',
      SourceMode.sim => 'simulated',
      SourceMode.replay => 'replay',
    };

/// Developer: keep adb on (AdbKeeper.kt). The K706 firmware turns adb off at
/// every key-on; with WRITE_SECURE_SETTINGS granted over adb, Cart Dash puts
/// it back. Hidden where the head unit has no [AdbKeeper] (off Android).
class _AdbSection extends StatefulWidget {
  const _AdbSection();

  @override
  State<_AdbSection> createState() => _AdbSectionState();
}

class _AdbSectionState extends State<_AdbSection> {
  late final AdbKeeper? _keeper = DashScope.read(context).headUnit?.adbKeeper();
  AdbStatus? _status;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
  }

  Future<void> _refresh() async {
    final keeper = _keeper;
    if (keeper == null) return;
    final s = await keeper.status();
    if (mounted) setState(() => _status = s);
  }

  Future<void> _set(bool on) async {
    setState(() => _busy = true);
    try {
      final s = await _keeper?.setKeepOn(on);
      if (mounted) setState(() => _status = s);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_keeper == null) return const SizedBox.shrink();
    final s = _status;
    final String sub;
    if (s == null) {
      sub = 'Checking…';
    } else if (!s.granted) {
      sub = 'Needs a one-time grant over adb: pm grant '
          'com.ril3y.cartdash.cart_dash '
          'android.permission.WRITE_SECURE_SETTINGS';
    } else {
      final port = s.tcpPort == null ? '' : ' · wireless port ${s.tcpPort}';
      sub = 'adb is ${s.adbOn ? 'on' : 'off'}$port. Puts adb back on when '
          'the head unit turns it off at key-on.';
    }
    return CartTile(
      padding: const EdgeInsets.fromLTRB(20, 16, 12, 16),
      onTap: (s?.granted ?? false) && !_busy ? () => _set(!s!.keepOn) : null,
      child: _SwitchRow(
        label: 'Keep adb on',
        sub: sub,
        toggle: Switch(
          key: const Key('settings.keepAdb'),
          value: s?.keepOn ?? false,
          onChanged: (s?.granted ?? false) && !_busy ? _set : null,
        ),
      ),
    );
  }
}

/// Make Cart Dash the home screen, without adb (LauncherChannel.kt). Opens
/// the firmware's own launcher picker on QF (which keeps the choice across a
/// reboot) or Android's default-home chooser; the app cannot set it itself.
/// Hidden once Cart Dash is the home, where the unit offers no chooser, or
/// off Android (no [LauncherSetup]).
class _LauncherSection extends StatefulWidget {
  const _LauncherSection();

  @override
  State<_LauncherSection> createState() => _LauncherSectionState();
}

class _LauncherSectionState extends State<_LauncherSection> {
  late final LauncherSetup? _launcher =
      DashScope.read(context).headUnit?.launcherSetup();
  LauncherState? _state;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
  }

  Future<void> _refresh() async {
    final s = await _launcher?.status();
    if (mounted) setState(() => _state = s);
  }

  Future<void> _prompt() async {
    setState(() => _busy = true);
    try {
      await _launcher?.prompt();
    } finally {
      if (mounted) setState(() => _busy = false);
      await _refresh();
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = _state;
    // Nothing to show off Android, before the first status, once Cart Dash is
    // the home, or where the unit has no chooser to open.
    if (_launcher == null || s == null || s.isDefault || !s.canPrompt) {
      return const SizedBox.shrink();
    }
    final t = context.type;
    final sub = s.mechanism == 'qf'
        ? "Opens the head unit's launcher picker — choose Cart Dash. The "
            'choice is kept, so it stays after a reboot.'
        : "Opens Android's default-home chooser — pick Cart Dash.";
    return Padding(
      padding: const EdgeInsets.only(bottom: 24),
      child: CartTile(
        padding: const EdgeInsets.fromLTRB(20, 16, 12, 16),
        onTap: _busy ? null : _prompt,
        semanticLabel: 'Use Cart Dash as the home screen',
        child: Row(children: [
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Use Cart Dash as the home screen',
                  style: t.body.copyWith(fontWeight: FontWeight.w600)),
              Text(sub, style: t.caption),
            ]),
          ),
          const SizedBox(width: 12),
          const Icon(Icons.chevron_right),
        ]),
      ),
    );
  }
}
