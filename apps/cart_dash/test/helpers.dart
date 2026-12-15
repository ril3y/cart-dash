import 'dart:async';
import 'dart:io';

import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/app.dart';
import 'package:cart_dash/src/backend.dart';
import 'package:cart_dash/src/bluetooth/phone_bluetooth.dart';
import 'package:cart_dash/src/builtins.dart';
import 'package:cart_dash/src/cart_profile.dart';
import 'package:cart_dash/src/dash_controller.dart';
import 'package:cart_dash/src/head_unit/audio/sound_sync.dart';
import 'package:cart_dash/src/lighting/darkness.dart';
import 'package:cart_dash/src/lighting/lighting_auto_settings.dart';
import 'package:cart_dash/src/lighting/sensing.dart';
import 'package:cart_dash/src/log/session_log.dart';
import 'package:cart_dash/src/map/map_tiles.dart';
import 'package:cart_dash/src/map/offline/offline_maps.dart';
import 'package:cart_dash/src/media/album_art.dart';
import 'package:cart_dash/src/media/volume_limit.dart';
import 'package:cart_dash/src/messages/message_settings.dart';
import 'package:cart_dash/src/messages/message_speech.dart';
import 'package:cart_dash/src/registry.dart';
import 'package:cart_dash/src/settings.dart';
import 'package:cart_dash/src/shell/driving_hud.dart';
import 'package:cart_dash/src/time/clock_check.dart';
import 'package:cart_dash/src/trip/trip_tracker.dart';
import 'package:cart_dash/src/weather/weather_service.dart';
import 'package:cart_dash/src/widgets/home_layout.dart';
import 'package:cart_dash/src/wifi/wifi_source.dart';
import 'package:cart_log/cart_log.dart';
import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:location_source/location_source.dart';
import 'package:media_source/media_source.dart';

final kNow = DateTime(2026, 10, 17, 14, 41);

String loadProfileJson() => File(CartProfile.assetPath).readAsStringSync();

CartProfile loadProfile() => CartProfile.parse(loadProfileJson());

/// A [DashBackend] over a plain bus with fixed values (goldens, widget
/// tests). Records confirmed commands instead of executing anything.
class FakeBackend implements DashBackend {
  FakeBackend({
    this.config = const SourceConfig(),
    this.devices = const [],
    this.compositionIssues = const [],
    Map<String, Object?> values = const {},
    Set<String> stale = const {},
    this.health,
    this.history,
    this.chargerMode = SourceMode.sim,
    this.noticeAccepted,
  }) {
    put(values, stale: stale);
  }

  @override
  final SourceConfig config;
  @override
  final List<DashDevice> devices;
  @override
  final List<String> compositionIssues;
  @override
  final VehicleBus bus = VehicleBus();
  late final BusWriter _w = bus.claimWriter();

  /// The pack model over the devices' keys, as cart_core runs it: tests
  /// put the devices' values and the dash reads `battery.*`.
  late final PackFusion _pack = PackFusion(
      bus: bus,
      writer: _w,
      adapters: [LesterPackAdapter(), ControllerPackAdapter()]);
  final BatteryHealthView? health;
  final FaultHistoryView? history;

  /// The gate's mode: sim (logged only) by default; live has no charger
  /// link here, so it never gets past "charger link not ready".
  final SourceMode chargerMode;

  /// The app's notice acceptance (live gate only).
  final bool Function()? noticeAccepted;

  /// Charger commands go through a real gate (sim: logged only) whose
  /// issuer times the hold on the test's fake clock.
  late final ChargerCommandGate gate = ChargerCommandGate(
      mode: chargerMode,
      bus: bus,
      chargerReleased: () => _released,
      noticeAccepted: noticeAccepted,
      clock: clock.now);
  bool _claimed = false;
  bool started = false;
  List<CommandLogEntry> get commands => gate.log;
  final healthRequests = <List<WateringLog>>[];
  bool _released = false;
  bool _lights = false;
  int historyReads = 0;

  void put(Map<String, Object?> values,
      {Set<String> stale = const {},
      DateTime? at,
      bool updatePack = true,
      SignalQuality quality = SignalQuality.sim}) {
    for (final e in values.entries) {
      if (e.key == Keys.bodyLights) _lights = e.value == true;
      _w.publish(Signal(
        key: e.key,
        value: e.value,
        unit: Keys.spec(e.key)?.unit,
        quality: stale.contains(e.key) ? SignalQuality.stale : quality,
        timestamp: at ?? kNow,
        source: 'test',
      ));
    }
    if (updatePack) _pack.update(at ?? kNow);
  }

  @override
  ChargerCommandPort claimChargerCommands() {
    if (_claimed) throw StateError('charger commands already claimed');
    _claimed = true;
    return GateCommandPort(gate);
  }

  /// The relay box's three ports (fakes recording what they are asked).
  late final FakeAccessoryPort accessories = FakeAccessoryPort(put);
  late final FakeMeshPort mesh = FakeMeshPort();
  late final FakeAdminPort admin = FakeAdminPort(accessories);
  bool _accessoriesClaimed = false, _meshClaimed = false, _adminClaimed = false;

  @override
  AccessoryCommandPort claimAccessoryCommands() {
    if (_accessoriesClaimed) {
      throw StateError('accessory commands already claimed');
    }
    _accessoriesClaimed = true;
    return accessories;
  }

  @override
  MeshMessagePort claimMeshMessages() {
    if (_meshClaimed) throw StateError('mesh messages already claimed');
    _meshClaimed = true;
    return mesh;
  }

