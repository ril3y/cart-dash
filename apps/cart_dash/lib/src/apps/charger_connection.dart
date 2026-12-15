import 'package:cart_ble/cart_ble.dart';
import 'package:cart_core/cart_core.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../bus_model.dart';
import '../dash_controller.dart';
import '../setup/apply_result.dart';
import '../setup/charger_selection.dart';
import '../shell/pane.dart';

/// How the charger link reads in one line, and whether it is a problem.
({String text, bool problem}) chargerLinkStatus({
  required bool simulated,
  required bool released,
  required String? link,
  required BleAdapter? adapter,
  required String? chargerName,
  String? note,
}) {
  // A stored name can be blank (an older build saved ""): treat it as none.
  final known = chargerName != null && chargerName.trim().isNotEmpty;
  final name = known ? chargerName : 'the charger';
  if (simulated) return (text: 'Simulated charger', problem: false);
  if (released) {
    return (text: 'Released so the phone can connect', problem: false);
  }
  switch (adapter) {
    case BleAdapter.unauthorized:
      return (
        text: 'Bluetooth permission is off for Cart Dash (System Settings › '
            'Privacy & Security › Bluetooth)',
        problem: true
      );
    case BleAdapter.off:
      return (text: 'Bluetooth is off', problem: true);
    case BleAdapter.unsupported:
      return (text: 'This device has no Bluetooth LE', problem: true);
    case BleAdapter.locationOff:
      return (text: 'Turn on Location to scan for the charger', problem: true);
    case BleAdapter.unknown:
    case BleAdapter.ready:
    case null:
      break;
  }
  return switch (link) {
    'ready' => (text: 'Connected to $name', problem: false),
    'connecting' => (
        text: !known ? 'Looking for the charger…' : 'Connecting to $name…',
        problem: false
      ),
    'reconnecting' => (
        text: note ?? 'Not connected to $name; retrying',
        problem: true
      ),
    _ => (text: note ?? 'Not connected', problem: note != null),
  };
}

/// One line at the top of Charging: the link status and a way into
/// [ChargerConnectionView].
class ChargerLinkRow extends StatelessWidget {
  const ChargerLinkRow({super.key, required this.onOpen});
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    final ble = dash.chargerBle;
    final body = ble == null
        ? _row(context, dash, null)
        : ListenableBuilder(
            listenable: ble, builder: (context, _) => _row(context, dash, ble));
    return body;
  }

  Widget _row(BuildContext context, DashController dash, ChargerBle? ble) {
    final p = context.palette;
    final t = context.type;
    final bus = context.bus;
    final config = dash.backend.config;
    final s = chargerLinkStatus(
      simulated: config.charger == SourceMode.sim,
      released: bus.flag(Keys.chargerReleased) ?? false,
      link: bus.text(Keys.chargerLink),
      adapter: ble?.adapter,
      chargerName: ble?.chosenName,
      note: ble?.note,
    );
    final ok = bus.text(Keys.chargerLink) == 'ready';
    return InkWell(
      key: const Key('charging.link'),
      onTap: onOpen,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(children: [
          // Connected and fine: just the green plug; words only when there is
          // something to say (connecting, retrying, a problem, simulated).
          if (ok && !s.problem) ...[
            Icon(Icons.power_rounded,
                key: const Key('charging.link.ok'),
                size: 26,
                color: p.charge,
                semanticLabel: s.text),
            const Spacer(),
          ] else ...[
            Icon(Icons.bluetooth_rounded,
                size: 24, color: s.problem ? p.warn : p.textDim),
            const SizedBox(width: 10),
            Expanded(
              child: Text(s.text,
                  key: const Key('charging.link.status'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.small.copyWith(color: s.problem ? p.warn : p.text)),
            ),
          ],
          Text('Connection', style: t.caption),
          Icon(Icons.chevron_right_rounded, color: p.textFaint, size: 26),
        ]),
      ),
    );
  }
}

/// Charging › Connection: Bluetooth state, the chosen charger, Scan with
/// every nearby device, Connect / Retry / Release / Forget.
class ChargerConnectionView extends StatefulWidget {
  const ChargerConnectionView({super.key, required this.onBack});
  final VoidCallback onBack;

