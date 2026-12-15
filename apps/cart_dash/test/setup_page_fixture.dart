import 'dart:convert';

import 'package:cart_ble/cart_ble.dart';
import 'package:cart_dash/src/backend.dart';
import 'package:cart_dash/src/builtins.dart';
import 'package:cart_dash/src/dash_controller.dart';
import 'package:cart_dash/src/log/cart_setup_defaults.dart';
import 'package:cart_dash/src/log/session_log.dart';
import 'package:cart_dash/src/map/map_tiles.dart';
import 'package:cart_dash/src/registry.dart';
import 'package:cart_dash/src/settings.dart';
import 'package:cart_log/sqlite.dart';
import 'package:cart_setup/cart_setup.dart';

import 'helpers.dart';

const _devices = <DashDevice>[
  (
    role: DashDeviceRole.controller,
    kind: 'excar',
    label: 'EXCAR',
    packId: 'main',
    supported: true,
    state: DashDeviceState.ready
  ),
  (
    role: DashDeviceRole.charger,
    kind: 'lester',
    label: 'Summit II',
    packId: 'main',
    supported: true,
    state: DashDeviceState.disconnected
  ),
  (
    role: DashDeviceRole.monitor,
    kind: 'none',
    label: 'None',
    packId: null,
    supported: false,
    state: DashDeviceState.absent
  ),
  (
    role: DashDeviceRole.relay,
    kind: 'battlemesh',
    label: 'BattleMesh',
    packId: null,
    supported: true,
    state: DashDeviceState.ready
  ),
];

DashController setupPageController(
    {bool night = false, String page = 'cartsetup', ChargerBle? chargerBle}) {
  final store = SqliteLogStore.memory(clock: () => kNow);
  final setup = loadCartSetup(
      store,
      jsonDecode(loadProfileJson()) as Map<String, Object?>,
      const LegacySettings(
          relayBound: true, chargerId: 'fixture', chargerName: 'Summit II'),
      defaultAccWiring: AccWiring.followsKey);
  return DashController(
    backend: FakeBackend(values: parked(lights: night), devices: _devices),
    settings:
        DashSettings.memory(theme: night ? ThemeChoice.night : ThemeChoice.day),
    registry: AppRegistry.memory(builtInApps()),
    profile: loadProfile(),
    chargerBle: chargerBle,
    activeSetup: setup,
    sessionLog: SessionLog(store, clock: () => kNow),
    initialApp: kSettingsAppId,
    initialSettingsPage: page,
    clock: () => kNow,
    mapTiles: const MapTiles.grid(),
  );
}