  bool _modesClaimed = false;

  /// A drive-mode service; by default over a controller that is never
  /// connected (tests may replace it before pumping).
  DriveModeService driveModes =
      DriveModeService(NoTuningIo(), MemoryTuningBaselineStore(durable: true));

  @override
  DriveModeService claimDriveModes() {
    if (_modesClaimed) throw StateError('drive modes already claimed');
    _modesClaimed = true;
    return driveModes;
  }

  @override
  BoxAdminPort claimBoxAdmin() {
    if (_adminClaimed) throw StateError('box admin already claimed');
    _adminClaimed = true;
    return admin;
  }

  @override
  RelayStatus get relayStatus => admin.status;

  @override
  Stream<RelayStatus> get relayStatusChanges => admin.statusChanges;

  @override
  void checkpointBattery() {}

  @override
  void start() {
    events?.add('start ${config.scenario.name}');
    started = true;
  }

  /// Shared event log across backends (ordering tests).
  List<String>? events;
  bool disposed = false;

  @override
  List<ChargeHistorySource> historySources = [];

  @override
  Future<BatteryHealthView> batteryHealth(
      {List<WateringLog> watering = const []}) async {
    healthRequests.add(watering);
    final h = health;
    if (h == null) throw UnsupportedError('no history');
    return h;
  }

  @override
  Future<FaultCatalog> faultCatalog() async => kCatalog;

  @override
  Future<FaultHistoryView> readFaultHistory() async {
    historyReads++;
    return history ?? (throw StateError('controller not connected'));
  }

  int chargerRetries = 0;

  /// Controller › Info: the input map in use.
  @override
  InputMapView? inputMap;

  ControllerReadout? settingsReadout;
  ControllerReadout? liveReadout;
  int settingsReads = 0;
  int liveReads = 0;

  @override
  Future<ControllerReadout> readControllerSettings() async {
    settingsReads++;
    return settingsReadout ?? (throw StateError('controller not connected'));
  }

  @override
  Future<ControllerReadout> readControllerLive({Set<String>? groups}) async {
    liveReads++;
    final l = liveReadout ?? (throw StateError('controller not connected'));
    if (groups == null) return l;
    return ControllerReadout(readAt: l.readAt, table: l.table, values: [
      for (final v in l.values)
        if (groups.contains(v.group)) v
    ]);
  }

  @override
  ControllerInfoView? controllerInfo;

  @override
  void retryCharger() => chargerRetries++;

  @override
  bool get chargerReleased => _released;

  @override
  Future<void> setChargerReleased(bool released) async {
    _released = released;
    put({
      Keys.chargerReleased: released,
      Keys.chargerLink: released ? 'released' : 'ready'
    });
  }

  @override
  bool? get simLights => _lights;

  @override
  void setSimLights(bool on) => put({Keys.bodyLights: on});

  @override
  Future<void> dispose() async {
    events?.add('dispose ${config.scenario.name}');
    disposed = true;
  }
}

final kCatalog = FaultCatalog('TFW-P0301', {
  17: const FaultInfo(
      code: 17,
      name: 'UnderVoltage',
      isFault: true,
      effect: 'ShutdownMotor;',
      remedy: '1. Battery Menu parameters are misadjusted.\n'
          '2. Non-controller system drain on battery.\n'
          '3. Battery resistance too high.'),
  23: const FaultInfo(
      code: 23,
      name: 'UnderVoltageCutback',
      isAlarm: true,
      remedy: '1. Normal operation. Fault shows that the batteries need '
          'recharging.'),
  24: const FaultInfo(
      code: 24,
      name: 'OverVoltageCutback',
      isAlarm: true,
      remedy: '1. Normal operation. Fault shows that regen braking currents '
          'elevated the battery voltage during regen braking.'),
  68: const FaultInfo(
      code: 68,
      name: 'GearFault',
      isAlarm: true,
      remedy: 'D/R signal both active'),
});

FaultHistoryView sampleHistory() => FaultHistoryView(
      readAt: kNow,
      faults: [
        for (final (i, t) in [(0, 269559), (1, 269562)])
          FaultHistoryEntry(
              alarm: false,
              order: i,
              slot: i + 1,
              code: 17,
              runtimeSeconds: t,
              mcState: 6,
              info: kCatalog[17]),
      ],
      alarms: [
        for (final (i, c, t) in [
          (0, 68, 279330),
          (1, 68, 279340),
          (2, 23, 279331),
        ])
          FaultHistoryEntry(
              alarm: true,
              order: i,
              slot: i + 4,
              code: c,
              runtimeSeconds: t,
              mcState: 6,
              info: kCatalog[c]),
      ],
    );

BatteryHealthView sampleHealth({int? observedCount}) => BatteryHealthView(
      grade: 'C',
      gradeLabel: BatteryHealthView.labelFor('C'),
      findings: const [
        HealthFindingView(
            id: 'charge.not_completing',
            severity: 'warning',
            title: 'Charges are not finishing normally',
            detail: '3 of the last 10 charges ended on a safety limit.',
            recommendation: 'Check electrolyte levels and connections.'),
        HealthFindingView(
            id: 'flooded.water_symptoms',
            severity: 'warning',
            title: 'Check your water',
            detail: 'Charging has changed in a way low electrolyte causes.',
            recommendation: 'Check every cell.'),
      ],
      needs: const [],
      wateringLine: 'Log your last watering to get reminders',
      wateringOverdue: false,
      equalizeLine: 'Last equalize: 15 charges ago',
      cycles: [
        for (var i = 1; i <= 30; i++)
          CycleSample(
              chargeId: i,
              ampHours: 60,
              minutes: i <= 20 ? 420 : 420 + (i - 20) * 17,
              postCharge: i == 15),
      ],
      totalCharges: 30,
      observedLifetimeCharges: observedCount,
      source: 'charger.sim (demo history)',
      at: kNow,
    );

