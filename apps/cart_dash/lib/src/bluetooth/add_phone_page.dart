import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../shell/pane.dart';
import 'phone_bluetooth.dart';

/// Add phone (Settings › Bluetooth, and Media's Phones): the steps on the
/// phone with this unit's name and PIN large, the pairing code when the
/// unit tells it, and a live line that turns into "Connected: (phone)"
/// when a phone connects. Pairing itself happens from the phone; nothing
/// here writes to the head unit (only [PhoneBluetooth.requestVisible],
/// the system's own dialog, where the device has one).
class AddPhonePage extends StatefulWidget {
  const AddPhonePage({super.key, required this.phone, required this.onBack});

  /// Null = the device does not share its phone Bluetooth (a short note).
  final PhoneBluetooth? phone;
  final VoidCallback onBack;

  @override
  State<AddPhonePage> createState() => _AddPhonePageState();
}

class _AddPhonePageState extends State<AddPhonePage> {
  /// The phone that was already connected when the page opened, until it
  /// lets go: it is not the one being added.
  String? _busy;

  @override
  void initState() {
    super.initState();
    final phone = widget.phone;
    if (phone == null) return;
    phone.watchPairing();
    final s = phone.state.value;
    if (s.connected) _busy = s.phoneAddress ?? s.phoneLabel;
    phone.state.addListener(_changed);
  }

  void _changed() {
    final s = widget.phone!.state.value;
    if (_busy != null &&
        (!s.connected || (s.phoneAddress ?? s.phoneLabel) != _busy)) {
      _busy = null;
    }
  }

  @override
  void dispose() {
    widget.phone?.state.removeListener(_changed);
    widget.phone?.unwatchPairing();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final phone = widget.phone;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      PaneHeader(title: 'Add phone', back: true, onBack: widget.onBack),
      const SizedBox(height: 8),
      Expanded(
        child: phone == null
            ? ListView(children: [
                Text(
                    "This device doesn't share its phone Bluetooth with Cart "
                    "Dash. Pair the phone in the device's own Bluetooth "
                    'settings.',
                    key: const Key('addphone.none'),
                    style: context.type.body),
              ])
            : ValueListenableBuilder<PhoneBtState>(
                valueListenable: phone.state,
                builder: (context, s, _) => _body(context, phone, s)),
      ),
    ]);
  }

  Widget _body(BuildContext context, PhoneBluetooth phone, PhoneBtState s) {
    final p = context.palette;
    final t = context.type;
    final big = t.numberXL.copyWith(fontSize: 52, letterSpacing: 2);
    final pin = phone.pairing == PhonePairing.pin ? s.pin : null;
    final busy = _busy != null && s.connected;
    return ListView(children: [
      if (s.enabled == false)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Text(
              "The head unit's phone Bluetooth is off. Turn it on first.",
              key: const Key('addphone.off'),
              style: t.body.copyWith(color: p.warn)),
        ),
      _Step(1, children: [
        Text('On your phone, open Settings › Bluetooth.', style: t.body),
        if (phone.canRequestVisible) ...[
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              key: const Key('addphone.visible'),
              onPressed: phone.requestVisible,
              icon: const Icon(Icons.visibility_rounded),
              label: const Text('Make this device visible'),
            ),
          ),
        ],
      ]),
      _Step(2, children: [
        Text('Choose', style: t.body),
        Text(s.unitName ?? '…', key: const Key('addphone.name'), style: big),
      ]),
      _Step(3, children: [
        if (s.pairingCode case final code?) ...[
          Text('Check that your phone shows', style: t.body),
          Text(code, key: const Key('addphone.code'), style: big),
          Text('and tap Pair to confirm it.', style: t.body),
        ] else if (pin != null) ...[
          Text('If your phone asks for a PIN, enter', style: t.body),
          Text(pin, key: const Key('addphone.pin'), style: big),
          Text('If it shows a code instead, tap Pair to confirm it.',
              style: t.small),
        ] else
          Text(
              'Your phone shows a code: check it matches on both screens '
              'and tap Pair.',
              key: const Key('addphone.confirm'),
              style: t.body),
      ]),
      _Step(4, last: true, children: [
        if (busy)
          Text(
              '${s.phoneLabel} is connected now. The head unit takes one '
              'phone at a time: disconnect it on that phone if the new one '
              "can't find ${s.unitName ?? 'the head unit'}.",
              key: const Key('addphone.busy'),
              style: t.body.copyWith(color: p.warn))
        else
          Row(children: [
            Icon(
                s.connected
                    ? Icons.check_circle_rounded
                    : Icons.bluetooth_searching_rounded,
                size: 30,
                color: s.connected ? p.accent : p.textDim),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                  s.connected
                      ? 'Connected: ${s.phoneLabel}'
                      : s.pairingPhone != null
                          ? 'Pairing with ${s.pairingPhone}…'
                          : 'Waiting for your phone…',
                  key: const Key('addphone.status'),
                  style: t.title.copyWith(
                      fontSize: 24, color: s.connected ? p.accent : p.text)),
            ),
          ]),
      ]),
    ]);
  }
}

/// A numbered step: the number in a ring left, its lines right.
class _Step extends StatelessWidget {
  const _Step(this.n, {required this.children, this.last = false});
  final int n;
  final List<Widget> children;
  final bool last;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Padding(
      padding: EdgeInsets.only(bottom: last ? 0 : 22),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Container(
          width: 40,
          height: 40,
          alignment: Alignment.center,
          decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: p.accent, width: 2)),
          child: Text('$n',
              style: context.type.body
                  .copyWith(color: p.accent, fontWeight: FontWeight.w700)),
        ),
        const SizedBox(width: 18),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: children),
          ),
        ),
      ]),
    );
  }
}
