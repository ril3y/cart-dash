import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cart_core/cart_core.dart';
import 'package:cart_core/io.dart' show tcpBridgeConnector;
import 'package:cart_mesh/cart_mesh.dart' show usbMeshConnector;
import 'package:cart_setup/cart_setup.dart';
import 'package:cart_ui/cart_ui.dart' show ThemeRegistry;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:media_source/media_source.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'src/app.dart';
import 'src/backend.dart';
import 'src/battery/battery_store.dart';
import 'src/builtins.dart';
import 'src/cart_profile.dart';
import 'src/control/notice_center.dart';
import 'src/control/notice_producers.dart';
import 'src/controller/controller_store.dart';
import 'src/controller/controller_writes.dart';
import 'src/controller/launch_capture_file.dart';
import 'src/controller/probe_command_file.dart';
import 'src/controller/tuning_baseline_file.dart';
import 'src/dash_controller.dart';
import 'src/faults/fault_log.dart';
import 'src/head_unit/audio/sound_sync.dart';
import 'src/head_unit/resolver.dart';
import 'src/lighting/lighting_auto_settings.dart';
import 'src/lighting/sensing.dart';
import 'src/log/legacy_state.dart';
import 'src/log/session_log.dart';
import 'src/map/map_tiles.dart';
import 'src/map/offline/offline_maps.dart';
import 'src/media/album_art.dart';
import 'src/media/volume_limit.dart';
import 'src/messages/message_settings.dart';
import 'src/messages/message_speech.dart';
import 'src/messages/sqlite_message_store.dart';
import 'src/miniapps/loader.dart';
import 'src/registry.dart';
import 'src/relay/relay_diag_file.dart';
import 'src/relay/relay_store.dart';
import 'src/settings.dart';
import 'src/setup/charger_selection.dart';
import 'src/setup/setup_compatibility.dart';
import 'src/setup/setup_startup.dart';
import 'src/sky/sky_context.dart';
import 'src/system/home_key.dart';
import 'src/themes/theme_loader.dart';
import 'src/tides/tide_service.dart';
import 'src/time/clock_check.dart';
import 'src/trip/trip_tracker.dart';
import 'src/weather/weather_providers.dart';
import 'src/weather/weather_service.dart';
import 'src/widgets/home_layout.dart';
import 'src/wifi/wifi_source.dart';

/// Sources from --dart-define (CHARGER_SOURCE, EXCAR_SOURCE, SIM_SCENARIO,
/// RELAY_SOURCE, EXCAR_BRIDGE); a choice saved in Settings wins.
const _env = {
  'CHARGER_SOURCE': String.fromEnvironment('CHARGER_SOURCE'),
  'EXCAR_SOURCE': String.fromEnvironment('EXCAR_SOURCE'),
  'SIM_SCENARIO': String.fromEnvironment('SIM_SCENARIO'),
  'RELAY_SOURCE': String.fromEnvironment('RELAY_SOURCE'),
  'EXCAR_BRIDGE': String.fromEnvironment('EXCAR_BRIDGE'),
};

/// GPS: `live` = the head unit's receiver (the default where the unit has
/// one), `sim` = the demo loop at drive.speed_mph.
const _gpsSource = String.fromEnvironment('GPS_SOURCE');