/// Parked, connected, both sims (the dump's values).
Map<String, Object?> parked({bool lights = false}) => {
      Keys.ctrlLink: 'connected',
      Keys.chargerLink: 'ready',
      Keys.chargerReleased: false,
      Keys.chargerOtherClient: false,
      Keys.speedMph: 0.0,
      Keys.speedKmh: 0.0,
      Keys.motorRpm: 0,
      Keys.gear: 'N',
      Keys.powerKw: 0.0,
      Keys.packVoltage: 50.41,
      Keys.packCurrent: 0.0,
      Keys.packSocPct: 96.2,
      Keys.ctrlIgbtTempC: 35,
      Keys.ctrlMotorTempC: 30,
      Keys.ctrlOdometerKm: 232.8,
      Keys.ctrlLimitReason: null,
      Keys.faultCodes: <int>[],
      Keys.alarmCodes: <int>[],
      Keys.chargerCharging: false,
      Keys.chargerStage: 'idle',
      Keys.chargerAcPresent: false,
      Keys.bodyLights: lights,
      ...gpsAt(4),
    };

/// A GPS fix on the sim demo loop at its waypoint [i], heading for the
/// next one (made-up coordinates).
Map<String, Object?> gpsAt(int i, {bool fix = true}) {
  final loop = simLoop();
  final (lat, lon) = loop[i % loop.length];
  final (lat2, lon2) = loop[(i + 1) % loop.length];
  return {
    Keys.gpsFix: fix,
    Keys.gpsLat: lat,
    Keys.gpsLon: lon,
    Keys.gpsHeadingDeg: bearingDeg(lat, lon, lat2, lon2),
    Keys.gpsSpeedMph: 0.0,
    Keys.gpsAccuracyM: 4.0,
  };
}

/// Cruising at the 25 mph cap.
Map<String, Object?> cruising({bool lights = false}) => {
      ...parked(lights: lights),
      Keys.speedMph: 25.2,
      Keys.gear: 'F',
      Keys.powerKw: 6.4,
      Keys.packVoltage: 47.9,
      Keys.packCurrent: 133.6,
      Keys.packSocPct: 88.0,
      Keys.ctrlLimitReason: 'Speed cap 25',
    };

/// Equalize stage on the charger, parked.
Map<String, Object?> equalizing({bool lights = false}) => {
      ...parked(lights: lights),
      Keys.chargerCharging: true,
      Keys.chargerStage: 'equalize',
      Keys.chargerPhase: 2,
      Keys.chargerSocPct: 98,
      // The dash shows the pack's figure, never the charger's own.
      Keys.packSocPct: 98.0,
      Keys.chargerMinutesLeft: 52,
      Keys.chargerAmpHours: 141.6,
      Keys.chargerAcVolts: 238,
      Keys.chargerAcPresent: true,
      Keys.chargerVolts: 62.4,
      Keys.chargerAmps: 2.8,
    };

/// Builds a controller around [backend].
DashController controllerFor(
  FakeBackend backend, {
  ThemeChoice theme = ThemeChoice.auto,
  String app = 'builtin.home',
  String? page,
  Color? color,
  DashSettings? settings,
  AppRegistry? registry,
  HomeLayout? homeLayout,
  TripMeter? trip,
  DateTime Function()? clock,
  WifiSource? wifi,
  PhoneBluetooth? phoneBluetooth,
  OfflineMaps? offlineMaps,
  MediaSource? media,
  AlbumArtService? albumArt,
  SessionLog? sessionLog,
  BackendFactory? backendFactory,
  SoundSync? sound,
  WeatherService? weather,
  ClockCheck? clockCheck,
  Listenable? homeKey,
  LightingAutoSettings? lightingAuto,
  SensedLights? sensedLights,
  DarknessSource? darkness,
  MessageSpeech? speech,
  MessageSettings? messageSettings,
  LimitedVolume? volumeLimit,
}) =>
    DashController(
      backend: backend,
      settings: settings ?? DashSettings.memory(theme: theme, cartColor: color),
      registry: registry ?? AppRegistry.memory(builtInApps()),
      homeLayout: homeLayout,
      profile: loadProfile(),
      clock: clock ?? () => kNow,
      trip: trip == null
          ? null
          : TripTracker.memory(trip.config,
              meter: trip, clock: clock ?? () => kNow),
      initialApp: app,
      initialSettingsPage: page,
      media: media ?? SimMediaSource(),
      albumArt: albumArt,
      wifi: wifi,
      phoneBluetooth: phoneBluetooth,
      offlineMaps: offlineMaps,
      sessionLog: sessionLog,
      backendFactory: backendFactory,
      sound: sound,
      weather: weather,
      clockCheck: clockCheck,
      homeKey: homeKey,
      // Lighting rules off unless a test turns them on: they would add their
      // own commands to every relay test.
      lightingAuto: lightingAuto ?? LightingAutoSettings.manual(),
      sensedLights: sensedLights,
      darkness: darkness,
      speech: speech,
      messageSettings: messageSettings,
      volumeLimit: volumeLimit,
      // Never the network in tests: a drawn grid.
      mapTiles: const MapTiles.grid(),
    );