  @override
  State<ChargerConnectionView> createState() => _ChargerConnectionViewState();
}

class _ChargerConnectionViewState extends State<ChargerConnectionView> {
  bool _choosing = false;
  String? _selectionError;

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    final ble = dash.chargerBle;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      PaneHeader(
          title: 'Charger connection', back: true, onBack: widget.onBack),
      Expanded(
        // Under the HUD, full width (not a strip beside it all the way
        // down).
        child: HudAvoid(
          mode: HudAvoidMode.below,
          child: ble == null
              ? _noBle(context, dash)
              : ListenableBuilder(
                  listenable: ble,
                  builder: (context, _) => _body(context, dash, ble)),
        ),
      ),
    ]);
  }

  Widget _noBle(BuildContext context, DashController dash) => ListView(
        children: [
          if (dash.backend.config.charger == SourceMode.sim)
            Text(
                'The charger is simulated. Choose Live under Settings › '
                'Sources to use the real charger.',
                style: context.type.body),
        ],
      );

  Widget _body(BuildContext context, DashController dash, ChargerBle ble) {
    final p = context.palette;
    final t = context.type;
    final bus = context.bus;
    final backend = dash.backend;
    final simulated = backend.config.charger == SourceMode.sim;
    final released = bus.flag(Keys.chargerReleased) ?? false;
    final s = chargerLinkStatus(
      simulated: simulated,
      released: released,
      link: bus.text(Keys.chargerLink),
      adapter: ble.adapter,
      chargerName: ble.chosenName,
      note: ble.note,
    );
    Future<void> choose(NearbyDevice? d) async {
      if (_choosing) return;
      setState(() {
        _choosing = true;
        _selectionError = null;
      });
      try {
        final result = await dash.selectCharger(d);
        if (mounted && result.status != SetupApplyStatus.applied) {
          setState(() =>
              _selectionError = result.reason ?? 'Charger selection failed.');
        }
      } on Object catch (e) {
        if (mounted) setState(() => _selectionError = e.toString());
      } finally {
        if (mounted) setState(() => _choosing = false);
      }
    }

    return ListView(children: [
      Text(s.text,
          key: const Key('connection.status'),
          style: t.body.copyWith(
              color: s.problem ? p.warn : p.text, fontWeight: FontWeight.w700)),
      const SizedBox(height: 4),
      Text(
          [
            'Bluetooth: ${_adapterText(ble.adapter)}',
            ble.chosenName == null
                ? 'no charger chosen yet: pick yours below'
                : 'charger: ${ble.chosenName}',
          ].join(' · '),
          key: const Key('connection.detail'),
          style: t.caption),
      if (_selectionError case final error?)
        Text(error,
            key: const Key('connection.selectionError'),
            style: t.small.copyWith(color: p.warn)),
      if (ble.note != null && ble.note != s.text) ...[
        const SizedBox(height: 6),
        Text(ble.note!,
            key: const Key('connection.note'),
            style: t.small.copyWith(color: p.warn)),
      ],
      if (simulated)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(
              'The charger is simulated. Choose Live under Settings › Sources '
              'to use the real charger.',
              style: t.small),
        ),
      const SizedBox(height: 14),
      Wrap(spacing: 10, runSpacing: 10, children: [
        ChargerScanButton(ble: ble),
        if (!simulated)
          OutlinedButton.icon(
            key: const Key('connection.retry'),
            onPressed: released
                ? () => backend.setChargerReleased(false)
                : backend.retryCharger,
            icon: const Icon(Icons.refresh_rounded),
            label: Text(released ? 'Connect' : 'Retry now'),
          ),
        if (!simulated && !released)
          OutlinedButton.icon(
            key: const Key('connection.release'),
            onPressed: () => backend.setChargerReleased(true),
            icon: const Icon(Icons.link_off_rounded),
            label: const Text('Release to phone'),
          ),
        if (ble.chosenId != null)
          OutlinedButton.icon(
            key: const Key('connection.forget'),
            onPressed: _choosing ? null : () => choose(null),
            icon: const Icon(Icons.delete_outline_rounded),
            label: const Text('Forget charger'),
          ),
      ]),
      const SizedBox(height: 18),
      NearbyChargerChoices(ble: ble, chosenId: ble.chosenId, onChoose: choose),
    ]);
  }

  static String _adapterText(BleAdapter a) => switch (a) {
        BleAdapter.ready => 'on',
        BleAdapter.off => 'off',
        BleAdapter.unauthorized => 'not allowed',
        BleAdapter.unsupported => 'not available',
        BleAdapter.locationOff => 'needs Location',
        BleAdapter.unknown => 'starting (allow it if macOS asks)',
      };
}