Future<void> main() async {
  // Made after the session log, which asks it whether the clock is right.
  ClockCheck? clockCheckRef;
  WidgetsFlutterBinding.ensureInitialized();
  // What we run on, detected from the unit itself (the Mac dev host off
  // Android). Every hardware choice below comes from it.
  final unit = await resolveHeadUnit();
  await unit.takeScreen();

  final assets = await CartAssets.fromReader(
      (p) => rootBundle.loadString('assets/excar/$p'));
  final bundled = jsonDecode(await rootBundle.loadString(CartProfile.assetPath))
      as Map<String, dynamic>;
  final bundledProfile = CartProfile.fromJson(bundled);
  final prefs = SharedPreferencesAsync();
  // Themes: the built-in ones, then theme files (docs/themes.md).
  final themes = ThemeRegistry();
  await loadThemeFiles(themes,
      assets: () async =>
          (await AssetManifest.loadFromAssetBundle(rootBundle)).listAssets(),
      loadAsset: rootBundle.loadString,
      // Dropped-in theme files. On Android, the app's own folder on shared
      // storage (Android/data/<package>/files/themes): the app reads it
      // with no storage permission, and adb push reaches it. Elsewhere, the
      // app's support folder.
      dropIn: kIsWeb
          ? null
          : () async {
              final base = Platform.isAndroid
                  ? await getExternalStorageDirectory()
                  : await getApplicationSupportDirectory();
              return base == null ? null : Directory('${base.path}/themes');
            });
  final settings = await DashSettings.load(prefs,
      defaultColor: bundledProfile.defaultColor,
      defaultInfoSide: bundledProfile.infoSide,
      themes: themes);
  final relayStore = await PrefsRelayStore.load(prefs);
  final fromEnv =
      SourceConfig.fromEnvironment(_env, defaults: unit.defaultSources);
  final sources = settings.sourcesOver(fromEnv) ?? fromEnv;
  final startup = await prepareCartStartup(
    defaultAccWiring: unit.defaultAccWiring,
    supportDirectory: getApplicationSupportDirectory,
    bundled: bundled,
    bundledProfile: bundledProfile,
    sources: sources,
    settings: LegacySettings(
        relayMode: sources.relay.name,
        relayBound: relayStore.binding != null,
        chargerId: settings.chargerId,
        chargerName: settings.chargerName),
    attachWatering: settings.attachWatering,
    readLegacy: () => readLegacyState(prefs, tripConfigFor(bundledProfile)),
    clockConfirmed: () => clockCheckRef?.confirmed ?? false,
  );
  final (
    :support,
    :log,
    :setup,
    :activeSetupRevision,
    :profile,
    :storageIssue,
    :trip
  ) = startup;
  // Discovered drop-in mini-apps register as AppEntrys alongside the
  // built-ins, so they appear in the Apps grid and can be enabled/ordered
  // like any other app (built-ins stay locked; mini-apps are user-toggleable).
  final miniApps = await _discoverMiniApps();
  final registry =
      await AppRegistry.load(prefs, [...builtInApps(), ...miniApps]);
  final homeLayout =
      await HomeLayout.load(prefs, registry, defaultHomeLayout());
  final faultLog = await FaultLog.load(prefs);
  final controllerStore = await ControllerStore.load(prefs);
  // Control Center: Cart Dash's own notifications (a saved ring).
  final notices = await NoticeCenter.load(prefs);
  // Messages: quick replies, chime, wake; Hear and the chime (Android).
  final messageSettings = await MessageSettings.load(prefs);
  final speech = Platform.isAndroid
      ? AndroidMessageSpeech() as MessageSpeech
      : const NoMessageSpeech();
  unawaited(speech.load());
  // Lighting › Automatic (the per-light rules).
  final lightingAuto = await LightingAutoSettings.load(prefs);
  // Lighting settings › Sensing: the headlight input (migrated from a
  // saved accessory map that sensed the low beams from ILL).
  final sensedLights = SensedLights(
      settings: await SensingSettings.load(prefs, relay: relayStore),
      headUnitIll: unit.headlightInput());
  // Message history (docs/specs/2026-10-27-messages-app.md §8): SQLite
  // under app support, with a temporary message store if it cannot open.
  MessageStore messages = MemoryMessageStore();

  final tileCache = support == null ? null : '$support/map_tiles';
  var offlineMaps = OfflineMaps.none();
  if (support != null) {
    RelayDiagFile.attach(support);
    LaunchCaptureFile.attach(support);
    try {
      offlineMaps = await OfflineMaps.load(Directory('$support/offline_maps'));
    } on Object catch (e) {
      debugPrint('map: offline areas unreadable ($e)');
    }
    try {
      messages = SqliteMessageStore.open('$support/messages.db');
    } on Object catch (e) {
      debugPrint('messages: no database ($e); history in memory');
    }
  }

  // Album art for the phone's music: opt-in online lookup (Settings ›
  // Media), covers cached under app support. Only with the unit's own media.
  // The owner's maximum volume over the unit's own (Sound app).
  LimitedVolume? volumeLimit;
  final media = unit.mediaSource(
      wrapVolume: (v) => volumeLimit =
          LimitedVolume(v, settings: settings, key: unit.volumeKey));
  AlbumArtService? albumArt;
  if (media != null && support != null) {
    albumArt = AlbumArtService(
        lookup: ITunesArtworkLookup(http.Client()),
        cache: ArtDiskCache(Directory('$support/album_art')),
        enabled: () => settings.albumArtOnline);
  }

  // Weather: NWS (forecast and alerts) with Open-Meteo outside the US; the
  // last forecast, alerts and fix cached under app support. Any online
  // network, the hotspot included (docs/specs/2026-10-26-weather-app.md).
  final weatherHttp = http.Client();
  // The real time for weather and tides: the K706's system clock stops
  // while the cart is off; its hardware clock does not.
  final clockCheck = clockCheckRef = ClockCheck(unit.systemTime());
  // Before anything picks "now" (bounded: 2 s at most).
  await clockCheck.first();
  final sky = await SkyContext.load(prefs, clock: clockCheck.now);
  final tides = TideService.shared = TideService.onDisk(now: clockCheck.now);
  final weather = WeatherService(
      clock: clockCheck.now,
      primary: NwsProvider(weatherHttp),
      fallback: OpenMeteoProvider(weatherHttp),
      store: support == null
          ? null
          : FileWeatherStore(File('$support/weather/cache.json')));
  await weather.load();
  // A clock correction changes which forecast hour and tide are "now".
  clockCheck.addListener(() {
    weather.clockChanged();
    tides.clockChanged();
  });

  final gps = unit.locationSourceFactory();
  final liveGps = _gpsSource.isEmpty
      ? gps != null
      : SourceMode.parse(_gpsSource) == SourceMode.live;
  // The charger's BLE side: one for the app's lifetime, so a source switch
  // keeps the chosen charger.
  final chargerBle = chargerBleForSetup(setup);
  if (setup.charger.kind == ChargerKind.lester) chargerBle.watchAdapter();
  final tuningStore = support == null ? null : TuningBaselineFile(support);
  final bundledSetup = setupFromLegacy(bundled, const LegacySettings()).setup;
  SerialConnector? controllerCable(SourceConfig config, CartSetup selected) {
    if (selected.controller.kind != ControllerKind.excar ||
        config.excar != SourceMode.live) {
      return null;
    }
    try {
      return unit.controllerTransport(selected.controller.cable,
          (reason) => reportControllerCableSelection(notices, reason));
    } on Object catch (e) {
      notices.post(
          kind: 'setup',
          severity: NoticeSeverity.attention,
          title: 'Controller cable unavailable',
          body: e.toString(),
          dedupeKey: 'setup.controllerCable');
      return null;
    }
  }

  AccInput? accFor(CartSetup selected) {
    if (selected.accWiring != AccWiring.followsKey) return null;
    try {
      return unit.accInput();
    } on Object catch (e) {
      debugPrint('ACC input unavailable: $e');
      return null;
    }
  }

  DashBackend make(SourceConfig c, CartProfile profile, SessionLog log,
          CartSetup setup) =>
      makeBackend(c, assets,
          setup: setup,
          controllerTargetTrusted: !classifySetupChange(bundledSetup, setup)
              .any((change) =>
                  change == SetupChange.controller ||
                  change == SetupChange.controllerDriver),
          charger: setup.charger.kind == ChargerKind.lester
              ? chargerBle.connector
              : null,
          serial: controllerCable(c, setup),
          location: liveGps ? gps : null,
          cartInputs: profile.inputs,
          chargerNoticeAccepted: () => settings.chargerNoticeAccepted,
          pack: profile.battery.model(invertCurrent: profile.invertPackCurrent),
          batteryMonitor: profile.battery.monitor.running,
          batteryStore: LogBatteryStore(log.writer),
          mesh: usbMeshConnector,
          relayStore: relayStore,
          // The owner's headlight input on real controller data; the simulator
          // keeps its own toggle.
          acc: accFor(setup),
          lights: c.excar == SourceMode.sim ? null : sensedLights.input,
          // The simulated box's traffic never reaches the real history.
          messages: c.relay == RelayMode.live ? messages : MemoryMessageStore(),
          // Device clock checks only on a dash clock the RTC just confirmed.
          // The hardware clock carried on monotonically: right even when the
          // system clock is minutes off or set during a read.
          trustedClock: clockCheck.verifiedNow,
          tuningStore: tuningStore);
  // Where the cart is wired to the unit (QF), default to live
  // hardware (the controller over USB, the charger over BLE); elsewhere the
  // simulator. A saved choice in Settings and any --dart-define source
  // still win over this.
  DashBackend backend;
  try {
    backend = make(sources, profile, log, setup);
  } on Object catch (e) {
    // Keep the selected speed source if an optional device fails to compose.
    notices.post(
        kind: 'setup',
        severity: NoticeSeverity.attention,
        title: 'Starting with the controller only',
        body: e.toString());
    final driveOnly = setup.copyWith(
        charger: const ChargerSetup.none(),
        monitor: const MonitorSetup.none(),
        relayBox: RelayBoxKind.none);
    backend = makeBackend(sources, assets,
        setup: driveOnly,
        controllerTargetTrusted: false,
        serial: controllerCable(sources, driveOnly),
        cartInputs: profile.inputs,
        pack: profile.battery.model(invertCurrent: profile.invertPackCurrent));
  }

  final controller = DashController(
    volumeLimit: volumeLimit,
    backend: backend,
    settings: settings,
    registry: registry,
    homeLayout: homeLayout,
    sky: sky,
    profile: profile,
    trip: trip,
    // Simulated data gets its own throwaway trip and the media simulator.
    simTrip: TripTracker.memory(tripConfigFor(profile)),
    headUnit: unit,
    clockCheck: clockCheck,
    // Sends nothing until the owner turns on Settings › Sound.
    sound: switch (unit.audio()) {
      final a? => SoundSync(a, settings)..start(),
      null => null,
    },
    media: media ?? NoMediaSource(),
    simMedia: SimMediaSource(),
    albumArt: albumArt,
    chargerBle: chargerBle,
    wifi: unit.wifi(),
    phoneBluetooth: unit.phoneBluetooth(),
    simWifi: SimWifiSource(),
    faultLog: faultLog,
    sessionLog: log,
    offlineMaps: offlineMaps,
    controllerStore: controllerStore,
    activeSetup: setup,
    activeSetupRevision: activeSetupRevision,
    storageIssue: storageIssue,
    setupBackendFactory: make,
    setupCompatibility: packSetupCompatibility,
    mapTiles: MapTiles.network(profile.map, cacheDirectory: tileCache),
    weather: weather,
    notices: notices,
    relayStore: relayStore,
    lightingAuto: lightingAuto,
    sensedLights: sensedLights,
    messageSettings: messageSettings,
    speech: speech,
    // The head unit's Home key does what the rail's Home icon does.
    homeKey: (HomeKey.instance..attach()).presses,
  );
  // The parked-test probe's one-shot operator command (section 13): only
  // in a build with both write gates.
  if (kProbeTest && support != null) {
    ProbeCommandFile.attach(support, () => controller.probeDriveModes);
  }
  runApp(DashApp(
    controller: controller,
  ));
}

