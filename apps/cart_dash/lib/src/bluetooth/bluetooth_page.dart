import 'package:cart_ble/cart_ble.dart';
import 'package:cart_core/cart_core.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../apps/charger_connection.dart' show chargerLinkStatus;
import '../backend.dart';
import '../bus_model.dart';
import '../dash_controller.dart';
import '../shell/pane.dart';
import 'phone_bluetooth.dart';

/// Settings › Bluetooth, Cart Dash's own (the status-bar Bluetooth icon
/// opens it): the phone's link (stereo Bluetooth: on/off, the name phones
/// look for, the PIN, the connected phone, auto-connect) and the charger's
/// BLE link with a way into Charging › Connection. Read-only apart from
/// Add phone: rename, PIN, disconnect and forget show as coming soon (see
/// QfPhoneBluetooth for why).
class BluetoothPage extends StatefulWidget {
  const BluetoothPage(
      {super.key,
      required this.onBack,
      required this.onAddPhone,
      required this.onCharger});
  final VoidCallback onBack;
  final VoidCallback onAddPhone;

  /// Opens the charger connection page.
  final VoidCallback onCharger;

  @override
  State<BluetoothPage> createState() => _BluetoothPageState();
}

class _BluetoothPageState extends State<BluetoothPage> {
  PhoneBluetooth? _phone;

  @override
  void initState() {
    super.initState();
    final dash = context.dashRead;
    _phone = dash.phoneBluetooth?..watchPairing();
    if (dash.backend.hasChargerLink) dash.chargerBle?.watchAdapter();
  }

  @override
  void dispose() {
    _phone?.unwatchPairing();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final phone = _phone;
    final ble = context.dash.chargerBle;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      PaneHeader(title: 'Bluetooth', back: true, onBack: widget.onBack),
      const SizedBox(height: 8),
      Expanded(
        child: ListView(children: [
          const SectionLabel('Phone (stereo Bluetooth)'),
          if (phone == null)
            Text(
                "This device doesn't share its phone Bluetooth with Cart Dash.",
                key: const Key('bt.phone.none'),
                style: context.type.body)
          else
            ValueListenableBuilder<PhoneBtState>(
              valueListenable: phone.state,
              builder: (context, s, _) => _phoneSection(context, phone, s),
            ),
          if (context.dash.backend.hasChargerLink) ...[
            const SizedBox(height: 28),
            const SectionLabel('Charger link (BLE)'),
            if (ble == null)
              _charger(context, null)
            else
              ListenableBuilder(
                  listenable: ble,
                  builder: (context, _) => _charger(context, ble)),
          ],
        ]),
      ),
    ]);
  }

  Widget _phoneSection(
      BuildContext context, PhoneBluetooth phone, PhoneBtState s) {
    final t = context.type;
    final p = context.palette;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _Fact('Phone Bluetooth', _onOff(s.enabled), id: 'bt.phone.on'),
      _Fact("This unit's name", s.unitName,
          id: 'bt.phone.name', sub: 'What phones see'),
      _Fact('Pairing', pairingSummary(phone.pairing, s.pin),
          id: 'bt.phone.pin'),
      _Fact('Connected phone', s.connected ? s.phoneLabel : 'None',
          id: 'bt.phone.connected', color: s.connected ? p.accent : null),
      if (s.autoConnect != null)
        _Fact('Auto-connect', _onOff(s.autoConnect),
            id: 'bt.phone.autoConnect',
            sub: 'Reconnects the last phone by itself'),
      const SizedBox(height: 16),
      Row(children: [
        FilledButton.icon(
          key: const Key('bt.addPhone'),
          onPressed: widget.onAddPhone,
          icon: const Icon(Icons.add_rounded),
          label: const Text('Add phone'),
        ),
        const SizedBox(width: 12),
        // TODO(bt): no safe external way in yet (QfPhoneBluetooth;
        // docs/head-units/k706.md, "Phone Bluetooth: pairing").
        for (final a in const ['Rename', 'Change PIN', 'Disconnect', 'Forget'])
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: OutlinedButton(onPressed: null, child: Text(a)),
          ),
      ]),
      const SizedBox(height: 6),
      Text(
          'Coming soon. Until then, rename, PIN and forget are in the head '
          "unit's own Bluetooth app; disconnect from the phone.",
          key: const Key('bt.phone.soon'),
          style: t.caption),
    ]);
  }

  Widget _charger(BuildContext context, ChargerBle? ble) {
    final dash = context.dash;
    final bus = context.bus;
    final simulated = dash.backend.config.charger == SourceMode.sim;
    final s = chargerLinkStatus(
      simulated: simulated,
      released: bus.flag(Keys.chargerReleased) ?? false,
      link: bus.text(Keys.chargerLink),
      adapter: ble?.adapter,
      chargerName: ble?.chosenName,
      note: ble?.note,
    );
    final p = context.palette;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _Fact(
          'Bluetooth LE radio',
          simulated && ble == null
              ? 'Not used (simulated charger)'
              : bleAdapterLabel(ble?.adapter),
          id: 'bt.ble.adapter',
          sub: 'Only the charger uses it'),
      _Fact('Charger', ble?.chosenName ?? 'None chosen', id: 'bt.ble.charger'),
      _Fact('Link', s.text,
          id: 'bt.ble.link', color: s.problem ? p.warn : null),
      const SizedBox(height: 12),
      CartTile(
        key: const Key('bt.ble.open'),
        padding: const EdgeInsets.symmetric(horizontal: 20),
        onTap: widget.onCharger,
        child: SizedBox(
          height: 64,
          child: Row(children: [
            Icon(Icons.ev_station_rounded, size: 26, color: p.text),
            const SizedBox(width: 14),
            Expanded(
                child: Text('Charger connection',
                    style: context.type.body
                        .copyWith(fontWeight: FontWeight.w600))),
            Icon(Icons.chevron_right_rounded, size: 30, color: p.textFaint),
          ]),
        ),
      ),
    ]);
  }

  static String? _onOff(bool? v) => v == null ? null : (v ? 'On' : 'Off');
}

