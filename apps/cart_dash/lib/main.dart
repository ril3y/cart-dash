import 'dart:io';

import 'package:cart_ble/cart_ble.dart';
import 'package:cart_core/cart_core.dart';
import 'package:cart_core/io.dart' show tcpBridgeConnector;
import 'package:cart_log/sqlite.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:media_source/media_source.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';

import 'src/widgets/home_layout.dart';
import 'src/app.dart';
import 'src/backend.dart';
import 'src/builtins.dart';
import 'src/cart_profile.dart';
import 'src/controller/controller_store.dart';
import 'src/controller/usb_serial_link.dart' show usbSerialConnector;
import 'src/dash_controller.dart';
import 'src/faults/fault_log.dart';
import 'src/log/session_log.dart';
import 'src/head_unit_frame.dart';
import 'src/map/android_location.dart';
import 'src/map/map_tiles.dart';
import 'src/map/offline/offline_maps.dart';
import 'src/media/album_art.dart';
import 'src/media/qf_media.dart';
import 'src/registry.dart';
import 'src/wifi/android_wifi.dart';
import 'src/wifi/wifi_source.dart';
import 'src/settings.dart';
import 'src/trip/trip_tracker.dart';

/// Sources from --dart-define (CHARGER_SOURCE, EXCAR_SOURCE, SIM_SCENARIO,
/// EXCAR_BRIDGE); a choice saved in Settings wins.
const _env = {
  'CHARGER_SOURCE': String.fromEnvironment('CHARGER_SOURCE'),
  'EXCAR_SOURCE': String.fromEnvironment('EXCAR_SOURCE'),
  'SIM_SCENARIO': String.fromEnvironment('SIM_SCENARIO'),
  'EXCAR_BRIDGE': String.fromEnvironment('EXCAR_BRIDGE'),
};

/// GPS: `live` = the head unit's receiver (default on Android), `sim` = the
/// demo loop at drive.speed_mph (default elsewhere).
const _gpsSource = String.fromEnvironment('GPS_SOURCE');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (!kIsWeb && Platform.isMacOS) await _fixedWindow();
  // On the head unit Cart Dash is the whole screen: its own 56 px status
  // bar replaces the firmware's, which a swipe from the edge brings back
  // for a moment.
  if (!kIsWeb && Platform.isAndroid) {
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  }

  final assets = await CartAssets.fromReader(
      (p) => rootBundle.loadString('assets/excar/$p'));
  final profile =
      CartProfile.parse(await rootBundle.loadString(CartProfile.assetPath));
  final prefs = SharedPreferencesAsync();
  final settings =
      await DashSettings.load(prefs, defaultColor: profile.defaultColor);
  final registry = await AppRegistry.load(prefs, builtInApps());
  final homeLayout =
      await HomeLayout.load(prefs, registry, defaultHomeLayout());
  final trip = await TripTracker.load(prefs, tripConfigFor(profile));
  final faultLog = await FaultLog.load(prefs);
  final controllerStore = await ControllerStore.load(prefs);

  // Tiles cached under app support (the OS may clear the cache dir), and
  // the offline map areas next to them.
  String? tileCache;
  var offlineMaps = OfflineMaps.none();
  SessionLog? sessionLog;
  try {
    final support = (await getApplicationSupportDirectory()).path;
    tileCache = '$support/map_tiles';
    offlineMaps = await OfflineMaps.load(Directory('$support/offline_maps'));
    // Charge sessions and curves (cart_log). Without it the dash still
    // runs; charges are then only kept in memory.
    try {
      sessionLog = SessionLog(SqliteLogStore.open('$support/cart_log.db'));
    } on Object catch (e) {
      debugPrint('cart_log: no database ($e); recording in memory');
    }
  } on Object catch (e) {
    debugPrint('map: no app support directory ($e)');
  }

  // Album art for the phone's music: opt-in online lookup (Settings ›
  // Media), covers cached under app support. Head unit only.
  AlbumArtService? albumArt;
  if (!kIsWeb && Platform.isAndroid) {
    try {
      final support = (await getApplicationSupportDirectory()).path;
      albumArt = AlbumArtService(
          lookup: ITunesArtworkLookup(http.Client()),
          cache: ArtDiskCache(Directory('$support/album_art')),
          enabled: () => settings.albumArtOnline);
    } on Object catch (e) {
      debugPrint('album art: no app support directory ($e)');
    }
  }

  final liveGps = _gpsSource.isEmpty
      ? !kIsWeb && Platform.isAndroid
      : SourceMode.parse(_gpsSource) == SourceMode.live;
  // The charger's BLE side: one for the app's lifetime, so a source switch
  // keeps the chosen charger.
  final chargerBle = ChargerBle(
      chosenId: settings.chargerId,
      chosenName: settings.chargerName,
      onChosen: settings.setCharger)
    ..watchAdapter();
  DashBackend make(SourceConfig c) => makeBackend(c, assets,
      charger: chargerBle.connector,
      location: liveGps ? AndroidLocationSource.new : null,
      cartInputs: profile.inputs,
      chargerNoticeAccepted: () => settings.chargerNoticeAccepted);
  // On the head unit the cart is real, so default to live hardware (the
  // controller over USB, the charger over BLE); the Mac/dev build and tests
  // keep the simulator. A saved choice in Settings and any --dart-define
  // source still win over this.
  const onDeviceDefaults = SourceConfig(
      excar: SourceMode.live, charger: SourceMode.live);
  final defaults = !kIsWeb && Platform.isAndroid
      ? onDeviceDefaults
      : const SourceConfig();
  final fromEnv = SourceConfig.fromEnvironment(_env, defaults: defaults);
  DashBackend backend;
  try {
    backend = make(settings.sources ?? fromEnv);
  } on Object catch (e) {
    debugPrint('sources ${settings.sources ?? fromEnv} failed ($e); '
        'falling back to simulators');
    backend = make(const SourceConfig());
  }

  runApp(DashApp(
    controller: DashController(
      backend: backend,
      settings: settings,
      registry: registry,
      homeLayout: homeLayout,
      profile: profile,
      trip: trip,
      // Simulated data gets its own throwaway trip and the media simulator.
      simTrip: TripTracker.memory(tripConfigFor(profile)),
      // The head unit's phone is on the firmware's own Bluetooth app.
      media: !kIsWeb && Platform.isAndroid ? QfMediaSource() : NoMediaSource(),
      simMedia: SimMediaSource(),
      albumArt: albumArt,
      chargerBle: chargerBle,
      wifi: !kIsWeb && Platform.isAndroid ? AndroidWifiSource() : null,
      simWifi: SimWifiSource(),
      faultLog: faultLog,
      sessionLog: sessionLog,
      offlineMaps: offlineMaps,
      controllerStore: controllerStore,
      backendFactory: make,
      mapTiles: MapTiles.network(profile.map, cacheDirectory: tileCache),
    ),
  ));
}

