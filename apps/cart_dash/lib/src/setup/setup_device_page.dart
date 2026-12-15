import 'package:cart_ble/cart_ble.dart';
import 'package:cart_setup/cart_setup.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../apps/charger_connection.dart';
import '../apps/input_mapping_page.dart';
import '../backend.dart';
import '../dash_controller.dart';
import 'controller_cable_picker.dart';
import 'setup_editor_actions.dart';

enum SetupHardwarePage { charger, controller, monitor, relay, acc }

/// The editor owns the draft and the only Apply action. Choosing hardware
/// here never starts a link or changes the active Bluetooth binding.
class SetupDevicePageBody extends StatelessWidget {
  const SetupDevicePageBody(
      {super.key, required this.editor, required this.page});
  final SetupEditor editor;
  final SetupHardwarePage page;

  @override
  Widget build(BuildContext context) {
    final setup = editor.draft;
    final dash = context.dash;
    List<Widget> rows;
    switch (page) {
      case SetupHardwarePage.charger:
        final charger = setup.charger;
        final bms = setup.monitor.kind == MonitorKind.bms;
        rows = [
          for (final (kind, label, sub) in [
            (ChargerKind.none, 'None', 'No charger on this cart'),
            (
              ChargerKind.lester,
              'Lester (Bluetooth)',
              'Read the charger over Bluetooth LE.'
            ),
            (
              ChargerKind.external,
              'Other charger',
              'Not in this build. Watch the pack current.'
            ),
            (
              ChargerKind.bmsManaged,
              'BMS-managed',
              bms
                  ? 'Not in this build. The BMS manages charging.'
                  : 'Not in this build. Choose a BMS battery monitor first.'
            ),
          ])
            _Choice(
                id: 'charger.${kind.name}',
                label: label,
                sub: sub,
                selected: kind == charger.kind,
                onTap: kind == ChargerKind.bmsManaged && !bms
                    ? null
                    : () {
                        if (kind == charger.kind) return;
                        final active = dash.activeSetup?.charger;
                        editor.update(setup.copyWith(
                            charger: kind == ChargerKind.none
                                ? const ChargerSetup.none()
                                : active?.kind == kind
                                    ? active
                                    : ChargerSetup(
                                        kind: kind, pack: setup.pack.id)));
                      }),
          if (charger.kind == ChargerKind.lester) ...[
            _Action(
                id: 'ble',
                title: 'Bluetooth charger',
                sub: charger.bleName ?? charger.bleId ?? 'No charger chosen',
                onTap: dash.chargerBle == null
                    ? null
                    : () async {
                        final chosen = await _pickCharger(
                            context, editor, dash.chargerBle!, charger.bleId);
                        if (chosen == null ||
                            !context.mounted ||
                            context.dashRead.setupMoving) {
                          return;
                        }
                        editor.update(editor.draft.copyWith(
                            charger: ChargerSetup(
                                kind: ChargerKind.lester,
                                pack: editor.draft.pack.id,
                                bleId: chosen.id,
                                bleName: cleanBleName(chosen.label))));
                      }),
            if (charger.bleId != null)
              _Action(
                  id: 'ble.forget',
                  title: 'Forget selected charger',
                  onTap: () => editor.update(setup.copyWith(
                      charger: ChargerSetup(
                          kind: ChargerKind.lester, pack: setup.pack.id)))),
          ]
        ];
      case SetupHardwarePage.controller:
        final controller = setup.controller;
        final fitted = controller.kind == ControllerKind.excar;
        ControllerSetup excar({CableChoice? cable, CurrentSign? sign}) =>
            ControllerSetup.excar(
                pack: setup.pack.id,
                driver: controller.driver,
                cable: cable ?? controller.cable,
                currentSign: sign ?? controller.currentSign);
        final inputs = controller.driver['inputs'];
        rows = [
          _Choice(
              id: 'controller.none',
              label: 'None',
              sub: 'Use GPS for speed when available.',
              selected: !fitted,
              onTap: () => editor.update(
                  setup.copyWith(controller: const ControllerSetup.none()))),
          _Choice(
              id: 'controller.excar',
              label: 'EXCAR / Tercel',
              sub: 'Read the motor controller through its USB cable.',
              selected: fitted,
              onTap: () {
                if (!fitted) {
                  final active = dash.activeSetup?.controller;
                  editor.update(setup.copyWith(
                      controller: active?.kind == ControllerKind.excar
                          ? active
                          : excar()));
                }
              }),
          if (fitted) ...[
            _Action(
                id: 'cable',
                title: 'Controller cable',
                sub: controller.cable is AutoCable
                    ? 'Automatic'
                    : controller.cable.toString(),
                onTap: () async {
                  final cable = await showControllerCablePicker(
                      context, controller.cable,
                      wrap: (dialog) => SetupParkedDialog(
                          editor: editor, builder: () => dialog));
                  if (cable != null &&
                      context.mounted &&
                      !context.dashRead.setupMoving) {
                    editor.update(
                        setup.copyWith(controller: excar(cable: cable)));
                  }
                }),
            ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 72),
                child: SwitchListTile(
                    key: const Key('setup.currentSign'),
                    title: Text('Pack current reads charging as positive',
                        style: context.type.body),
                    value: controller.currentSign == CurrentSign.chargePositive,
                    onChanged: (on) => editor.update(setup.copyWith(
                        controller: excar(
                            sign: on
                                ? CurrentSign.chargePositive
                                : CurrentSign.dischargePositive))))),
            _Action(
                id: 'inputs',
                title: 'Input mapping',
                sub: inputs is Map
                    ? '${inputs.values.where((v) => v != null).length} mapped inputs'
                    : 'Use the controller’s default input map.',
                onTap:
                    dash.backend.deviceFor(DashDeviceRole.controller)?.state ==
                            DashDeviceState.absent
                        ? null
                        : () => showDialog<void>(
                            context: context,
                            builder: (dialog) => SetupParkedDialog(
                                editor: editor,
                                builder: () => Dialog(
                                    child: SizedBox(
                                        width: 860,
                                        height: 560,
                                        child: InputMappingPage(
                                            onClose: () =>
                                                Navigator.pop(dialog))))))),
          ],
        ];
      case SetupHardwarePage.monitor:
        final requiresBms = setup.charger.kind == ChargerKind.bmsManaged;
        final monitor = dash.backend.deviceFor(DashDeviceRole.monitor);
        rows = [
          for (final (kind, label, detail) in [
            (
              MonitorKind.none,
              'None',
              'Use available pack readings and the dash estimate.'
            ),
            (
              MonitorKind.bms,
              'Battery management system (BMS)',
              'Use state of charge reported by a BMS.'
            ),
            (MonitorKind.shunt, 'Shunt', 'Measure current at the pack.'),
          ])
            _Choice(
                id: 'monitor.${kind.name}',
                label: label,
                sub: requiresBms && kind != MonitorKind.bms
                    ? 'Choose a different charger before removing the BMS.'
                    : kind != MonitorKind.none &&
                            !(monitor != null &&
                                monitor.kind == kind.name &&
                                monitor.supported)
                        ? '$detail Not in this build.'
                        : detail,
                selected: setup.monitor.kind == kind,
                onTap: requiresBms && kind != MonitorKind.bms
                    ? null
                    : () {
                        if (setup.monitor.kind == kind) return;
                        final active = dash.activeSetup?.monitor;
                        editor.update(setup.copyWith(
                            monitor: kind == MonitorKind.none
                                ? const MonitorSetup.none()
                                : active?.kind == kind
                                    ? active
                                    : MonitorSetup(
                                        kind: kind, pack: setup.pack.id)));
                      }),
        ];
      case SetupHardwarePage.relay:
        rows = [
          for (final (kind, label, sub) in [
            (RelayBoxKind.none, 'None', 'No accessory relay box installed.'),
            (
              RelayBoxKind.battlemesh,
              'BattleMesh',
              'Use the USB relay box for accessories and mesh messages.'
            ),
          ])
            _Choice(
                id: 'relay.${kind.name}',
                label: label,
                sub: sub,
                selected: setup.relayBox == kind,
                onTap: () => editor.update(setup.copyWith(relayBox: kind))),
        ];
      case SetupHardwarePage.acc:
        rows = [
          for (final (kind, label, sub) in [
            (
              AccWiring.unknown,
              'Unknown',
              'The dash cannot use this wire to tell when the key is on.'
            ),
            (
              AccWiring.followsKey,
              'Follows the key',
              'Use the head unit ACC wire as a key signal.'
            ),
            (
              AccWiring.constant,
              'Constant power',
              'The wire stays powered when the key is off.'
            ),
          ])
            _Choice(
                id: 'acc.${kind.name}',
                label: label,
                sub: sub,
                selected: setup.accWiring == kind,
                onTap: () => editor.update(setup.copyWith(accWiring: kind),
                    accWiringExplicit: true)),
        ];
    }
    return Material(
        type: MaterialType.transparency,
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          for (final row in rows)
            Padding(padding: const EdgeInsets.only(bottom: 8), child: row),
        ]));
  }
}

