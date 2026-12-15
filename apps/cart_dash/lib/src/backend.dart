import 'dart:async';

import 'package:cart_core/cart_core.dart';
import 'package:cart_setup/cart_setup.dart';
import 'package:flutter/foundation.dart' show debugPrint;

import 'controller/controller_writes.dart';

enum DashDeviceRole { controller, charger, monitor, relay }

enum DashDeviceState { absent, unsupported, disconnected, ready }

/// Installed hardware and the latest connection state. Contains display data only.
typedef DashDevice = ({
  DashDeviceRole role,
  String kind,
  String label,
  String? packId,
  bool supported,
  DashDeviceState state,
});

/// What the dash needs from the car side. The real one wraps [CartCore];
/// tests and goldens use a fake over a plain [VehicleBus].
///
/// There is deliberately no generic command method and no command method at
/// all on this interface: the confirmed charger commands live behind a
/// [ChargerCommandPort] that is claimed once (by the `DashController`) and
/// handed only to the built-in Charging screen; the relay box's accessory,
/// message and admin commands behind three more claim-once ports, handed
/// only to Lighting, Messages and Settings › Devices
/// (docs/specs/relay-box-and-mesh-integration.md §4.2). The other actions
/// are release/reclaim and the lights simulator toggle.
abstract class DashBackend {
  SourceConfig get config;
  VehicleBus get bus;
  List<DashDevice> get devices;
  List<String> get compositionIssues;

  /// The charger command port. Can be claimed once; a second call throws
  /// [StateError], so a pane that reaches the backend cannot get it.
  ChargerCommandPort claimChargerCommands();

  /// Accessory commands (Lighting and its Home widget). Claim-once.
  AccessoryCommandPort claimAccessoryCommands();

  /// Messages over the cart's mesh radio (Messages). Claim-once.
  MeshMessagePort claimMeshMessages();

  /// Relay box binding, map and diagnostics (Settings › Devices).
  /// Claim-once.
  BoxAdminPort claimBoxAdmin();

  /// The drive-mode service (reads always; writes only in a build with
  /// controller writes, and only on the owner's confirmed choice). Can be
  /// claimed once, like the command ports.
  DriveModeService claimDriveModes();

  /// The relay box's state (read-only: the status bar and notices).
  RelayStatus get relayStatus;
  Stream<RelayStatus> get relayStatusChanges;

  Future<BatteryHealthView> batteryHealth({List<WateringLog> watering});

  /// Devices on this cart that keep their own history of charges (read
  /// only; empty when none does). The log imports what they recorded while
  /// the dash was off.
  List<ChargeHistorySource> get historySources;
  Future<FaultCatalog> faultCatalog();
  Future<FaultHistoryView> readFaultHistory();

  /// Controller app: stored settings, live values, identity (read-only).
  Future<ControllerReadout> readControllerSettings();

  /// Live readings (READMEM only); with [groups], only those vendor groups.
  Future<ControllerReadout> readControllerLive({Set<String>? groups});
  ControllerInfoView? get controllerInfo;

  /// The controller input map in use (null before the controller is
  /// identified): the cart profile's inputs or the vendor default.
  InputMapView? get inputMap;

  bool get chargerReleased;
  Future<void> setChargerReleased(bool released);

  /// Reconnect to the charger now instead of after the backoff.
  void retryCharger();

  /// Null when `body.lights` comes from a real input (no sim toggle).
  bool? get simLights;
  void setSimLights(bool on);

  /// Starts the sources (a backend is built unstarted, so the previous one
  /// can be stopped first). Idempotent.
  void start();

  /// Finish an outstanding estimator checkpoint before a setup commit.
  void checkpointBattery();

  Future<void> dispose();
}

extension DashDeviceInventory on DashBackend {
  /// Missing inventory is supported by older backends and fixtures.
  DashDevice? deviceFor(DashDeviceRole role) =>
      devices.where((device) => device.role == role).firstOrNull;

  bool get hasChargerLink {
    final charger = deviceFor(DashDeviceRole.charger);
    return charger == null || (charger.kind == 'lester' && charger.supported);
  }
}

/// A backend whose shutdown can be retried after an error. Every successful
/// return from [dispose] confirms that all hardware has been released,
/// including resources a prior attempt could not release.
abstract interface class RetryableBackendShutdown implements DashBackend {}

/// An opaque hold in progress (finger down on a hold-to-confirm button).
abstract final class ChargerHold {
  ChargerCommand get command;
}

/// Start / stop / equalize, only through a hold that cart_core times
/// itself: [beginHold] when the finger goes down, [release] when it lifts.
abstract class ChargerCommandPort {
  /// Why [command] cannot be confirmed now, or null.
  String? blockedReason(ChargerCommand command);

  ChargerHold beginHold(ChargerCommand command);