/// Builds an unstarted backend (the DashController starts it), turning M0's
/// unwired modes into readable errors.
DashBackend makeBackend(SourceConfig c, CartAssets assets,
    {ChargerConnector? charger,
    LocationSource Function()? location,
    CartInputs? cartInputs,
    bool Function()? chargerNoticeAccepted}) {
  if (c.excar == SourceMode.replay) {
    throw UnsupportedError('Controller replay: captures are not bundled '
        'in the app yet (use dart run tool/watch_bus.dart for replay)');
  }
  if (c.charger != SourceMode.sim && c.charger != SourceMode.live) {
    throw UnsupportedError('Charger ${c.charger.name} is not wired in M0');
  }
  return CoreBackend.create(c, assets,
      bridgeConnector: tcpBridgeConnector,
      chargerConnector: charger,
      serialConnector: usbSerialConnector,
      location: location,
      cartInputs: cartInputs,
      chargerNoticeAccepted: chargerNoticeAccepted);
}

/// The Mac window: exactly the head unit's 1280x720, no title bar and no
/// traffic-light buttons (they would sit on the status strip's clock).
const kHeadUnitWindow = WindowOptions(
  size: kHeadUnitSize,
  minimumSize: kHeadUnitSize,
  maximumSize: kHeadUnitSize,
  center: true,
  title: 'Cart Dash',
  titleBarStyle: TitleBarStyle.hidden,
  // Hidden title bar keeps the traffic-light buttons by default
  // (window_manager: fullSizeContentView); they would sit on the clock.
  windowButtonVisibility: false,
  backgroundColor: Colors.black,
);

Future<void> _fixedWindow() async {
  await windowManager.ensureInitialized();
  await windowManager.waitUntilReadyToShow(kHeadUnitWindow, () async {
    await windowManager.setResizable(false);
    await windowManager.show();
    await windowManager.focus();
  });
}
