import 'dart:convert';

import 'package:cart_ble/cart_ble.dart';
import 'package:cart_log/cart_log.dart';
import 'package:cart_setup/cart_setup.dart';

import '../dash_controller.dart';
import 'apply_result.dart';

/// The persisted setup owns the BLE target, including an explicit Forget.
ChargerBle chargerBleForSetup(CartSetup setup) => ChargerBle(
    chosenId: setup.charger.bleId, chosenName: setup.charger.bleName);

extension ChargerSelection on DashController {
  /// Pick or forget the current charger's device. The setup transaction
  /// owns the physical change and its history cutover. Retry and Connect
  /// on the already selected device remain ordinary connection actions.
  Future<SetupApplyResult> selectCharger(NearbyDevice? selected) async {
    final ble = chargerBle;
    if (ble == null || switchingSources || sourcesDisconnected) {
      return const SetupApplyResult(SetupApplyStatus.blocked,
          reason: 'The charger connection is unavailable.');
    }
    const ok = SetupApplyResult(SetupApplyStatus.applied);
    final setup = activeSetup;
    var result = ok;
    if (setup == null) {
      // Standalone panels without a setup store use the BLE picker directly.
      if (selected == null) {
        ble.forget();
      } else {
        ble.choose(selected);
      }
    } else {
      final current = setup.charger;
      if (current.kind != ChargerKind.lester || current.pack == null) {
        return const SetupApplyResult(SetupApplyStatus.blocked,
            reason: 'This charger does not use the Bluetooth picker.');
      }
      final id = selected?.id;
      final name = selected == null ? null : cleanBleName(selected.label);
      if (current.bleId != id || current.bleName != name) {
        final revision = setupRevision;
        final next = setup.copyWith(
            charger: ChargerSetup(
                kind: current.kind,
                pack: current.pack!,
                bleId: id,
                bleName: name));
        result = await applyCartSetup(SetupCommitKind.edit, next,
            opId: 'charger-selection-${jsonEncode([revision, id, name])}',
            baseRev: revision);
        if (result.status != SetupApplyStatus.applied) return result;
      }
      if (ble.chosenId != id) {
        return SetupApplyResult(SetupApplyStatus.restartRequired,
            receipt: result.receipt,
            reason: 'Restart to activate the saved charger selection.');
      }
    }
    if (selected != null) {
      final current = backend;
      if (current.chargerReleased) {
        await current.setChargerReleased(false);
      } else {
        current.retryCharger();
      }
    }
    return result;
  }
}
