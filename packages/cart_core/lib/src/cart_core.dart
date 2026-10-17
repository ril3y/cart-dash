import 'dart:async';

import 'package:excar_driver/excar_driver.dart';
import 'package:excar_protocol/excar_protocol.dart';
import 'package:excar_tables/excar_tables.dart';
import 'package:lester_protocol/lester_protocol.dart';
import 'package:vehicle_bus/vehicle_bus.dart';

import 'battery_health.dart';
import 'charger_source.dart';
import 'charging_script.dart';
import 'confirmed_intent.dart';
import 'excar_source.dart';
import 'fault_views.dart';
import 'lights.dart';
import 'source_mode.dart';

/// Data files the sources need. Flutter apps load them with `rootBundle`;
/// desktop tools and tests use `package:cart_core/io.dart`.
class CartAssets {
  const CartAssets(
      {required this.tables, this.simSeedJson, this.replayCaptures});

  final ExcarTableStore tables;

  /// `excar_driver/assets/sim/cm7-2026-10-17.seed.json` (EXCAR sim mode).
  final String? simSeedJson;

  /// Parsed `.hex` captures (EXCAR replay mode).
  final List<List<CaptureLine>>? replayCaptures;

  /// Files an app must bundle for [fromReader], as
  /// `bundle path -> (package, path inside that package)`.
  static final Map<String, (String, String)> bundleFiles = Map.unmodifiable({
    'excar_tables/dash_map.json': ('excar_tables', 'assets/dash_map.json'),
    'excar_tables/manifest.json': ('excar_tables', 'assets/manifest.json'),
    for (final t in kKnownTables) ...{
      'excar_tables/tables/$t.json': ('excar_tables', 'assets/tables/$t.json'),
      'excar_tables/faults/$t.json': ('excar_tables', 'assets/faults/$t.json'),
    },
    'excar_driver/sim/cm7-2026-10-17.seed.json': (
      'excar_driver',
      'assets/sim/cm7-2026-10-17.seed.json'
    ),
  });

  /// Firmware tables bundled for apps.
  static const List<String> kKnownTables = [
    'TFW-P0300',
    'TFW-P0301',
    'TFW-P0302',
    'TFW-P0303',
    'TFW-P0304',
  ];

  /// Assets through [read] (e.g. Flutter's `rootBundle.loadString` under a
  /// prefix), with paths as the keys of [bundleFiles].
  static Future<CartAssets> fromReader(
          Future<String> Function(String bundlePath) read) async =>
      CartAssets(
        tables: ExcarTableStore((p) => read('excar_tables/$p')),
        simSeedJson: await read('excar_driver/sim/cm7-2026-10-17.seed.json'),
      );
}

/// Opens the TCP link to `tools/excar_tcp_bridge.py`.
typedef BridgeConnector = Future<SerialLink> Function(String host, int port);

/// The one object that owns the drivers. Everything else in the app reads
/// [bus]; only the built-in Charging screen receives [intentIssuer].
class CartCore {
  CartCore._({
    required this.config,
    required this.bus,
    required BusWriter writer,
    required ChargerBusSource charger,
    required ChargerCommandGate gate,
    required BodyLightsSource lights,
    required Future<SerialLink> Function() excarLinkFactory,
    required CartAssets assets,
    required DateTime Function() clock,
    required this.reconnectDelay,
    SimulatedCharger? simCharger,
    ChargingScript? chargingScript,
    this.simLights,
    ExcarControllerConfig controllerConfig = const ExcarControllerConfig(),
    LimitSettings limits = const LimitSettings(),
  })  : _writer = writer,
        _charger = charger,
        _gate = gate,
        _lights = lights,
        _excarLinkFactory = excarLinkFactory,
        _assets = assets,
        _now = clock,
        _simCharger = simCharger,
        _script = chargingScript,
        _controllerConfig = controllerConfig,
        _limits = limits;