/// The Pairing line: "PIN 0000, or confirm the code" / "Confirm the code
/// on your phone".
String pairingSummary(PhonePairing pairing, String? pin) => switch (pairing) {
      PhonePairing.pin when pin != null => 'PIN $pin (or confirm the code)',
      _ => 'Your phone shows a code; confirm it',
    };

/// The charger radio's state in a word or two.
String bleAdapterLabel(BleAdapter? a) => switch (a) {
      BleAdapter.ready => 'On',
      BleAdapter.off => 'Off',
      BleAdapter.unauthorized => 'Not allowed for Cart Dash',
      BleAdapter.unsupported => 'None on this device',
      BleAdapter.locationOff => 'On (Location off: no scans)',
      BleAdapter.unknown || null => 'Not reported yet',
    };

/// A label (and note) left, its value right, hairline under.
class _Fact extends StatelessWidget {
  const _Fact(this.label, this.value, {required this.id, this.sub, this.color});

  /// Key of the row (`<id>`) and its value (`<id>.value`).
  final String id;
  final String label;
  final String? value;
  final String? sub;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    return Container(
      key: Key(id),
      constraints: const BoxConstraints(minHeight: 56),
      padding: const EdgeInsets.symmetric(vertical: 6),
      decoration:
          BoxDecoration(border: Border(bottom: BorderSide(color: p.line))),
      child: Row(children: [
        Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, style: t.body.copyWith(fontWeight: FontWeight.w600)),
            if (sub != null) Text(sub!, style: t.caption),
          ]),
        ),
        const SizedBox(width: 16),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Text(value ?? '—',
              key: Key('$id.value'),
              textAlign: TextAlign.right,
              style: t.body.copyWith(
                  color: color ?? (value == null ? p.textFaint : p.text),
                  fontWeight: FontWeight.w600)),
        ),
      ]),
    );
  }
}
