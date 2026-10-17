import 'dart:async';

import 'package:cart_core/cart_core.dart';

/// What the dash needs from the car side. The real one wraps [CartCore];
/// tests and goldens use a fake over a plain [VehicleBus].
///
/// There is deliberately no generic command method: the only actions are
/// the three confirmed charger commands, release/reclaim, and the lights
/// simulator toggle.
abstract class DashBackend {
  SourceConfig get config;
  VehicleBus get bus;

  /// Why [command] cannot be confirmed now, or null.
  String? blockedReason(ChargerCommand command);

  /// Mints a [ConfirmedIntent] from a completed hold and executes it.
  /// Returns a short note for the user. Throws [IntentRejected].
  Future<String> confirmCommand(ChargerCommand command, Duration heldFor);

  Future<BatteryHealthView> batteryHealth({List<WateringLog> watering});
  Future<FaultCatalog> faultCatalog();
  Future<FaultHistoryView> readFaultHistory();

  bool get chargerReleased;
  Future<void> setChargerReleased(bool released);

  /// Null when `body.lights` comes from a real input (no sim toggle).
  bool? get simLights;
  void setSimLights(bool on);

  Future<void> dispose();
}

/// [DashBackend] over the one [CartCore].
class CoreBackend implements DashBackend {
  CoreBackend(this.core);

  final CartCore core;

  /// Builds and starts a core for [config].
  static CoreBackend start(SourceConfig config, CartAssets assets,
      {BridgeConnector? bridgeConnector}) {
    final core = CartCore.create(
        config: config, assets: assets, bridgeConnector: bridgeConnector)
      ..start();
    return CoreBackend(core);
  }

  @override
  SourceConfig get config => core.config;
  @override
  VehicleBus get bus => core.bus;

  @override
  String? blockedReason(ChargerCommand command) =>
      core.chargerCommands.blockedReason(command);

  @override
  Future<String> confirmCommand(
      ChargerCommand command, Duration heldFor) async {
    final intent = core.intentIssuer.confirm(command, heldFor: heldFor);
    final entry = await core.chargerCommands.execute(intent);
    return entry.note;
  }

  @override
  Future<BatteryHealthView> batteryHealth(
          {List<WateringLog> watering = const []}) =>
      core.batteryHealth(watering: watering);

  @override
  Future<FaultCatalog> faultCatalog() => core.faultCatalog();

  @override
  Future<FaultHistoryView> readFaultHistory() => core.readFaultHistory();

  @override
  bool get chargerReleased => core.chargerReleased;

  @override
  Future<void> setChargerReleased(bool released) async {
    if (released) {
      await core.releaseCharger();
    } else {
      core.reclaimCharger();
    }
  }

  @override
  bool? get simLights => core.simLights?.current;

  @override
  void setSimLights(bool on) => core.simLights?.set(on);

  @override
  Future<void> dispose() => core.stop();
}