  /// Builds the bus and the sources for [config].
  ///
  /// - EXCAR: `sim` (needs [CartAssets.simSeedJson]), `replay` (needs
  ///   [CartAssets.replayCaptures]), `bridge` (needs [bridgeConnector]);
  ///   `live` is not wired before M2 and throws [UnsupportedError].
  /// - Charger: `sim` ([simCharger] or a new [SimulatedCharger]), `live`
  ///   (needs [liveChargerTransport], e.g. lester_ble from the Flutter app);
  ///   `replay` / `bridge` throw [UnsupportedError] in M0.
  /// - [lights]: the `body.lights` input; default a [SimLightsToggle].
  /// - [simElapsed]: scenario clock for both simulators (default: real time
  ///   since creation).
  static CartCore create({
    required SourceConfig config,
    required CartAssets assets,
    BridgeConnector? bridgeConnector,
    ChargerTransport Function()? liveChargerTransport,
    SimulatedCharger? simCharger,
    LightsInput? lights,
    Duration Function()? simElapsed,
    DateTime Function()? clock,
    Duration? chargerPollInterval,
    Duration simChargeLength = const Duration(minutes: 3),
    Duration reconnectDelay = const Duration(seconds: 2),
    ExcarControllerConfig controllerConfig = const ExcarControllerConfig(),
    LimitSettings limits = const LimitSettings(),
  }) {
    final now = clock ?? DateTime.now;
    final sw = Stopwatch()..start();
    final elapsed = simElapsed ?? () => sw.elapsed;
    final bus = VehicleBus();
    final writer = bus.claimWriter();

    // ---- controller link -------------------------------------------------
    final Future<SerialLink> Function() excarLink;
    switch (config.excar) {
      case SourceMode.sim:
        final seed = assets.simSeedJson ??
            (throw ArgumentError('EXCAR sim needs CartAssets.simSeedJson'));
        excarLink = () async {
          final table = config.scenario == SimScenario.drive
              ? await assets.tables.varTable('TFW-P0301')
              : null;
          return SimulatedExcarLink.fromSeed(seed,
              scenarioTable: table, elapsed: elapsed);
        };
      case SourceMode.replay:
        final caps = assets.replayCaptures ??
            (throw ArgumentError(
                'EXCAR replay needs CartAssets.replayCaptures'));
        excarLink = () async => ReplayLink(caps);
      case SourceMode.bridge:
        final connect = bridgeConnector ??
            (throw ArgumentError('EXCAR bridge needs a bridgeConnector '
                '(package:cart_core/io.dart: tcpBridgeConnector)'));
        excarLink = () => connect(config.bridgeHost, config.bridgePort);
      case SourceMode.live:
        throw UnsupportedError('EXCAR live (USB serial) is wired in M2; '
            'use sim, replay or bridge');
    }

    // ---- charger transport -----------------------------------------------
    final ChargerTransport transport;
    SimulatedCharger? sim;
    ChargingScript? script;
    switch (config.charger) {
      case SourceMode.sim:
        sim = simCharger ?? SimulatedCharger(deviceId: 'SIM-CART');
        if (config.scenario == SimScenario.charging) {
          script =
              ChargingScript(sim, length: simChargeLength, elapsed: elapsed)
                ..apply();
        } else {
          ChargingScript.parkUnplugged(sim);
        }
        transport = sim;
      case SourceMode.live:
        final make = liveChargerTransport ??
            (throw ArgumentError(
                'charger live needs a liveChargerTransport (lester_ble)'));
        transport = make();
      case SourceMode.replay || SourceMode.bridge:
        throw UnsupportedError(
            'charger ${config.charger.name} is not wired in M0');
    }

    final charger = ChargerBusSource(
        transport: transport,
        writer: writer,
        mode: config.charger,
        pollInterval: chargerPollInterval ??
            (config.charger == SourceMode.sim
                ? const Duration(seconds: 1)
                : const Duration(seconds: 6)),
        clock: now);
    final gate = ChargerCommandGate(
        mode: config.charger,
        bus: bus,
        chargerReleased: () => charger.released,
        clock: now);
    final input = lights ?? SimLightsToggle();

    return CartCore._(
      config: config,
      bus: bus,
      writer: writer,
      charger: charger,
      gate: gate,
      lights: BodyLightsSource(input, writer, clock: now),
      excarLinkFactory: excarLink,
      assets: assets,
      clock: now,
      reconnectDelay: reconnectDelay,
      simCharger: sim,
      chargingScript: script,
      simLights: input is SimLightsToggle ? input : null,
      controllerConfig: controllerConfig,
      limits: limits,
    );
  }

  final SourceConfig config;

  /// Read side for everyone (widgets, built-in apps, mini-app host).
  final VehicleBus bus;

  /// Developer toggle for `body.lights` (null when a real input is used).
  final SimLightsToggle? simLights;
  final Duration reconnectDelay;