Future<NearbyDevice?> _pickCharger(BuildContext context, SetupEditor editor,
        ChargerBle ble, String? chosenId) =>
    showDialog<NearbyDevice>(
        context: context,
        builder: (dialog) => SetupParkedDialog(
            editor: editor,
            builder: () => Dialog(
                child: SizedBox(
                    width: 600,
                    height: 480,
                    child: ListenableBuilder(
                        listenable: ble,
                        builder: (context, _) => ListView(
                                padding: const EdgeInsets.all(20),
                                children: [
                                  Text('Choose a Bluetooth charger',
                                      style: context.type.label),
                                  const SizedBox(height: 12),
                                  ChargerScanButton(ble: ble),
                                  if (ble.note case final message?)
                                    Text(message, style: context.type.small),
                                  NearbyChargerChoices(
                                      ble: ble,
                                      chosenId: chosenId,
                                      onChoose: (d) =>
                                          Navigator.pop(dialog, d)),
                                ]))))));

class _Choice extends StatelessWidget {
  const _Choice(
      {required this.id,
      required this.label,
      required this.sub,
      required this.selected,
      required this.onTap});
  final String id, label, sub;
  final bool selected;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) => Semantics(
      checked: selected,
      inMutuallyExclusiveGroup: true,
      child: CartTile(
          key: Key('setup.$id'),
          onTap: onTap,
          selected: selected,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 72),
              child: Row(children: [
                Icon(
                    selected
                        ? Icons.radio_button_checked
                        : Icons.radio_button_off,
                    color: onTap == null
                        ? context.palette.textFaint
                        : selected
                            ? context.palette.accent
                            : context.palette.textDim),
                const SizedBox(width: 16),
                Expanded(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                      Text(label,
                          style: context.type.body.copyWith(
                              color: onTap == null
                                  ? context.palette.textFaint
                                  : context.palette.text)),
                      Text(sub, style: context.type.small)
                    ])),
              ]))));
}

class _Action extends StatelessWidget {
  const _Action(
      {required this.id, required this.title, this.sub, required this.onTap});
  final String id, title;
  final String? sub;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) => ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 72),
      child: ListTile(
          key: Key('setup.$id'),
          title: Text(title, style: context.type.body),
          subtitle: sub == null ? null : Text(sub!, style: context.type.small),
          enabled: onTap != null,
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: onTap));
}