/// Pumps the full app at 1280x720, ratio 1.0, with the art decoded.
Future<DashController> pumpDash(WidgetTester tester, DashController c) async {
  tester.view.physicalSize = const Size(1280, 720);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(DashApp(controller: c));
  await settle(tester);
  return c;
}

/// Lets images decode and futures complete (real async), then pumps.
Future<void> settle(WidgetTester tester) async {
  final ctx = tester.element(find.byType(Scaffold).evaluate().isEmpty
      ? find.byType(MaterialApp)
      : find.byType(Scaffold));
  final p = loadProfile();
  await tester.runAsync(() async {
    for (final a in [
      p.stage.image,
      if (p.stage.mask != null) p.stage.mask!,
      p.side.image,
      if (p.side.mask != null) p.side.mask!,
    ]) {
      await precacheImage(AssetImage(a), ctx);
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
  });
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 120));
  }
}

/// A trip in progress: 3.4 mi this drive (since 14:05), 9.0 mi since the
/// charge that finished last night, 148 Wh/mi learned over 40 mi.
TripMeter sampleTrip() => TripMeter.fromJson(tripConfigFor(loadProfile()), {
      'total': {
        'km': 14.48,
        'ahOut': 31.2,
        'ahIn': 3.9,
        'whOut': 1495.0,
        'whIn': 196.0,
        'movingSeconds': 2460.0,
        'meteredKm': 14.48,
        'meteredWh': 1299.0,
        'unknownKm': 0.0,
      },
      'drive': {
        'startedAt': DateTime(2026, 10, 17, 14, 5).toIso8601String(),
        'base': {
          'km': 9.0,
          'ahOut': 19.6,
          'ahIn': 2.3,
          'whOut': 940.0,
          'whIn': 113.0,
          'movingSeconds': 1500.0,
          'meteredKm': 9.0,
          'meteredWh': 827.0,
          'unknownKm': 0.0,
        },
      },
      'sinceCharge': {
        'startedAt': DateTime(2026, 10, 16, 21, 12).toIso8601String(),
        'base': <String, Object?>{},
      },
      'lastDataAt': kNow.toIso8601String(),
      'lastSoc': 88.0,
      'whPerMile': 148.0,
      'learnedMiles': 40.0,
      'chargeSeen': true,
    });

/// Controller app samples (owner's cart, 2026-10-18 shape).
ControllerValue ctrlValue(String name, String label, String group, String text,
        {String? unit, bool retained = true, String? help}) =>
    ControllerValue(
        name: name,
        label: label,
        group: group,
        text: text,
        value: num.tryParse(text),
        unit: unit,
        help: help,
        retained: retained);

ControllerReadout sampleSettings() => ControllerReadout(
      readAt: kNow,
      table: 'TFW-P0301',
      values: [
        ctrlValue('BatNomVoltage', 'BAT Normal Voltage', 'Battery', '48.00',
            unit: 'V'),
        ctrlValue(
            'UnitUnderVoltTrip', 'Unit Under Voltage Trip', 'Battery', '30.00',
            unit: 'V'),
        ctrlValue('BatEmptyVolts', 'BDI Empty Volts', 'Battery', '42.00',
            unit: 'V', help: 'The empty voltage level'),
        ctrlValue('BatFullVolts', 'BDI Full Volts', 'Battery', '50.90',
            unit: 'V'),
        ctrlValue('BatUnderVoltageDeratingEnable', 'BAT UV Degrade Enable',
            'Battery', 'UV'),
        ctrlValue(
            'BatUNVDegradeVolt0', 'BAT UV Degrade Volt0', 'Battery', '42.00',
            unit: 'V'),
        ctrlValue(
            'BatUNVDegradeCoeff0', 'BAT UV Degrade Coeff0', 'Battery', '100',
            unit: '%'),
        ctrlValue(
            'BatUNVDegradeVolt1', 'BAT UV Degrade Volt1', 'Battery', '39.00',
            unit: 'V'),
        ctrlValue(
            'BatUNVDegradeCoeff1', 'BAT UV Degrade Coeff1', 'Battery', '50',
            unit: '%'),
        ctrlValue('MaxSpeedFwd', 'Max Speed Forward', 'Speed Control', '4500',
            unit: 'rpm'),
      ],
    );

ControllerReadout sampleLive() => ControllerReadout(
      readAt: kNow,
      table: 'TFW-P0301',
      values: [
        ctrlValue('DCVoltage', 'Battery Voltage', 'Monitor', '49.30',
            unit: 'V', retained: false),
        ctrlValue('MCStatus', 'MC State', 'State Monitor', '6',
            retained: false),
      ],
    );