  final BusWriter _writer;
  final ChargerBusSource _charger;
  final ChargerCommandGate _gate;
  final BodyLightsSource _lights;
  final Future<SerialLink> Function() _excarLinkFactory;
  final CartAssets _assets;
  final DateTime Function() _now;
  final SimulatedCharger? _simCharger;
  final ChargingScript? _script;
  final ExcarControllerConfig _controllerConfig;
  final LimitSettings _limits;
  ExcarBusSource? _excar;
  Timer? _sweep;
  Timer? _scriptTimer;
  bool _started = false;
  Future<void>? _excarLoop;

  /// Hand ONLY to the built-in Charging screen's hold-to-confirm dialog.
  IntentIssuer get intentIssuer => _gate.issuer;

  /// Executes [ConfirmedIntent]s (M0: sim mode logs only).
  ChargerCommandGate get chargerCommands => _gate;

  bool get chargerReleased => _charger.released;

  /// The controller source of the current connection (null before the
  /// first connect).
  ExcarBusSource? get excar => _excar;

  void start() {
    if (_started) return;
    _started = true;
    _lights.start();
    _charger.start();
    _excarLoop = _runExcar();
    _sweep = Timer.periodic(
        const Duration(milliseconds: 250), (_) => _writer.sweepStale(_now()));
    final script = _script;
    if (script != null) {
      _scriptTimer = Timer.periodic(
          const Duration(milliseconds: 250), (_) => script.apply());
    }
  }

  Future<void> _runExcar() async {
    while (_started) {
      SerialLink? link;
      try {
        link = await _excarLinkFactory();
        final src = _excar = ExcarBusSource(
            link: link,
            tables: _assets.tables,
            writer: _writer,
            mode: config.excar,
            limits: _limits,
            controllerConfig: _controllerConfig,
            clock: _now);
        if (await src.connect()) await src.run();
      } on Object {
        _writer.put(Keys.ctrlLink, 'lost',
            quality: config.excar.quality,
            source: 'excar.${config.excar.name}',
            at: _now());
        _writer.markStale(source: 'excar.${config.excar.name}');
      }
      try {
        await link?.close();
      } on Object {
        // Already closed.
      }
      if (!_started) break;
      await Future<void>.delayed(reconnectDelay);
    }
  }

  // ---- read-only views for the built-in screens ---------------------------

  /// Fault names / effects / remedies for the identified firmware table
  /// (TFW-P0301 until the controller has been identified).
  Future<FaultCatalog> faultCatalog() async {
    final name = _excar?.info?.table ?? 'TFW-P0301';
    return faultCatalogFromTable(await _assets.tables.faultTable(name));
  }

  /// Reads the controller's fault and alarm history (bulk lane, every block
  /// read twice; READMEM only). Analog history fields are not exposed.
  /// Throws [StateError] when the controller is not connected.
  Future<FaultHistoryView> readFaultHistory() async {
    final src = _excar;
    if (src == null || src.info == null) {
      throw StateError('controller not connected');
    }
    final f = await src.controller.readFaults();
    final catalog = faultCatalogFromTable(f.faults.table);
    return faultHistoryFromDriver(f, catalog, _now());
  }

  /// Battery health from the charge history with `charger_health`.
  ///
  /// Sim: demo history from a separate in-memory simulator. Other modes
  /// need the read-only history sync (M2) and throw [UnsupportedError].
  Future<BatteryHealthView> batteryHealth(
      {List<WateringLog> watering = const []}) async {
    if (config.charger != SourceMode.sim) {
      throw UnsupportedError('battery health needs the charge-history sync '
          '(M2); only sim history is wired in M0');
    }
    final (history, total) = await simulatedChargeHistory();
    return evaluateBatteryHealth(
        history: history,
        now: _now(),
        totalCharges: total,
        watering: watering,
        source: 'charger.sim (demo history)');
  }

  /// "Release charger": drops the BLE link so the phone app can connect.
  Future<void> releaseCharger() => _charger.release();

  /// Takes the charger link back.
  void reclaimCharger() => _charger.reclaim();

  Future<void> stop() async {
    if (!_started) return;
    _started = false;
    _sweep?.cancel();
    _scriptTimer?.cancel();
    _excar?.stop();
    await _excarLoop;
    await _excar?.close();
    await _lights.stop();
    await _charger.dispose();
    await _gate.dispose();
    await _simCharger?.dispose();
    await simLights?.dispose();
  }
}