  /// Mints a [ConfirmedIntent] from [hold] (rejected when it was held under
  /// [IntentIssuer.minHold] by the issuer's clock) and executes it. Returns
  /// a short note for the user once done (live: once the charger confirmed
  /// the effect). Throws [IntentRejected] (refused, nothing sent) or
  /// [ChargerCommandFailed] (live: not sent, or sent but not confirmed).
  Future<String> release(ChargerHold hold);
}

final class _GateHold implements ChargerHold {
  _GateHold(this.token, this.port);
  final HoldToken token;
  final GateCommandPort port;
  @override
  ChargerCommand get command => token.command;
}

/// [ChargerCommandPort] over a [ChargerCommandGate] and its issuer.
class GateCommandPort implements ChargerCommandPort {
  GateCommandPort(this._gate);
  final ChargerCommandGate _gate;

  @override
  String? blockedReason(ChargerCommand command) => _gate.blockedReason(command);

  @override
  ChargerHold beginHold(ChargerCommand command) =>
      _GateHold(_gate.issuer.beginHold(command), this);

  @override
  Future<String> release(ChargerHold hold) async {
    if (hold is! _GateHold || !identical(hold.port, this)) {
      throw const IntentRejected('hold was not started here');
    }
    final entry = await _gate.execute(_gate.issuer.release(hold.token));
    return entry.note;
  }
}

/// [DashBackend] over the one [CartCore]. The core is private: nothing that
/// reaches the backend can reach the issuer or the gate.
class CoreBackend implements RetryableBackendShutdown {
  CoreBackend(this._core, {CartSetup? setup}) : _setup = setup;

  final CartSetup? _setup;
  final CartCore _core;
  bool _claimed = false;
  bool _accessoriesClaimed = false;
  bool _meshClaimed = false;
  bool _adminClaimed = false;
  bool _modesClaimed = false;

  /// Builds a core for [config] (not started: call [start]).
  /// [location] builds the `gps.*` input (default: cart_core's sim loop);
  /// [lights] the `body.lights` input (default: cart_core's choice).
  static CoreBackend create(SourceConfig config, CartAssets assets,
          {CartSetup? setup,
          PackAdapter? monitorAdapter,
          DateTime Function()? clock,
          Duration Function()? simElapsed,
          BridgeConnector? bridgeConnector,
          ChargerConnector? chargerConnector,
          SerialConnector? serialConnector,
          LocationSource Function()? location,
          CartInputs? cartInputs,
          bool Function()? chargerNoticeAccepted,
          PackModel pack = const PackModel(),
          String batteryMonitor = 'none',
          BatteryEstimateStore? batteryStore,
          MeshConnector? meshConnector,
          RelayBoxStore? relayStore,
          LightsInput? lights,
          AccInput? acc,
          MessageStore? messageStore,
          DateTime? Function()? trustedClock,
          bool controllerWrites = false,
          bool probeTest = false,
          TuningBaselineStore? tuningStore}) =>
      CoreBackend(
          CartCore.create(
              config: config,
              setup: setup,
              clock: clock,
              simElapsed: simElapsed,
              monitorAdapter: monitorAdapter,
              assets: assets,
              bridgeConnector: bridgeConnector,
              chargerConnector: chargerConnector,
              serialConnector: serialConnector,
              location: location,
              cartInputs: cartInputs,
              chargerNoticeAccepted: chargerNoticeAccepted,
              pack: pack,
              batteryMonitor: batteryMonitor,
              batteryStore: batteryStore,
              meshConnector: meshConnector,
              relayStore: relayStore,
              lights: lights,
              acc: acc,
              messageStore: messageStore,
              trustedClock: trustedClock,
              controllerWrites: controllerWrites,
              probeTest: probeTest,
              tuningStore: tuningStore,
              // Reconnects and their reasons, a few lines at most, in logcat.
              log: (line) => debugPrint('controller link: $line')),
          setup: setup);

  @override
  void checkpointBattery() => _core.checkpointBattery();

  @override
  SourceConfig get config => _core.config;
  @override
  VehicleBus get bus => _core.bus;

  @override
  List<String> get compositionIssues => List.unmodifiable([
        ..._core.compositionIssues,
        if (kControllerWrites &&
            config.excar == SourceMode.live &&
            _core.controllerActive &&
            _setup?.controller.cable is UsbCable)
          'Controller tuning is read-only. A pinned USB cable cannot verify controller identity.',
        if (_setup?.charger.kind == ChargerKind.external)
          'External charger configured. This build can only observe pack readings.',
        if (_setup?.charger.kind == ChargerKind.bmsManaged)
          'Charging is managed by the BMS. This build has no direct charger connection.',
      ]);