/// A 48 V flooded charge as the recorder stores it: one sample a minute of
/// volts/amps (bulk 18 A up to 57.6 V, absorb tapering, finish, then
/// equalize at 62.4 V), the stage, Ah and SOC, from [start] for [minutes].
List<SampleRow> sampleChargeRows(DateTime start, int minutes) {
  final rows = <SampleRow>[];
  var ah = 0.0;
  String? lastStage;
  for (var m = 0; m <= minutes; m++) {
    final f = m / 420;
    final at = start.add(Duration(minutes: m));
    final (stage, v, a) = f < .45
        ? ('bulk', 48.6 + 9.0 * (f / .45), 18.0 - 1.0 * (f / .45))
        : f < .78
            ? (
                'absorb',
                57.6 + 1.2 * ((f - .45) / .33),
                13.8 * (1 - (f - .45) / .33) + 3.2
              )
            : f < .9
                ? (
                    'finish',
                    58.8 + 1.0 * ((f - .78) / .12),
                    3.2 - .3 * ((f - .78) / .12)
                  )
                : ('equalize', 62.4, 2.8);
    ah += a / 60;
    rows
      ..add(SampleRow(Keys.chargerVolts, at, value: v))
      ..add(SampleRow(Keys.chargerAmps, at, value: a))
      ..add(SampleRow(Keys.chargerAmpHours, at, value: ah));
    if (m % 10 == 0) {
      rows
        ..add(SampleRow(Keys.chargerSocPct, at,
            value: (35 + 65 * f).clamp(0, 100).roundToDouble()))
        ..add(SampleRow(Keys.chargerAcVolts, at, value: 238.0 - (m % 30) / 10))
        ..add(SampleRow(Keys.chargerBatteryTempC, at, value: 21.0 + 6 * f));
    }
    if (stage != lastStage || m % 10 == 0) {
      rows.add(SampleRow(Keys.chargerStage, at, text: stage));
      lastStage = stage;
    }
  }
  return rows;
}

/// A [SessionLog] holding past charges and (when [open]) one still running
/// that ends at [kNow] (the recorder resumes it on its first step).
SessionLog sampleChargeLog({bool open = true, bool sim = true}) {
  final store = MemoryLogStore();
  for (final (days, mins) in [(1, 452), (3, 407), (6, 380)]) {
    final start = kNow.subtract(Duration(days: days, hours: 2));
    final end = start.add(Duration(minutes: mins));
    store.addSamples(sampleChargeRows(start, mins));
    final s = store.insertSession(SessionRecord(
        type: SessionTypes.charge,
        sim: sim,
        startedAt: start,
        startKnown: true,
        lastSeenAt: end,
        endedAt: end,
        endReason: EndReasons.complete,
        startSoc: 35));
    const a = ChargeAnalyzer();
    store.putMetrics(s.id!, a.summarize(s, store.samples(a.inputs, start, end)),
        version: a.version);
  }
  if (open) {
    final start = kNow.subtract(const Duration(minutes: 395));
    store.addSamples(sampleChargeRows(start, 395));
    store.insertSession(SessionRecord(
        type: SessionTypes.charge,
        sim: sim,
        startedAt: start,
        startKnown: true,
        lastSeenAt: kNow,
        startSoc: 35));
  }
  return SessionLog(store, clock: () => kNow);
}

/// A drive as the recorder stores it, every 2 s from [start] for
/// [minutes]: speed in stop-and-go waves up to ~15 mph, pack amps with the
/// speed (regen on the slow-downs), volts sagging 25 mΩ from a resting
/// [restV], SOC, temperatures, the odometer, and the route around the sim
/// demo loop. [current] / [odometer]: whether the controller publishes them.
List<SampleRow> sampleTripRows(DateTime start, int minutes,
    {double restV = 50.6,
    double whScale = 1,
    bool current = true,
    bool odometer = true}) {
  final rows = <SampleRow>[];
  final loop = simLoop();
  var km = 232.8, pos = 0.0, soc = 90.0;
  double? lastMph;
  for (var s = 0; s <= minutes * 60; s += 2) {
    final at = start.add(Duration(seconds: s));
    final wave = (s % 240) / 240;
    final mph =
        s < 10 || wave > .9 ? 0.0 : 15 * (1 - (2 * wave - 1).abs() * .6);
    final decel = lastMph != null && mph < lastMph - 0.05;
    lastMph = mph;
    final a = mph == 0 ? 1.5 : (decel ? -25.0 : (18 + mph * 5) * whScale);
    final v = restV - 0.025 * a;
    km += mph * 1.609344 * 2 / 3600;
    soc -= a > 0 ? a * 2 / 3600 / 2.2 : 0;
    pos += mph * 2 / 3600 * 40;
    final i = pos.floor() % loop.length;
    final f = pos - pos.floor();
    final (la1, lo1) = loop[i];
    final (la2, lo2) = loop[(i + 1) % loop.length];
    rows
      ..add(SampleRow(Keys.speedMph, at, value: mph))
      ..add(SampleRow(Keys.gpsLat, at, value: la1 + (la2 - la1) * f))
      ..add(SampleRow(Keys.gpsLon, at, value: lo1 + (lo2 - lo1) * f));
    if (current) {
      rows
        ..add(SampleRow(Keys.packCurrent, at, value: a))
        ..add(SampleRow(Keys.packVoltage, at, value: v));
    }
    if (odometer && s % 30 == 0) {
      rows.add(SampleRow(Keys.ctrlOdometerKm, at,
          value: (km * 10).floorToDouble() / 10));
    }
    if (s % 60 == 0) {
      rows
        ..add(SampleRow(Keys.packSocPct, at, value: soc.roundToDouble()))
        ..add(SampleRow(Keys.ctrlMotorTempC, at, value: 30 + s / 120))
        ..add(SampleRow(Keys.ctrlIgbtTempC, at, value: 28 + s / 200));
    }
  }
  return rows;
}