/// Builds an unstarted backend (the DashController starts it), turning the
/// modes not wired yet into readable errors. [serial] is the head unit's
/// controller cable (`excar: live` needs it).
DashBackend makeBackend(SourceConfig c, CartAssets assets,
    {CartSetup? setup,
    PackAdapter? monitorAdapter,
    bool controllerTargetTrusted = true,
    DateTime Function()? clock,
    Duration Function()? simElapsed,
    ChargerConnector? charger,
    SerialConnector? serial,
    LocationSource Function()? location,
    CartInputs? cartInputs,
    bool Function()? chargerNoticeAccepted,
    PackModel pack = const PackModel(),
    String batteryMonitor = 'none',
    BatteryEstimateStore? batteryStore,
    MeshConnector? mesh,
    RelayBoxStore? relayStore,
    LightsInput? lights,
    AccInput? acc,
    MessageStore? messages,
    DateTime? Function()? trustedClock,
    TuningBaselineStore? tuningStore}) {
  if (setup == null && c.excar == SourceMode.replay) {
    throw UnsupportedError(
        'Controller replay: captures are not bundled in the app yet');
  }
  if (setup == null &&
      c.charger != SourceMode.sim &&
      c.charger != SourceMode.live) {
    throw UnsupportedError('Charger ${c.charger.name} is not wired yet');
  }
  if (setup == null && c.relay == RelayMode.live && mesh == null) {
    throw UnsupportedError('Relay box live needs the USB transport '
        '(cart_mesh), which this build does not have');
  }
  // Retain the installed EXCAR cart's persistence policy. With no
  // controller, only an exclusively live Lester can seed durable state.
  final keepEstimate =
      setup == null || setup.controller.kind == ControllerKind.excar
          ? c.excar == SourceMode.live
          : setup.charger.kind == ChargerKind.lester &&
              c.charger == SourceMode.live &&
              charger != null &&
              monitorAdapter == null;
  final permitsControllerWrites = controllerTargetTrusted &&
      c.excar == SourceMode.live &&
      (setup == null ||
          (setup.controller.kind == ControllerKind.excar &&
              setup.controller.cable is AutoCable));
  return CoreBackend.create(c, assets,
      setup: setup,
      clock: clock,
      simElapsed: simElapsed,
      monitorAdapter: monitorAdapter,
      bridgeConnector: tcpBridgeConnector,
      chargerConnector: charger,
      serialConnector: serial,
      location: location,
      cartInputs: cartInputs,
      chargerNoticeAccepted: chargerNoticeAccepted,
      pack: pack,
      batteryMonitor: batteryMonitor,
      // Only the real cart's estimate is kept between runs.
      batteryStore: keepEstimate ? batteryStore : null,
      meshConnector: mesh,
      relayStore: relayStore,
      lights: lights,
      acc: acc,
      messageStore: messages,
      trustedClock: trustedClock,
      // Drive-mode writes exist only in a build made with
      // --dart-define=CARTDASH_CONTROLLER_WRITES=true, and only on the real
      // controller.
      controllerWrites: kControllerWrites && permitsControllerWrites,
      probeTest: kProbeTest && permitsControllerWrites,
      tuningStore: c.excar == SourceMode.live ? tuningStore : null);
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
