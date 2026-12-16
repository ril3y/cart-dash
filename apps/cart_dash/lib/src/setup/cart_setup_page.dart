import 'package:cart_setup/cart_setup.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../backend.dart';
import '../dash_controller.dart';
import '../shell/pane.dart';
import 'setup_device_page.dart';
import 'setup_editor_actions.dart';
import 'setup_pack_page.dart';

String setupChargerName(ChargerKind kind) => switch (kind) {
      ChargerKind.none => 'None',
      ChargerKind.lester => 'Lester',
      ChargerKind.external => 'Other charger',
      ChargerKind.bmsManaged => 'BMS-managed',
    };

String cartSetupSummary(CartSetup setup) => [
      '${setupNumber(setup.pack.nominalV)} V ${setupChemistryName(setup.pack.chemistry)}',
      setupChargerName(setup.charger.kind),
      setup.controller.kind == ControllerKind.excar ? 'EXCAR' : 'No controller',
    ].join(' · ');

enum _Panel {
  summary('Cart setup'),
  pack('Battery pack'),
  charger('Charger'),
  controller('Controller'),
  monitor('Battery monitor'),
  relay('Relay box'),
  acc('Head unit / ACC');

  const _Panel(this.title);
  final String title;
}

class CartSetupPage extends StatefulWidget {
  const CartSetupPage({super.key, required this.onBack});
  final VoidCallback onBack;
  @override
  State<CartSetupPage> createState() => _CartSetupPageState();
}

