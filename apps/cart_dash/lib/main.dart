import 'dart:io';

import 'package:cart_core/cart_core.dart';
import 'package:cart_core/io.dart' show tcpBridgeConnector;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';

import 'src/widgets/home_layout.dart';
import 'src/app.dart';
import 'src/backend.dart';
import 'src/builtins.dart';
import 'src/cart_profile.dart';
import 'src/dash_controller.dart';
import 'src/head_unit_frame.dart';
import 'src/map/android_location.dart';
import 'src/map/map_tiles.dart';
import 'src/miniapps/loader.dart';
import 'src/registry.dart';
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

  final assets = await CartAssets.fromReader(
      (p) => rootBundle.loadString('assets/excar/$p'));
  final profile =
      CartProfile.parse(await rootBundle.loadString(CartProfile.assetPath));
  final prefs = SharedPreferencesAsync();
  final settings =
      await DashSettings.load(prefs, defaultColor: profile.defaultColor);
  // Discovered drop-in mini-apps register as AppEntrys alongside the
  // built-ins, so they appear in the Apps grid and can be enabled/ordered
  // like any other app (built-ins stay locked; mini-apps are user-toggleable).
  final miniApps = await _discoverMiniApps();
  final registry =
      await AppRegistry.load(prefs, [...builtInApps(), ...miniApps]);
  final homeLayout =
      await HomeLayout.load(prefs, registry, defaultHomeLayout());
  final trip = await TripTracker.load(prefs, tripConfigFor(profile));

  // Tiles cached under app support (the OS may clear the cache dir).
  String? tileCache;
  try {
    tileCache = '${(await getApplicationSupportDirectory()).path}/map_tiles';
  } on Object catch (e) {
    debugPrint('map: no tile cache directory ($e)');
  }

  final liveGps = _gpsSource.isEmpty
      ? !kIsWeb && Platform.isAndroid
      : SourceMode.parse(_gpsSource) == SourceMode.live;
  DashBackend make(SourceConfig c) => makeBackend(c, assets,
      location: liveGps ? AndroidLocationSource.new : null);
  final fromEnv = SourceConfig.fromEnvironment(_env);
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
      backendFactory: make,
      mapTiles: MapTiles.network(profile.map, cacheDirectory: tileCache),
    ),
  ));
}

/// Builds an unstarted backend (the DashController starts it), turning M0's
/// unwired modes into readable errors.
DashBackend makeBackend(SourceConfig c, CartAssets assets,
    {LocationSource Function()? location}) {
  if (c.excar == SourceMode.replay) {
    throw UnsupportedError('Controller replay: captures are not bundled '
        'in the app yet (use dart run tool/watch_bus.dart for replay)');
  }
  if (c.excar == SourceMode.live) {
    throw UnsupportedError('Controller live (USB serial) is wired in M2');
  }
  if (c.charger == SourceMode.live) {
    throw UnsupportedError('Charger live: the BLE transport is not wired '
        'into the dash yet (M2)');
  }
  if (c.charger != SourceMode.sim) {
    throw UnsupportedError('Charger ${c.charger.name} is not wired in M0');
  }
  return CoreBackend.create(c, assets,
      bridgeConnector: tcpBridgeConnector, location: location);
}

/// Discovers drop-in mini-apps (slice 1: at startup only; hot re-scan on a
/// folder change is a later slice). Bundled samples are copied into the
/// app-support scan dir on first run; on Android `/sdcard/CartDash/apps/` is
/// also scanned so files can be dropped in. Never throws: on any failure the
/// app launches with built-ins only.
Future<List<AppEntry>> _discoverMiniApps() async {
  if (kIsWeb) return const [];
  try {
    final support = await getApplicationSupportDirectory();
    final scanDir = Directory('${support.path}/mini_apps');
    scanDir.createSync(recursive: true);
    await installBundledMiniApps(
      scanDir,
      rootBundle.loadString,
      rootBundle.load,
    );
    final dirs = <Directory>[
      scanDir,
      // Later scan dirs override earlier ones on an id clash, so a dropped-in
      // copy on the SD card wins over the bundled sample.
      if (Platform.isAndroid) Directory('/sdcard/CartDash/apps'),
    ];
    final result = await const MiniAppLoader().scan(dirs);
    debugPrint('miniapp: loaded ${result.loaded.length}, '
        'skipped ${result.skipped.length}');
    return result.entries;
  } on Object catch (e) {
    debugPrint('miniapp: discovery failed ($e)');
    return const [];
  }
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