/// A [SessionLog] holding six past trips (one a day, the pack sagging a
/// little more each time) and, when [open], one still running that ends at
/// [kNow] (the recorder resumes it on its first step).
SessionLog sampleTripLog(
    {bool open = true,
    bool sim = true,
    bool current = true,
    bool odometer = true}) {
  final store = MemoryLogStore();
  const a = TripAnalyzer();
  for (var d = 6; d >= 1; d--) {
    final start = kNow.subtract(Duration(days: d, hours: 3));
    const mins = 34;
    final end = start.add(const Duration(minutes: mins));
    store.addSamples(sampleTripRows(start, mins,
        restV: 50.2 + d * 0.1,
        whScale: 1 + (6 - d) * 0.03,
        current: current,
        odometer: odometer));
    final s = store.insertSession(SessionRecord(
        type: SessionTypes.trip,
        sim: sim,
        startedAt: start,
        startKnown: true,
        lastSeenAt: end,
        endedAt: end,
        endReason: EndReasons.keyOff,
        startSoc: 90));
    store.putMetrics(s.id!, a.summarize(s, store.samples(a.inputs, start, end)),
        version: a.version);
  }
  if (open) {
    final start = kNow.subtract(const Duration(minutes: 22));
    store.addSamples(
        sampleTripRows(start, 22, current: current, odometer: odometer));
    store.insertSession(SessionRecord(
        type: SessionTypes.trip,
        sim: sim,
        startedAt: start,
        startKnown: true,
        lastSeenAt: kNow,
        startSoc: 90));
  }
  return SessionLog(store, clock: () => kNow);
}

// ---- relay box fakes ------------------------------------------------------

final class FakeHold implements AccessoryHold {
  FakeHold(this.id, this.on) : startedAt = clock.now();
  final DateTime startedAt;
  @override
  final String id;
  @override
  final bool on;
}

class _FakeWatch implements AccessoryWatch {
  _FakeWatch(this.port);
  final FakeAccessoryPort port;
  @override
  void cancel() => port.watchers--;
}

/// [AccessoryCommandPort] over the fake bus: a command that succeeds puts
/// the readback on the bus, as the box would. [pending] holds commands in
/// flight; [outcome] picks how they end.
class FakeAccessoryPort implements AccessoryCommandPort {
  FakeAccessoryPort(this._put, {AccessoryMap? map}) : map = map ?? kSix;

  final void Function(Map<String, Object?> values) _put;
  AccessoryMap map;
  final calls = <String>[];
  final unavailable = <String, String>{};
  final chips = <String, String>{};
  List<String> restorableIds = [];
  @override
  bool moving = false;
  Completer<void>? pending;
  AccessoryOutcome outcome = AccessoryOutcome.confirmed;
  int watchers = 0;
  // ignore: close_sinks -- nothing ever fires it; lives with the test.
  final _changes = StreamController<void>.broadcast();
  final _toasts = StreamController<String>.broadcast();

  void toast(String text) => _toasts.add(text);

  @override
  Stream<void> get changes => _changes.stream;
  @override
  Stream<String> get toasts => _toasts.stream;
  @override
  List<AccessoryConfig> get accessories => map.accessories;

  @override
  String? unavailableReason(String id) =>
      unavailable[id] ?? (map[id] == null ? 'Not set up' : null);

  @override
  bool needsHold(String id, {required bool on}) {
    final a = map[id];
    if (a == null) return false;
    return (a.tier == AccessoryTier.guarded &&
            a.kind != AccessoryKind.momentary) ||
        (a.lockWhileMoving && !on && moving);
  }

  @override
  String? blockedReason(String id,
      {required bool on, AccessorySurface from = AccessorySurface.app}) {
    final why = unavailableReason(id);
    if (why != null) return why;
    if (from == AccessorySurface.homeWidget &&
        map[id]!.tier == AccessoryTier.guarded) {
      return 'Open Lighting';
    }
    return null;
  }

  Future<AccessoryResult> _apply(String id, bool on) async {
    final p = pending;
    if (p != null) await p.future;
    if (outcome == AccessoryOutcome.confirmed) {
      _put({Keys.accessory(id): on, Keys.accessorySource(id): 'self'});
    }
    return AccessoryResult(
        outcome,
        outcome == AccessoryOutcome.notConfirmed
            ? "Didn't switch, tap to retry"
            : null);
  }

  @override
  Future<AccessoryResult> set(String id,
      {required bool on, AccessorySurface from = AccessorySurface.app}) async {
    calls.add(
        'set $id $on${from == AccessorySurface.homeWidget ? ' widget' : ''}');
    final why = blockedReason(id, on: on, from: from);
    if (why != null) return AccessoryResult(AccessoryOutcome.refused, why);
    if (needsHold(id, on: on)) {
      return const AccessoryResult(AccessoryOutcome.refused, 'Hold to confirm');
    }
    return _apply(id, on);
  }

  @override
  AccessoryHold beginHold(String id, {required bool on}) => FakeHold(id, on);

  @override
  Future<AccessoryResult> releaseHold(AccessoryHold hold) async {
    // Timed like the real port: a hold under [holdTime] does nothing.
    if (hold is FakeHold && clock.now().difference(hold.startedAt) < holdTime) {
      return const AccessoryResult(AccessoryOutcome.refused, 'Hold to confirm');
    }
    calls.add('hold ${hold.id} ${hold.on}');
    if (hold.id == kAllLightsOff) return _allOff();
    return _apply(hold.id, hold.on);
  }

  @override
  Duration get holdTime => const Duration(milliseconds: 800);

  @override
  Future<AccessoryResult> press(String id,
      {AccessorySurface from = AccessorySurface.app}) async {
    calls.add('press $id');
    final why = blockedReason(id, on: true, from: from);
    if (why != null) return AccessoryResult(AccessoryOutcome.refused, why);
    return _apply(id, true);
  }

  @override
  Future<void> release(String id) async {
    calls.add('release $id');
    _put({Keys.accessory(id): false});
  }