/// Discovery controls shared by the live connection screen and the draft picker.
class ChargerScanButton extends StatelessWidget {
  const ChargerScanButton({super.key, required this.ble});
  final ChargerBle ble;
  @override
  Widget build(BuildContext context) => FilledButton.icon(
        key: const Key('connection.scan'),
        onPressed: ble.scanning ? ble.stopScan : ble.scan,
        icon: Icon(ble.scanning ? Icons.stop_rounded : Icons.search_rounded),
        label: Text(ble.scanning ? 'Stop scan' : 'Scan'),
      );
}

class NearbyChargerChoices extends StatefulWidget {
  const NearbyChargerChoices(
      {super.key,
      required this.ble,
      required this.chosenId,
      required this.onChoose});
  final ChargerBle ble;
  final String? chosenId;
  final ValueChanged<NearbyDevice> onChoose;
  @override
  State<NearbyChargerChoices> createState() => _NearbyChargerChoicesState();
}

class _NearbyChargerChoicesState extends State<NearbyChargerChoices> {
  bool _showAll = false;
  @override
  Widget build(BuildContext context) {
    final ble = widget.ble;
    final t = context.type, p = context.palette;
    final chargers = [
      for (final d in ble.nearby)
        if (d.isCharger) d
    ];
    final others = [
      for (final d in ble.nearby)
        if (!d.isCharger) d
    ];

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SectionLabel(ble.scanning
          ? 'Scanning…'
          : ble.nearby.isEmpty
              ? 'Nearby'
              : 'Nearby (${ble.nearby.length})'),
      if (!ble.scanning && ble.nearby.isEmpty)
        Text('Tap Scan to list chargers in range.', style: t.small),
      if (chargers.isEmpty && ble.nearby.isNotEmpty)
        Text('No Lester charger among them.',
            key: const Key('connection.nocharger'),
            style: t.small.copyWith(color: p.warn)),
      for (final d in chargers)
        _DeviceRow(d,
            chosen: d.id == widget.chosenId, onTap: () => widget.onChoose(d)),
      if (others.isNotEmpty) ...[
        TextButton(
          key: const Key('connection.showAll'),
          onPressed: () => setState(() => _showAll = !_showAll),
          child: Text(_showAll
              ? 'Hide other devices'
              : 'Show ${others.length} other Bluetooth '
                  'device${others.length == 1 ? '' : 's'}'),
        ),
        if (_showAll)
          for (final d in others)
            _DeviceRow(d,
                chosen: d.id == widget.chosenId,
                onTap: () => widget.onChoose(d)),
      ],
    ]);
  }
}

class _DeviceRow extends StatelessWidget {
  const _DeviceRow(this.d, {required this.chosen, required this.onTap});
  final NearbyDevice d;
  final bool chosen;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    return InkWell(
      key: Key('connection.device.${d.id}'),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(children: [
          Icon(d.isCharger ? Icons.ev_station_rounded : Icons.bluetooth_rounded,
              color: d.isCharger ? p.charge : p.textDim, size: 24),
          const SizedBox(width: 10),
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(d.label,
                  style: t.body.copyWith(
                      color: p.text,
                      fontWeight: chosen ? FontWeight.w700 : FontWeight.w400)),
              Text(
                  [
                    if (d.isCharger)
                      'Lester charger'
                    else
                      'not advertising the charger service',
                    '${d.rssi} dBm',
                  ].join(' · '),
                  style: t.caption),
            ]),
          ),
          if (chosen)
            Text('Chosen', style: t.caption.copyWith(color: p.charge))
          else
            Text('Connect', style: t.caption.copyWith(color: p.text)),
        ]),
      ),
    );
  }
}