  @override
  List<DashDevice> get devices {
    final controller = _setup?.controller.kind ?? ControllerKind.excar;
    final charger = _setup?.charger.kind ?? ChargerKind.lester;
    final monitor = _setup?.monitor.kind ?? MonitorKind.none;
    final relay = _setup?.relayBox ??
        (config.relay == RelayMode.off
            ? RelayBoxKind.none
            : RelayBoxKind.battlemesh);
    bool ready(String key, String connected) {
      final reading = bus.latest(key);
      return reading != null && reading.isFresh && reading.value == connected;
    }

    DashDevice device(
            DashDeviceRole role, Enum kind, String label, String? pack,
            {required bool supported, required bool ready}) =>
        (
          role: role,
          kind: kind.name,
          label: label,
          packId: pack,
          supported: supported,
          state: kind.name == 'none'
              ? DashDeviceState.absent
              : !supported
                  ? DashDeviceState.unsupported
                  : ready
                      ? DashDeviceState.ready
                      : DashDeviceState.disconnected
        );
    return List.unmodifiable([
      device(
          DashDeviceRole.controller,
          controller,
          controller == ControllerKind.excar ? 'EXCAR' : 'None',
          _setup == null ? 'main' : _setup.controller.pack,
          supported: _core.controllerActive,
          ready: _core.controllerActive && ready(Keys.ctrlLink, 'connected')),
      device(
          DashDeviceRole.charger,
          charger,
          switch (charger) {
            ChargerKind.lester => _setup?.charger.bleName ?? 'Lester',
            ChargerKind.external => 'Other charger',
            ChargerKind.bmsManaged => 'BMS-managed charging',
            ChargerKind.none => 'None',
          },
          _setup == null ? 'main' : _setup.charger.pack,
          supported: _core.chargerActive,
          ready: _core.chargerActive && ready(Keys.chargerLink, 'ready')),
      device(
          DashDeviceRole.monitor,
          monitor,
          switch (monitor) {
            MonitorKind.bms => 'BMS',
            MonitorKind.shunt => 'Shunt',
            MonitorKind.none => 'None',
          },
          _setup?.monitor.pack,
          supported: _core.monitorActive,
          ready: _core.monitorReady),
      device(DashDeviceRole.relay, relay,
          relay == RelayBoxKind.battlemesh ? 'BattleMesh' : 'None', null,
          supported: _core.relayActive ||
              (relay == RelayBoxKind.battlemesh &&
                  config.relay == RelayMode.off),
          ready: _core.relayActive && ready(Keys.relayLink, 'ready')),
    ]);
  }

  @override
  ChargerCommandPort claimChargerCommands() {
    if (_claimed) throw StateError('charger commands already claimed');
    _claimed = true;
    return GateCommandPort(_core.chargerCommands);
  }

  @override
  AccessoryCommandPort claimAccessoryCommands() {
    if (_accessoriesClaimed) {
      throw StateError('accessory commands already claimed');
    }
    _accessoriesClaimed = true;
    return _core.accessoryCommands;
  }

  @override
  MeshMessagePort claimMeshMessages() {
    if (_meshClaimed) throw StateError('mesh messages already claimed');
    _meshClaimed = true;
    return _core.meshMessages;
  }

  @override
  DriveModeService claimDriveModes() {
    if (_modesClaimed) throw StateError('drive modes already claimed');
    _modesClaimed = true;
    return _core.driveModes;
  }

  @override
  BoxAdminPort claimBoxAdmin() {
    if (_adminClaimed) throw StateError('box admin already claimed');
    _adminClaimed = true;
    return _core.boxAdmin;
  }

  /// The simulated relay box's mesh traffic (`relay=sim` only): for tests
  /// and the developer. Not on [DashBackend], so no app can reach it.
  SimMeshKnobs? get simMesh => _core.simMesh;

  @override
  RelayStatus get relayStatus => _core.relayStatus;
  @override
  Stream<RelayStatus> get relayStatusChanges => _core.relayStatusChanges;

  @override
  Future<BatteryHealthView> batteryHealth(
          {List<WateringLog> watering = const []}) =>
      _core.batteryHealth(watering: watering);

  @override
  List<ChargeHistorySource> get historySources => _core.historySources;

  @override
  Future<FaultCatalog> faultCatalog() => _core.faultCatalog();

  @override
  Future<FaultHistoryView> readFaultHistory() => _core.readFaultHistory();

  @override
  bool get chargerReleased => _core.chargerReleased;

  @override
  void retryCharger() => _core.retryCharger();

  @override
  Future<ControllerReadout> readControllerSettings() =>
      _core.readControllerSettings();
  @override
  Future<ControllerReadout> readControllerLive({Set<String>? groups}) =>
      _core.readControllerLive(groups: groups);
  @override
  ControllerInfoView? get controllerInfo => _core.controllerInfo;
  @override
  InputMapView? get inputMap => _core.inputMap;

  @override
  Future<void> setChargerReleased(bool released) async {
    if (released) {
      await _core.releaseCharger();
    } else {
      _core.reclaimCharger();
    }
  }

  @override
  bool? get simLights => _core.simLights?.current;

  @override
  void setSimLights(bool on) => _core.simLights?.set(on);

  @override
  void start() => _core.start();

  @override
  Future<void> dispose() => _core.stop();
}