  @override
  String? chip(String id) => chips[id];

  @override
  List<String> get restorable => restorableIds;

  @override
  Future<List<String>> restore() async {
    calls.add('restore');
    for (final id in restorableIds) {
      _put({Keys.accessory(id): true});
    }
    restorableIds = [];
    return const ['restored'];
  }

  /// The ILL input still reads the headlights on after All lights off.
  bool illStillOn = false;

  @override
  String? get allLightsOffBlocked => null;

  @override
  bool get allLightsOffNeedsHold => moving;

  @override
  Future<AccessoryResult> allLightsOff() async {
    calls.add('allOff');
    if (moving) {
      return const AccessoryResult(
          AccessoryOutcome.refused, 'Hold to turn the lights off');
    }
    return _allOff();
  }

  AccessoryResult _allOff() {
    _put({
      for (final a in map.accessories)
        if (a.id.startsWith('light.')) Keys.accessory(a.id): false,
    });
    return AccessoryResult(AccessoryOutcome.confirmed,
        illStillOn ? kDashSwitchHint : 'Lights off');
  }

  @override
  AccessoryWatch watch() {
    watchers++;
    return _FakeWatch(this);
  }
}

/// [MeshMessagePort] over an in-memory store; records what it sends.
class FakeMeshPort implements MeshMessagePort {
  final MemoryMessageStore store = MemoryMessageStore();
  String? blocked;
  final sent = <String>[];
  final reads = <String>[];
  // ignore: close_sinks -- lives with the test.
  final _inbound = StreamController<MeshInbound>.broadcast();

  @override
  String link = 'ready';
  @override
  MeshSelf? self = const MeshSelf('CA27DA5B0C5E0001', '9F9F9F9F');
  @override
  MessageView get view => store;
  @override
  Stream<MeshInbound> get inbound => _inbound.stream;
  @override
  String? get sendBlockedReason => blocked;
  @override
  SanitizedText preview(String text) => sanitizeMessage(text);

  @override
  Future<int> send(String conv, String text) async {
    if (blocked != null) throw MeshSendBlocked(blocked!);
    sent.add('$conv $text');
    return store.add(MeshMessage(
        conv: conv,
        dir: MessageDir.outbound,
        body: sanitizeMessage(text).text,
        at: kNow,
        state: SendState.sent));
  }

  @override
  Future<int> resend(int id, {bool confirmed = false}) async {
    final m = store.message(id)!;
    return send(m.conv, m.body);
  }

  @override
  Future<void> markHeard(int id) async => store.markMessageRead(id);

  @override
  Future<void> markRead(String conv, DateTime through) async {
    reads.add(conv);
    store.setLastRead(conv, through);
  }

  @override
  Future<void> setPetname(String node, String? name,
      {bool starred = false}) async {
    if (name == null) {
      store.removePetname(node);
    } else {
      store.setPetname(Petname(node, name, starred: starred));
    }
  }

  @override
  Future<int> importPetnames() async => 0;
  @override
  List<MeshPeer> peers = const [];
  @override
  Future<ReceiptPolicy> receiptPolicy() async =>
      const ReceiptPolicy(read: false, delivery: true);
  @override
  Future<ReceiptPolicy> setReadReceipts(bool on) async =>
      ReceiptPolicy(read: on, delivery: true);
  @override
  void setDraft(String conv, String? draft) => store.setDraft(conv, draft);

  /// A message arrives (stored, then announced as `MeshService` does).
  int receive(String conv, String from, String body, {DateTime? at, int? rec}) {
    final id = store.add(MeshMessage(
        conv: conv,
        dir: MessageDir.inbound,
        peer: from,
        body: body,
        at: at ?? kNow,
        box: self?.nodeId,
        rec: rec));
    final name = store.petname(from);
    _inbound.add(MeshInbound(
        id: id,
        conv: conv,
        from: from,
        dm: conv.startsWith('dm:'),
        petname: name?.name,
        starred: name?.starred ?? false));
    return id;
  }
}

class FakeAdminPort implements BoxAdminPort {
  FakeAdminPort(this._accessories);
  final FakeAccessoryPort _accessories;
  final calls = <String>[];
  final _status = StreamController<RelayStatus>.broadcast();
  RelayStatus _current =
      const RelayStatus(mode: 'off', link: 'off', transport: 'none');
  String? clickBlocked;
  List<ConsoleLogLine> log = const [];

  void setStatus(RelayStatus s) {
    _current = s;
    _status.add(s);
  }

  @override
  RelayStatus get status => _current;
  @override
  Stream<RelayStatus> get statusChanges => _status.stream;
  @override
  AccessoryMap get accessoryMap => _accessories.map;

  /// Holds a save until completed (the spinner).
  Completer<void>? mapGate;

  /// Makes the next saves fail.
  Exception? mapError;

  @override
  Future<void> setAccessoryMap(AccessoryMap map) async {
    calls.add('map');
    await mapGate?.future;
    if (mapError case final e?) throw e;
    _accessories.map = map;
  }

  @override
  Future<BoxBinding> bind() async {
    calls.add('bind');
    return BoxBinding(nodeId: _current.boxNodeId!, publicKey: 'AB' * 32);
  }

  @override
  Future<void> forget() async => calls.add('forget');

  @override
  Future<String> clickTest(String role) async {
    calls.add('click $role');
    return '$role (pin 1): 0 -> 1 (pulse 300ms)';
  }

