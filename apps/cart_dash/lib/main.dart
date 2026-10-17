import 'dart:io';

import 'package:cart_core/cart_core.dart';
import 'package:cart_core/io.dart' show tcpBridgeConnector;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';

import 'src/app.dart';
import 'src/backend.dart';
import 'src/builtins.dart';
import 'src/cart_profile.dart';
import 'src/dash_controller.dart';
import 'src/head_unit_frame.dart';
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
  final registry = await AppRegistry.load(prefs, builtInApps());
  final trip = await TripTracker.load(prefs, tripConfigFor(profile));

  DashBackend make(SourceConfig c) => makeBackend(c, assets);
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
      profile: profile,
      trip: trip,
      backendFactory: make,
    ),
  ));
}

/// Builds an unstarted backend (the DashController starts it), turning M0's
/// unwired modes into readable errors.
DashBackend makeBackend(SourceConfig c, CartAssets assets) {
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
  return CoreBackend.create(c, assets, bridgeConnector: tcpBridgeConnector);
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