class _CartSetupPageState extends State<CartSetupPage> {
  SetupEditor? _editor;
  DashController? _owner;
  _Panel _panel = _Panel.summary;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final dash = context.dash;
    if (!identical(_owner, dash) ||
        (_editor == null && dash.activeSetup != null)) {
      _editor?.dispose();
      _editor = dash.activeSetup == null ? null : SetupEditor(dash);
      _owner = dash;
    }
  }

  @override
  void dispose() {
    _editor?.dispose();
    super.dispose();
  }

  Future<void> _back() async {
    if (_editor?.busy ?? false) return;
    if (_panel != _Panel.summary) {
      setState(() => _panel = _Panel.summary);
      return;
    }
    if (_editor?.dirty ?? false) {
      final discard = await showDialog<bool>(
        context: context,
        builder: (ctx) => SetupParkedDialog(
          editor: _editor!,
          builder: () => AlertDialog(
            title: const Text('Discard setup changes?'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Keep editing'),
              ),
              FilledButton(
                onPressed: () {
                  if (!_editor!.dash.setupMoving) Navigator.pop(ctx, true);
                },
                child: const Text('Discard'),
              ),
            ],
          ),
        ),
      );
      if (!mounted || discard != true) return;
    }
    widget.onBack();
  }

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    return ListenableBuilder(
        listenable: dash.bus, builder: (context, _) => _page(context, dash));
  }

  Widget _page(BuildContext context, DashController dash) {
    final editor = _editor;
    if (dash.setupMoving) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PaneHeader(title: 'Cart setup', back: true, onBack: widget.onBack),
          Row(children: [
            const Icon(Icons.local_parking),
            const SizedBox(width: 12),
            Expanded(
                child:
                    Text('Park to use Cart setup', style: context.type.body)),
          ]),
        ],
      );
    }
    if (editor == null) {
      return Column(
        children: [
          PaneHeader(title: 'Cart setup', back: true, onBack: widget.onBack),
          Text('Cart setup is unavailable.', style: context.type.body),
        ],
      );
    }
    return ListenableBuilder(
      listenable: editor,
      builder: (context, _) {
        final blocked = editor.busy || editor.restartRequired;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            PaneHeader(title: _panel.title, back: true, onBack: _back),
            if (editor.message case final message?)
              Semantics(
                  liveRegion: true,
                  child: ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 96),
                      child: SingleChildScrollView(
                          child: Text(message, style: context.type.small)))),
            if (editor.stale)
              TextButton(
                key: const Key('setup.reload'),
                onPressed: editor.busy ? null : editor.reload,
                child: const Text('Reload saved setup'),
              ),
            Expanded(
              child: ListView(
                key: ValueKey(_panel),
                children: [
                  if (_panel == _Panel.summary)
                    ..._summary(editor)
                  else if (_panel == _Panel.pack)
                    SetupPackPageBody(editor: editor)
                  else
                    SetupDevicePageBody(
                      editor: editor,
                      page: SetupHardwarePage.values.byName(_panel.name),
                    ),
                  const SizedBox(height: 12),
                  FilledButton(
                    key: const Key('setup.apply'),
                    onPressed: blocked || editor.stale || !editor.dirty
                        ? null
                        : () => editor.apply(context),
                    child: Text(_panel == _Panel.pack ? 'Save' : 'Apply'),
                  ),
                  if (_panel == _Panel.pack) ...[
                    const SizedBox(height: 20),
                    OutlinedButton.icon(
                      key: const Key('setup.replace'),
                      style: OutlinedButton.styleFrom(
                          minimumSize: const Size.fromHeight(72),
                          foregroundColor: context.palette.text,
                          side:
                              BorderSide(color: context.palette.warn, width: 2),
                          textStyle: context.type.body),
                      icon: Icon(Icons.battery_charging_full,
                          color: context.palette.warn),
                      onPressed: blocked || editor.stale
                          ? null
                          : () => editor.apply(context, replacePack: true),
                      label: const Text('I replaced the pack…'),
                    ),
                  ],
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  List<Widget> _summary(SetupEditor editor) {
    final s = editor.draft;
    final dash = context.dash;
    final active = dash.activeSetup!;
    String status(DashDeviceRole role, String selected, String committed) {
      if (selected == 'none') return 'None';
      if (selected != committed) return 'Pending';
      return switch (dash.backend.deviceFor(role)?.state) {
        DashDeviceState.ready => 'Ready',
        DashDeviceState.unsupported => 'Not in this build',
        DashDeviceState.absent => 'None',
        _ => 'Not connected',
      };
    }

    Widget tile(_Panel panel, String kind, String state, IconData icon) =>
        CartTile(
          key: Key('setup.tile.${panel.name}'),
          semanticLabel: panel.title,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          onTap: editor.restartRequired || editor.stale
              ? null
              : () => setState(() => _panel = panel),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 80),
            child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    Icon(icon, color: context.palette.textDim),
                    const SizedBox(width: 10),
                    Expanded(
                        child: Text(panel.title,
                            style: context.type.body
                                .copyWith(fontWeight: FontWeight.w600))),
                    const Icon(Icons.chevron_right),
                  ]),
                  const SizedBox(height: 6),
                  Row(children: [
                    Expanded(child: Text(kind, style: context.type.small)),
                    Chip(label: Text(state, style: context.type.small)),
                  ]),
                ]),
          ),
        );
    final tiles = [
      tile(
        _Panel.pack,
        '${setupNumber(s.pack.nominalV)} V · ${setupChemistryName(s.pack.chemistry)}',
        'Ready',
        Icons.battery_std_outlined,
      ),
      tile(
        _Panel.charger,
        setupChargerName(s.charger.kind),
        status(
          DashDeviceRole.charger,
          s.charger.kind.name,
          active.charger.kind.name,
        ),
        Icons.ev_station_outlined,
      ),
      tile(
        _Panel.controller,
        s.controller.kind == ControllerKind.excar ? 'EXCAR / Tercel' : 'None',
        status(
          DashDeviceRole.controller,
          s.controller.kind.name,
          active.controller.kind.name,
        ),
        Icons.speed,
      ),
      tile(
        _Panel.monitor,
        switch (s.monitor.kind) {
          MonitorKind.bms => 'BMS',
          MonitorKind.shunt => 'Shunt',
          MonitorKind.none => 'None',
        },
        status(
          DashDeviceRole.monitor,
          s.monitor.kind.name,
          active.monitor.kind.name,
        ),
        Icons.monitor_heart_outlined,
      ),
      tile(
        _Panel.relay,
        s.relayBox == RelayBoxKind.battlemesh ? 'BattleMesh' : 'None',
        status(DashDeviceRole.relay, s.relayBox.name, active.relayBox.name),
        Icons.settings_input_component,
      ),
      tile(
          _Panel.acc,
          switch (s.accWiring) {
            AccWiring.followsKey => 'Follows key',
            AccWiring.constant => 'Constant power',
            AccWiring.unknown => 'Unknown',
          },
          s.accWiring != active.accWiring
              ? 'Pending'
              : s.accWiring == AccWiring.unknown
                  ? 'Unset'
                  : 'Configured',
          Icons.power_settings_new),
    ];
    return [
      LayoutBuilder(builder: (context, constraints) {
        const gap = 12.0;
        final width = constraints.maxWidth >= 700
            ? (constraints.maxWidth - gap) / 2
            : constraints.maxWidth;
        return Wrap(spacing: gap, runSpacing: gap, children: [
          for (final tile in tiles) SizedBox(width: width, child: tile),
        ]);
      }),
      const SizedBox(height: 16),
      Wrap(
        spacing: 12,
        children: [
          OutlinedButton(
            key: const Key('setup.export'),
            style: OutlinedButton.styleFrom(
                minimumSize: const Size(160, 52),
                foregroundColor: context.palette.text,
                textStyle: context.type.body),
            onPressed: editor.busy ? null : () => editor.exportSetup(context),
            child: const Text('Export setup'),
          ),
          OutlinedButton(
            key: const Key('setup.import'),
            style: OutlinedButton.styleFrom(
                minimumSize: const Size(160, 52),
                foregroundColor: context.palette.text,
                textStyle: context.type.body),
            onPressed: editor.busy || editor.restartRequired || editor.stale
                ? null
                : () => editor.importSetup(context),
            child: const Text('Import setup'),
          ),
        ],
      ),
    ];
  }
}