  @override
  String? get clickTestBlocked => clickBlocked;
  @override
  AccessoryHold beginDisable(String controllerId) =>
      FakeHold('disable:$controllerId', true);
  @override
  Future<void> disableController(AccessoryHold hold) async =>
      calls.add(hold.id);
  @override
  List<ConsoleLogLine> get consoleLog => log;
  @override
  Future<void> reprovision() async => calls.add('reprovision');
}

/// A bound, ready simulated box (sim mode) for the relay screens.
RelayStatus readyRelay({BlePosture ble = BlePosture.pinSet}) => RelayStatus(
      mode: 'sim',
      link: 'ready',
      transport: 'usb',
      binding: BoxBinding(nodeId: 'CA27DA5B0C5E0001', publicKey: '9F' * 32),
      boxNodeId: 'CA27DA5B0C5E0001',
      boxFingerprint: '9F9F9F9F',
      ble: ble,
    );

/// Bus values for a ready relay box with every channel read back off.
Map<String, Object?> relayReady({Map<String, bool> on = const {}}) => {
      Keys.relayLink: 'ready',
      Keys.relayTransport: 'usb',
      for (final a in kSix.accessories) ...{
        Keys.accessory(a.id): on[a.id] ?? false,
        Keys.accessorySource(a.id): 'self',
      },
    };

/// Six switched functions, all active-high: the relay screens' fixture (the
/// shipped default map has two relays).
final kSix = AccessoryMap([
  for (final (id, role) in const [
    ('light.low_beam', 'RELAY_1'),
    ('light.high_beam', 'RELAY_2'),
    ('light.running', 'RELAY_3'),
    ('horn', 'RELAY_4'),
    ('light.rope', 'RELAY_5'),
    ('light.overhead', 'RELAY_6'),
  ])
    AccessoryCatalog.config(id, RelayChannel(role)).copyWith(activeLow: false),
]);

/// A drive-mode controller for goldens and page tests: the reference tune
/// on the supported controller, every interlock satisfied unless changed.
class GoldenTuningIo implements TuningIo {
  TuningVector vector = kOwnerControllerProfile.reference;
  TuningCalibration calibration = kOwnerControllerProfile.referenceCalibration;
  bool? park = true;
  bool? forward = false, reverse = false;
  String token = 'golden-1';
  String? unavailable;

  /// The reply to every frame; anything but ok leaves the vector unchanged.
  TuningWriteResult result = TuningWriteResult.ok;
  final writes = <String>[];
  @override
  TuningSession? get session =>
      TuningSession(this, 1, kOwnerControllerProfile.key, token);
  @override
  String? writeUnavailable(TuningSession s) => unavailable;
  @override
  Future<TuningSnapshot> read(TuningSession s) async => TuningSnapshot(
        session: s,
        vector: vector,
        calibration: calibration,
        retain: 0,
        interlock: TuningInterlock(
            motorRpmRaw: 0,
            throttleRaw: 0,
            throttleSwitch: false,
            parkBrake: park,
            activeFault: 0,
            stillFor: const Duration(seconds: 10),
            forward: forward,
            reverse: reverse),
      );
  @override
  Future<TuningWriteOutcome> write(TuningSession s, TuningParam p, int raw,
      {required String? Function(TuningInterlock) guard}) async {
    final il = (await read(s)).interlock;
    final r = guard(il);
    if (r != null) return TuningWriteOutcome(TuningWriteResult.interlocked, r);
    writes.add(p.varName);
    if (result != TuningWriteResult.ok) return TuningWriteOutcome(result);
    vector = vector.withValue(p, raw);
    return const TuningWriteOutcome(TuningWriteResult.ok);
  }

  @override
  Future<TuningWriteOutcome> writeCalibration(
      TuningSession s, CalibrationParam p, int raw,
      {required String? Function(TuningInterlock) guard}) async {
    final il = (await read(s)).interlock;
    final r = guard(il);
    if (r != null) return TuningWriteOutcome(TuningWriteResult.interlocked, r);
    writes.add(p.varName);
    if (result != TuningWriteResult.ok) return TuningWriteOutcome(result);
    calibration = TuningCalibration(
        deadband: calibration.deadband, max: calibration.max, offset: raw);
    return const TuningWriteOutcome(TuningWriteResult.ok);
  }
}

/// Words and icons under [within] whose glyphs meet the driving HUD's
/// rect: each as "text at rect". Empty when nothing hides behind it (or
/// there is no HUD).
List<String> behindHud(WidgetTester tester, Finder within) {
  final huds = find.byType(DrivingHud);
  if (huds.evaluate().isEmpty) return const [];
  final hud = tester.getRect(huds);
  final out = <String>[];
  for (final e in find
      .descendant(
          of: within,
          matching: find.byWidgetPredicate((w) =>
              (w is RichText && w.text.toPlainText().trim().isNotEmpty) ||
              w is Icon))
      .evaluate()) {
    final box = e.renderObject;
    if (box is! RenderBox || !box.hasSize || !box.attached) continue;
    var local = Offset.zero & box.size;
    if (box is RenderParagraph) {
      final boxes = box.getBoxesForSelection(TextSelection(
          baseOffset: 0, extentOffset: box.text.toPlainText().length));
      if (boxes.isEmpty) continue;
      local =
          boxes.map((b) => b.toRect()).reduce((a, b) => a.expandToInclude(b));
    }
    final r = MatrixUtils.transformRect(box.getTransformTo(null), local);
    if (r.isEmpty || !r.overlaps(hud)) continue;
    final w = e.widget;
    out.add('${w is RichText ? w.text.toPlainText() : w} at $r');
  }
  return out;
}
