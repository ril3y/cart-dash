import 'dart:async';
import 'dart:collection';
import 'dart:developer' as developer;

import 'package:bm2_client/testing.dart' show FakeNode;
import 'package:cart_setup/cart_setup.dart';
import 'package:excar_driver/excar_driver.dart';
import 'package:excar_protocol/excar_protocol.dart';
import 'package:excar_tables/excar_tables.dart';
import 'package:lester_protocol/lester_protocol.dart';
import 'package:location_source/location_source.dart';
import 'package:vehicle_bus/vehicle_bus.dart';

import 'acc.dart';
import 'battery_estimate.dart';
import 'battery_health.dart';
import 'cart_inputs.dart';
import 'charger_source.dart';
import 'charging_script.dart';
import 'confirmed_intent.dart';
import 'controller_views.dart';
import 'drive_modes.dart';
import 'excar_source.dart';
import 'fault_views.dart';
import 'gps.dart';
import 'lester_history.dart';
import 'lights.dart';
import 'link_log.dart';
import 'pack_adapters.dart';
import 'pack_fusion.dart';
import 'relay/message_store.dart';
import 'relay/ports.dart';
import 'relay/relay_box.dart';
import 'source_mode.dart';

/// Data files the sources need. Flutter apps load them with `rootBundle`;
/// desktop tools and tests use `package:cart_core/io.dart`.
///
/// The table store and captures go in and stay in: there is no getter for
/// them, so no driver object leaves cart_core through this class.
class CartAssets {
  const CartAssets(
      {required ExcarTableStore tables,
      this.simSeedJson,
      List<List<CaptureLine>>? replayCaptures})
      : _tables = tables,
        _replayCaptures = replayCaptures;

  final ExcarTableStore _tables;

  /// `excar_driver/assets/sim/cm7-2026-10-17.seed.json` (EXCAR sim mode).
  final String? simSeedJson;

  /// Parsed `.hex` captures (EXCAR replay mode).
  final List<List<CaptureLine>>? _replayCaptures;

  /// Files an app must bundle for [fromReader], as
  /// `bundle path -> (package, path inside that package)`.
  static final Map<String, (String, String)> bundleFiles = Map.unmodifiable({
    'excar_tables/dash_map.json': ('excar_tables', 'assets/dash_map.json'),
    'excar_tables/manifest.json': ('excar_tables', 'assets/manifest.json'),
    for (final f in kInputMapFiles)
      'excar_tables/input_maps/$f': ('excar_tables', 'assets/input_maps/$f'),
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

/// Opens the TCP link to `tools/excar_tcp_bridge.py`. Opaque: an app gets
/// one from `package:cart_core/io.dart` (`tcpBridgeConnector`) and hands it
/// to [CartCore.create]; it has no public member that returns a link.
final class BridgeConnector {
  const BridgeConnector(Future<SerialLink> Function(String host, int port) open)
      : _open = open;

  final Future<SerialLink> Function(String host, int port) _open;
}

/// Builds the live charger transport (BLE). Opaque like [BridgeConnector]:
/// `cart_ble` makes one for the Flutter app; nothing outside cart_core can
/// get the transport back out of it.
final class ChargerConnector {
  const ChargerConnector(ChargerTransport Function() open) : _open = open;

  final ChargerTransport Function() _open;
}

/// Opens the in-device read-only link to the controller (EXCAR `live`: the
/// FTDI cable on the head unit, via the app's USB-serial plugin). Opaque,
/// like [BridgeConnector]: an app builds one around its platform link and
/// hands it to [CartCore.create]; cart_core stays free of any plugin import
/// and has no public member that returns the link.
///
/// [release], when given, is the platform's own check that nothing it
/// opened for the controller still holds the port (for example an open
/// that answered after the core gave up on it, so no link ever reached the
/// core). A stop runs it after every link is closed and fails if it throws,
/// so a successful stop means the port is free.
final class SerialConnector {
  const SerialConnector(Future<SerialLink> Function() open,
      {Future<void> Function()? release})
      : _open = open,
        _release = release;

  final Future<SerialLink> Function() _open;
  final Future<void> Function()? _release;
}

/// What a [SerialConnector]'s link throws when the cable is not there at
/// all (not plugged in), as opposed to present but busy or refused:
/// `ctrl.link` then says `none` instead of `lost`.
abstract interface class SerialLinkAbsentException implements Exception {}

/// What a [SerialConnector] throws when it acquired a port, could not set
/// it up, and could not close it either: [held] may still hold the port.
/// The core keeps it and closes it again (as for any link whose close
/// failed) before it opens another, and a stop fails until it closes.
class SerialLinkSetupFailed implements Exception {
  SerialLinkSetupFailed(this.held, this.cause);
  final SerialLink held;
  final Object cause;
  @override
  String toString() => 'SerialLinkSetupFailed: $cause (port not released)';
}

/// The one object that owns the drivers. Everything else in the app reads
/// [bus]; only the built-in Charging screen receives [intentIssuer].
class CartCore {
  CartCore._({
    required this.config,
    required this.bus,
    required BusWriter writer,
    required ChargerBusSource? charger,
    required ChargerCommandGate gate,
    required BodyLightsSource lights,
    required BodyAccSource? acc,
    required GpsBusSource gps,
    required RelayBox? relay,
    required this.compositionIssues,
    required MessageStore? messages,
    required this.monitorActive,
    required Future<SerialLink> Function()? excarLinkFactory,
    Future<void> Function()? excarRelease,
    required CartAssets assets,
    required DateTime Function() clock,
    DateTime? Function()? trustedClock,
    required this.reconnectDelay,
    required this.silentRetryDelay,
    required void Function(String line) log,
    SimulatedCharger? simCharger,
    ChargingScript? chargingScript,
    this.simLights,
    ExcarControllerConfig controllerConfig = const ExcarControllerConfig(),
    LimitSettings limits = const LimitSettings(),
    CartInputs? cartInputs,
    BatteryEstimator? battery,
    required PackFusion packFusion,
    PackModel pack = const PackModel(),
    bool controllerWrites = false,
    bool probeTest = false,
    TuningBaselineStore? tuningStore,
  })  : _writer = writer,
        _probeTest = controllerWrites && probeTest,
        _controllerWrites = controllerWrites,
        _tuningStore = tuningStore ?? MemoryTuningBaselineStore(),
        _battery = battery,
        _packFusion = packFusion,
        _pack = pack,
        _cartInputs = cartInputs,
        _charger = charger,
        _gate = gate,
        _lights = lights,
        _acc = acc,
        _gps = gps,
        _relay = relay,
        _messages = messages,
        _excarLinkFactory = excarLinkFactory,
        _excarRelease = excarRelease,
        _linkLog = LinkLog(log, clock: clock),
        _assets = assets,
        _now = clock,
        _trustedClock = trustedClock,
        _simCharger = simCharger,
        _script = chargingScript,
        _controllerConfig = controllerConfig,
        _limits = limits;

  /// Builds the installed devices in [setup] using the source modes in [config].
  /// With a setup, each missing driver or connector is reported through
  /// [compositionIssues] and other devices keep running. Without a setup
  /// the legacy controller, charger and relay configuration applies.
  /// [monitorAdapter] supplies readings only for the configured monitor role.
  ///
  /// - EXCAR: `sim` (needs [CartAssets.simSeedJson]), `replay` (needs
  ///   `CartAssets(replayCaptures:)`), `bridge` (needs [bridgeConnector]),
  ///   `live` (needs [serialConnector]: the app's read-only USB-serial link
  ///   to the FTDI cable on the head unit).
  /// - Charger: `sim` ([simCharger] or a new [SimulatedCharger]), `live`
  ///   (needs [chargerConnector] from `cart_ble`, or [liveChargerTransport]);
  ///   `replay` / `bridge` throw [UnsupportedError] (not wired yet).
  /// - [lights]: the `body.lights` input (the app's [SelectableLightsInput]
  ///   on real data); default a [SimLightsToggle] when the controller is
  ///   simulated, otherwise none ([NoLightsInput]).
  /// - [location]: builds the `gps.*` input (the app passes the head unit's
  ///   receiver on Android); default with a simulated controller is a
  ///   [SimLocationSource] driving its demo loop at `drive.speed_mph`, so the
  ///   map and the speedometer agree; otherwise no receiver
  ///   ([NoLocationSource], `gps.fix` false).
  /// - [cartInputs]: the cart profile's controller input map (expected
  ///   controller identity + which variable carries each input). Used when
  ///   the connected controller matches it; otherwise the vendor default
  ///   from `excar_tables` (unverified) and [inputMap] says why.
  /// - [pack]: the cart profile's traction pack. With [batteryMonitor]
  ///   `none` (no BMS, no shunt), a [BatteryEstimator] publishes
  ///   `battery.*`, kept between runs in [batteryStore].
  /// - [chargerNoticeAccepted]: whether the owner accepted the app's
  ///   charger command notice; live charger commands stay blocked until it
  ///   returns true (default: never).
  /// - [simElapsed]: scenario clock for both simulators (default: real time
  ///   since creation).
  /// - Relay box ([SourceConfig.relay]): `off`, `sim` (a scripted box with
  ///   six relays; [simRelayNode] to supply one) or `live` (needs
  ///   [meshConnector] from `cart_mesh`). [relayStore] keeps the binding,
  ///   the accessory map and the last-on set; [messageStore] the message
  ///   history (default: in memory). `body.lights` never follows a relay:
  ///   with no [lights] input it has no value on real controller data
  ///   (owner, 2026-10-27).
  static CartCore create({
    required SourceConfig config,
    required CartAssets assets,
    CartSetup? setup,
    PackAdapter? monitorAdapter,
    BridgeConnector? bridgeConnector,
    SerialConnector? serialConnector,
    ChargerTransport Function()? liveChargerTransport,
    ChargerConnector? chargerConnector,
    SimulatedCharger? simCharger,
    LightsInput? lights,
    AccInput? acc,
    LocationSource Function()? location,
    Duration Function()? simElapsed,
    DateTime Function()? clock,
    DateTime? Function()? trustedClock,
    Duration? chargerPollInterval,
    Duration simChargeLength = const Duration(minutes: 3),
    Duration reconnectDelay = const Duration(seconds: 2),
    Duration silentRetryDelay = const Duration(seconds: 4),
    void Function(String line)? log,
    ExcarControllerConfig controllerConfig = const ExcarControllerConfig(),
    LimitSettings limits = const LimitSettings(),
    CartInputs? cartInputs,
    bool Function()? chargerNoticeAccepted,
    PackModel pack = const PackModel(),
    String batteryMonitor = 'none',
    BatteryEstimateStore? batteryStore,
    MeshConnector? meshConnector,
    RelayBoxStore? relayStore,
    MessageStore? messageStore,
    FakeNode? simRelayNode,
    bool controllerWrites = false,
    bool probeTest = false,
    TuningBaselineStore? tuningStore,
  }) {
    final now = clock ?? DateTime.now;
    final sw = Stopwatch()..start();
    final elapsed = simElapsed ?? () => sw.elapsed;
    final bus = VehicleBus();
    final writer = bus.claimWriter();

    // An installed role with a missing connector, fixture or unsupported
    // mode degrades independently. Legacy constructors retain their strict
    // argument checks.
    final issues = <String>[];
    T? assemble<T>(String role, T Function() make) {
      try {
        return make();
      } on Object catch (error) {
        if (setup == null) rethrow;
        issues.add('$role unavailable: $error');
        return null;
      }
    }

    Future<SerialLink> Function() makeController() {
      switch (config.excar) {
        case SourceMode.sim:
          final seed = assets.simSeedJson ??
              (throw ArgumentError('EXCAR sim needs CartAssets.simSeedJson'));
          return () async {
            final table = config.scenario == SimScenario.drive
                ? await assets._tables.varTable('TFW-P0301')
                : null;
            return SimulatedExcarLink.fromSeed(seed,
                scenarioTable: table, elapsed: elapsed);
          };
        case SourceMode.replay:
          final caps = assets._replayCaptures ??
              (throw ArgumentError(
                  'EXCAR replay needs CartAssets.replayCaptures'));
          return () async => ReplayLink(caps);
        case SourceMode.bridge:
          final connect = bridgeConnector ??
              (throw ArgumentError('EXCAR bridge needs a bridgeConnector '
                  '(package:cart_core/io.dart: tcpBridgeConnector)'));
          return () => connect._open(config.bridgeHost, config.bridgePort);
        case SourceMode.live:
          final connect = serialConnector ??
              (throw ArgumentError('EXCAR live (USB serial) needs a '
                  'serialConnector (the app provides the FTDI link)'));
          return connect._open;
      }
    }

    final excarLink =
        setup == null || setup.controller.kind == ControllerKind.excar
            ? assemble('Controller', makeController)
            : null;
    final excarRelease = excarLink != null && config.excar == SourceMode.live
        ? serialConnector?._release
        : null;

    SimulatedCharger? sim;
    ChargingScript? script;
    ChargerBusSource makeCharger() {
      final ChargerTransport transport;
      switch (config.charger) {
        case SourceMode.sim:
          sim = simCharger ?? SimulatedCharger(deviceId: 'SIM-CART');
          if (config.scenario == SimScenario.charging) {
            script =
                ChargingScript(sim!, length: simChargeLength, elapsed: elapsed)
                  ..apply();
          } else {
            ChargingScript.parkUnplugged(sim!);
          }
          transport = sim!;
        case SourceMode.live:
          final make = liveChargerTransport ??
              chargerConnector?._open ??
              (throw ArgumentError(
                  'charger live needs a chargerConnector (cart_ble)'));
          transport = make();
        case SourceMode.replay || SourceMode.bridge:
          throw UnsupportedError(
              'charger ${config.charger.name} is not wired yet');
      }

      return ChargerBusSource(
          transport: transport,
          writer: writer,
          mode: config.charger,
          pollInterval: chargerPollInterval ??
              (config.charger == SourceMode.sim
                  ? const Duration(seconds: 1)
                  : const Duration(seconds: 6)),
          clock: now);
    }

    final lester = setup == null || setup.charger.kind == ChargerKind.lester;
    final charger = lester ? assemble('Charger', makeCharger) : null;
    final gate = ChargerCommandGate(
        mode: config.charger,
        bus: bus,
        chargerReleased: () => charger?.released ?? false,
        unavailableReason: charger != null
            ? null
            : setup?.charger.kind == ChargerKind.none
                ? 'No charger on this cart'
                : 'No connected charger driver on this cart',
        noticeAccepted: chargerNoticeAccepted,
        link: charger,
        clock: now);
    final relay = setup == null || setup.relayBox == RelayBoxKind.battlemesh
        ? assemble(
            'Relay box',
            () => RelayBox.create(
                mode: config.relay,
                writer: writer,
                bus: bus,
                store: relayStore ?? MemoryRelayBoxStore(),
                messages: messageStore,
                connector: meshConnector,
                simNode: simRelayNode,
                clock: now))
        : null;
    // Simulated lights and GPS only go with the simulated cart: on real
    // controller data a missing input stays missing (no made-up values).
    // The headlights are the cart's own (its hand control and relays), so
    // `body.lights` is the headlight input the app passes (the owner's
    // choice in Lighting settings, e.g. the head unit's ILL wire), never a
    // relay box readback (owner, 2026-10-27).
    final simCart = excarLink != null && config.excar == SourceMode.sim;
    final input =
        lights ?? (simCart ? SimLightsToggle() : const NoLightsInput());
    final gps = location != null
        ? (assemble('GPS', location) ?? NoLocationSource())
        : (simCart
            ? SimLocationSource(
                speedMph: () => bus.latest(Keys.speedMph)?.asDouble ?? 0,
                clock: now)
            : NoLocationSource());

    // The pack in one vocabulary (`battery.*`): the charger and the
    // controller today; a BMS or shunt driver adds a PushedPackAdapter.
    final wantedRole = switch (setup?.monitor.kind) {
      MonitorKind.bms => PackRole.bms,
      MonitorKind.shunt => PackRole.shunt,
      _ => null,
    };
    final monitor = wantedRole != null && monitorAdapter?.role == wantedRole
        ? monitorAdapter
        : null;
    if (wantedRole != null && monitor == null) {
      issues.add('Battery monitor: no ${wantedRole.name} driver available');
    }
    final packFusion = PackFusion(
        bus: bus,
        writer: writer,
        adapters: [
          if (charger != null) LesterPackAdapter(),
          if (excarLink != null) ControllerPackAdapter(),
          if (monitor != null) monitor,
        ],
        clock: now);

    final configured = setup?.pack;
    final model = configured == null
        ? pack
        : PackModel(
            chemistry: PackChemistry.values.byName(configured.chemistry.name),
            nominalV: configured.nominalV,
            seriesCells: configured.seriesCells,
            ratedAh: configured.ratedAh,
            usableFraction: configured.usableFraction,
            invertCurrent:
                setup!.controller.currentSign == CurrentSign.chargePositive,
          );
    final simPack = simCart ||
        (excarLink == null &&
            monitor == null &&
            charger?.mode == SourceMode.sim);
    final battery = setup != null || batteryMonitor == 'none'
        ? BatteryEstimator(
            bus: bus,
            writer: writer,
            pack: model,
            store: batteryStore,
            phaseCapable: packFusion.adapters
                .any((a) => a.supports.contains(PackField.phase)),
            quality: simPack ? SignalQuality.sim : SignalQuality.live,
            clock: now)
        : null;

    BodyAccSource? accSource;
    // A physical key must not open a live trip over simulated speed or
    // charger telemetry. Absent devices have no say, even if their saved
    // operating mode is sim.
    final simulatedInputs = simCart || charger?.mode == SourceMode.sim;
    if (setup?.accWiring == AccWiring.followsKey && !simulatedInputs) {
      const issue = 'Head unit ACC input unavailable';
      if (acc == null) {
        issues.add(issue);
      } else {
        accSource =
            BodyAccSource(acc, writer, clock: now, onAvailability: (available) {
          if (available) {
            issues.remove(issue);
          } else if (!issues.contains(issue)) {
            issues.add(issue);
          }
        });
      }
    }

    return CartCore._(
      config: config,
      bus: bus,
      writer: writer,
      charger: charger,
      gate: gate,
      acc: accSource,
      lights: BodyLightsSource(input, writer, clock: now),
      gps: GpsBusSource(gps, writer, clock: now),
      relay: relay,
      compositionIssues: UnmodifiableListView(issues),
      messages: messageStore,
      monitorActive: monitor != null,
      excarLinkFactory: excarLink,
      excarRelease: excarRelease,
      assets: assets,
      clock: now,
      trustedClock: trustedClock,
      reconnectDelay: reconnectDelay,
      silentRetryDelay: silentRetryDelay,
      log: log ?? (line) => developer.log(line, name: 'cart_core.controller'),
      simCharger: sim,
      chargingScript: script,
      simLights: input is SimLightsToggle ? input : null,
      controllerConfig: controllerConfig,
      limits: limits,
      cartInputs: cartInputs,
      battery: battery,
      packFusion: packFusion,
      pack: model,
      controllerWrites:
          controllerWrites && setup?.controller.cable is! UsbCable,
      probeTest: probeTest,
      tuningStore: tuningStore,
    );
  }

  final SourceConfig config;

  /// Controller writes built into this app (drive modes); off by default.
  final bool _controllerWrites;

  /// The parked-test probe (design section 13): only with controller
  /// writes, and its own gate.
  final bool _probeTest;
  final TuningBaselineStore _tuningStore;

  /// Drive modes (docs/specs/2026-11-26-drive-modes.md): reads always; a
  /// change only when [controllerWrites] was given and the owner asks.
  late final DriveModeService driveModes = DriveModeService(
      CurrentTuningIo(() => _excar), _tuningStore,
      probeTest: _probeTest,
      clock: _now,
      log: (l) => _linkLog.note('drive modes', l));

  /// Read side for everyone (widgets, built-in apps, mini-app host).
  final VehicleBus bus;

  /// Developer toggle for `body.lights` (null when a real input is used).
  final SimLightsToggle? simLights;
  final Duration reconnectDelay;

  /// The wait between attempts while the cable is there but the
  /// controller is silent (`ctrl.link` = `off`: key off). Each attempt is
  /// a USB open and a run of GETINFO frames, so they are spaced a little
  /// further apart; key-on is still seen within about this + 2 s.
  final Duration silentRetryDelay;

  final BusWriter _writer;
  final ChargerBusSource? _charger;
  final ChargerCommandGate _gate;
  final BodyLightsSource _lights;
  final BodyAccSource? _acc;
  final GpsBusSource _gps;
  final RelayBox? _relay;

  /// The stable app ports remain available even when there is no box.
  /// They then have no transport, and use a private bus and ephemeral
  /// settings so actions on those ports cannot publish phantom devices.
  final MessageStore? _messages;
  late final RelayBox _relayPorts = _relay ?? _offlinePorts();
  RelayBox _offlinePorts() {
    final bus = VehicleBus();
    return RelayBox.create(
        mode: RelayMode.off,
        writer: bus.claimWriter(),
        bus: bus,
        store: MemoryRelayBoxStore(),
        messages: _messages);
  }

  /// Roles actually assembled. Link readiness comes from each role's
  /// normal link signal and can change without rebuilding the core.
  bool get controllerActive => _excarLinkFactory != null;
  bool get chargerActive => _charger != null;
  bool get relayActive => _relay != null && _relay.mode != RelayMode.off;
  final bool monitorActive;

  /// Whether the installed monitor contributed a reading on the latest fusion tick.
  bool get monitorReady =>
      monitorActive &&
      (_packFusion.reading(PackRole.bms) != null ||
          _packFusion.reading(PackRole.shunt) != null);
  final List<String> compositionIssues;

  final Future<SerialLink> Function()? _excarLinkFactory;
  final Future<void> Function()? _excarRelease;

  /// Reconnect attempts and their reasons, at a low rate.
  final LinkLog _linkLog;
  final CartAssets _assets;
  final DateTime Function() _now;

  /// Real time while the dash's clock is verified, else null (device clock
  /// checks are taken only then).
  final DateTime? Function()? _trustedClock;
  final SimulatedCharger? _simCharger;
  final ChargingScript? _script;
  final ExcarControllerConfig _controllerConfig;
  final LimitSettings _limits;
  ExcarBusSource? _excar;
  final CartInputs? _cartInputs;
  final BatteryEstimator? _battery;
  final PackFusion _packFusion;
  final PackModel _pack;
  List<InputMap>? _inputMaps;
  SerialLink? _excarLink;

  /// Controller links whose close failed: they may still hold the port, so
  /// a stop does not finish (and nothing else may open one) until they
  /// close.
  final Set<SerialLink> _unclosedLinks = {};

  /// Closes [_unclosedLinks] again; true when none is left.
  Future<bool> _releaseLinks() async {
    for (final link in [..._unclosedLinks]) {
      await _closeLink(link);
    }
    return _unclosedLinks.isEmpty;
  }

  Future<void> _closeLink(SerialLink link) async {
    try {
      await link.close();
      _unclosedLinks.remove(link);
    } on Object catch (e) {
      _unclosedLinks.add(link);
      _linkLog.note('lost', 'link close failed: $e');
    }
  }

  Timer? _sweep;
  Timer? _scriptTimer;
  bool _started = false;
  bool _stopped = false;
  final Completer<void> _stopSignal = Completer<void>();
  Future<void>? _excarLoop;

  /// Hand ONLY to the built-in Charging screen's hold-to-confirm dialog.
  IntentIssuer get intentIssuer => _gate.issuer;

  /// Executes [ConfirmedIntent]s: sim mode logs only; live mode sends to
  /// the charger and checks the effect.
  ChargerCommandGate get chargerCommands => _gate;

  /// Devices on this cart that keep their own history of charges (a
  /// capability: empty when none does). The Lester's is read over the live
  /// charger link; a simulated charger has no real history to import.
  late final List<ChargeHistorySource> historySources = [
    if (_charger case final charger? when charger.mode != SourceMode.sim)
      LesterChargeHistory(charger, trustedNow: _trustedClock),
  ];

  bool get chargerReleased => _charger?.released ?? false;

  /// Hand ONLY to the built-in Lighting app and its Home widget.
  AccessoryCommandPort get accessoryCommands => _relayPorts.accessories;

  /// Hand ONLY to the built-in Messages app.
  MeshMessagePort get meshMessages => _relayPorts.mesh;

  /// The simulated box's mesh traffic (`relay=sim` only, else null): tests
  /// and the developer, never an app.
  SimMeshKnobs? get simMesh => _relay?.simMesh;

  /// Hand ONLY to Settings › Devices › Relay box.
  BoxAdminPort get boxAdmin => _relayPorts;

  /// The relay box's state for the status bar and notices (read-only).
  RelayStatus get relayStatus => _relayPorts.status;
  Stream<RelayStatus> get relayStatusChanges => _relayPorts.statusChanges;

  /// A core runs once: after [stop] it cannot be started again.
  void start() {
    if (_started || _stopped) return;
    _started = true;
    _relay?.start();
    _lights.start();
    _acc?.start();
    _gps.start();
    _charger?.start();
    _packFusion.start();
    unawaited(_battery?.start());
    if (_excarLinkFactory case final factory?) _excarLoop = _runExcar(factory);
    _sweep = Timer.periodic(
        const Duration(milliseconds: 250), (_) => _writer.sweepStale(_now()));
    final script = _script;
    if (script != null) {
      _scriptTimer = Timer.periodic(
          const Duration(milliseconds: 250), (_) => script.apply());
    }
  }

  Future<void> _runExcar(Future<SerialLink> Function() open) async {
    final source = 'excar.${config.excar.name}';
    while (_started) {
      // An earlier link whose close failed may still hold the port: no new
      // one until it closes (retried each round).
      final released = await _releaseLinks();
      // stop() may have landed while a close was being retried.
      if (!_started) break;
      if (!released) {
        _linkLog.note('lost', 'waiting for the old link to close');
        await Future.any([
          Future<void>.delayed(reconnectDelay),
          _stopSignal.future,
        ]);
        continue;
      }
      SerialLink? link;
      try {
        link = await open();
        _excarLink = link;
        // stop() may have landed while the link was opening.
        if (!_started) break;
        final maps = await _loadInputMaps();
        final src = _excar = ExcarBusSource(
            link: link,
            tables: _assets._tables,
            writer: _writer,
            mode: config.excar,
            limits: _limits,
            nominalPackV: _pack.nominalV,
            invertPackCurrent: _pack.invertCurrent,
            controllerConfig: _controllerConfig,
            tuningWrites: _controllerWrites,
            cartInputs: _cartInputs == null ? null : cartInputsMap(_cartInputs),
            defaultInputMaps: maps,
            clock: _now);
        // ... or while the controller was being identified. While it is
        // silent (key off) the retries stay `off`: no `connecting` flicker.
        final quiet = bus.latest(Keys.ctrlLink)?.value == 'off';
        if (await src.connect(announce: !quiet)) {
          _linkLog.note('connected', src.tableName ?? '?');
          if (_started) await src.run();
          if (_started) _linkLog.note('lost', 'no answers mid-session');
        } else if (bus.latest(Keys.ctrlLink)?.value == 'off') {
          _linkLog.note('off', 'no reply to GETINFO (key off)');
        } else {
          _linkLog.note('lost', 'identify failed: ${src.lastError}');
        }
      } on SerialLinkSetupFailed catch (e) {
        // Acquired but neither set up nor released: ours to close.
        _unclosedLinks.add(e.held);
        _linkLog.note('lost', '$e');
        if (_started) {
          _writer.put(Keys.ctrlLink, 'lost',
              quality: config.excar.quality, source: source, at: _now());
          _writer.markStale(source: source);
        }
      } on SerialLinkAbsentException {
        // No cable: nothing to read.
        _linkLog.note('none', 'no cable');
        if (_started) {
          _writer.markStale(source: source);
          _writer.put(Keys.ctrlLink, 'none',
              quality: config.excar.quality, source: source, at: _now());
        }
      } on Object catch (e, st) {
        // ctrl.link 'lost' looks the same for a pulled cable and a table
        // mismatch; the log says which.
        developer.log('controller link lost',
            name: 'cart_core', error: e, stackTrace: st);
        _linkLog.note('lost', '$e');
        if (_started) {
          _writer.put(Keys.ctrlLink, 'lost',
              quality: config.excar.quality, source: source, at: _now());
          _writer.markStale(source: source);
        }
      } finally {
        _excarLink = null;
        if (link != null) await _closeLink(link);
      }
      if (!_started) break;
      final silent = bus.latest(Keys.ctrlLink)?.value == 'off';
      await Future.any([
        Future<void>.delayed(silent ? silentRetryDelay : reconnectDelay),
        _stopSignal.future
      ]);
    }
  }

  /// The shipped vendor-default input maps; none when they cannot be
  /// loaded (then only the cart profile's inputs can apply).
  Future<List<InputMap>> _loadInputMaps() async {
    try {
      return _inputMaps ??= await _assets._tables.inputMaps();
    } on Object catch (e) {
      developer.log('shipped input maps unreadable; cart profile only',
          name: 'cart_core', error: e);
      return _inputMaps = const [];
    }
  }

  /// The input map in use, null before the controller is identified.
  InputMapView? get inputMap {
    final src = _excar;
    return src == null ? null : inputMapView(src);
  }

  // ---- read-only views for the built-in screens ---------------------------

  /// Fault names / effects / remedies for the identified firmware table
  /// (TFW-P0301 until the controller has been identified).
  Future<FaultCatalog> faultCatalog() async {
    final name = _excar?.tableName ?? 'TFW-P0301';
    return faultCatalogFromTable(await _assets._tables.faultTable(name));
  }

  /// Reads the controller's fault and alarm history (bulk lane, every block
  /// read twice; READMEM only). Analog history fields are not exposed.
  /// Throws [StateError] when the controller is not connected.
  Future<FaultHistoryView> readFaultHistory() async {
    final src = _excar;
    if (src == null || src.tableName == null) {
      throw StateError('controller not connected');
    }
    final f = await src.readFaults();
    final catalog = faultCatalogFromTable(f.faults.table);
    return faultHistoryFromDriver(f, catalog, _now());
  }

  /// The controller's stored settings, grouped like the vendor tool's menus
  /// (READMEM only, every block read twice). Throws [StateError] when the
  /// controller is not connected.
  Future<ControllerReadout> readControllerSettings() =>
      readReadout(_connectedExcar(), ReadoutKind.settings, _now());

  /// Every live reading and state the vendor tool shows (READMEM only), or
  /// only those in [groups] (a faster partial read).
  Future<ControllerReadout> readControllerLive({Set<String>? groups}) =>
      readReadout(_connectedExcar(), ReadoutKind.live, _now(), groups: groups);

  /// Firmware and hardware identity, null before the controller connects.
  ControllerInfoView? get controllerInfo {
    final i = _excar?.info;
    if (i == null) return null;
    final id = i.identity;
    return ControllerInfoView(
      table: i.table,
      frameId: id.frameId,
      configId: id.configId,
      swId: id.swId,
      swVer: id.swVer,
      motId: id.motId,
      motType: id.motType,
      fwId: id.fwId,
      fwVer: id.fwVer,
    );
  }

  ExcarBusSource _connectedExcar() {
    final src = _excar;
    if (src == null || src.varTable == null) {
      throw StateError('controller not connected');
    }
    return src;
  }

  /// Battery health from the charge history with `charger_health`.
  ///
  /// Sim: demo history from a separate in-memory simulator (no
  /// [BatteryHealthView.observedLifetimeCharges]). Live: the charge
  /// history itself is read by [historySources] into the charge log, but
  /// a health analysis over it is not wired yet, so this throws
  /// [UnsupportedError] (unavailable, not a failed read).
  Future<BatteryHealthView> batteryHealth(
      {List<WateringLog> watering = const []}) async {
    if (_charger == null) {
      throw UnsupportedError('No charger history available');
    }
    if (config.charger != SourceMode.sim) {
      throw UnsupportedError('a battery health analysis of the live '
          "charger's history is not available yet");
    }
    final (history, total) = await simulatedChargeHistory();
    return evaluateBatteryHealth(
        history: history,
        now: _now(),
        totalCharges: total,
        watering: watering,
        pack: _pack,
        source: 'charger.sim (demo history)');
  }

  /// "Release charger": drops the BLE link so the phone app can connect.
  Future<void> releaseCharger() async => _charger?.release();

  /// Takes the charger link back.
  void reclaimCharger() => _charger?.reclaim();

  /// Reconnect to the charger now instead of after the backoff.
  void retryCharger() => _charger?.retryNow();

  /// Save pack state under the current writer before changing setup.
  void checkpointBattery() => _battery?.checkpoint();

  /// Stops every source and waits until the controller loop has ended. Safe
  /// at any moment, including while the controller link is still opening
  /// or connecting: the loop re-checks after each await, the source's stop
  /// is sticky, and the current link is closed so a pending connect fails
  /// fast instead of polling on.
  /// Stops everything, every part even when an earlier one fails (the
  /// first failure is rethrown at the end). Calling it again while it runs
  /// joins that stop; calling it after a failure retries only the parts
  /// that did not stop, so the hardware is free once a call returns
  /// normally (a second call never pretends otherwise).
  Future<void> stop() {
    if (_stopFinished || (!_started && !_stopBegun)) return Future.value();
    return _stopping ??= _stopAll().whenComplete(() => _stopping = null);
  }

  bool _stopBegun = false;
  bool _stopFinished = false;
  Future<void>? _stopping;
  final Set<String> _stopDone = {};

  Future<void> _stopAll() async {
    _started = false;
    _stopBegun = true;
    _stopped = true;
    if (!_stopSignal.isCompleted) _stopSignal.complete();
    _sweep?.cancel();
    _scriptTimer?.cancel();
    _excar?.stop();
    Object? failure;
    StackTrace? trace;
    Future<void> step(String part, Future<void>? Function() run) async {
      if (_stopDone.contains(part)) return;
      try {
        await run();
        _stopDone.add(part);
      } on Object catch (e, s) {
        failure ??= e;
        trace ??= s;
      }
    }

    // Close the current link to end the loop; the loop closes whatever it
    // opened (also one that finished opening during this stop).
    await step('excar link', () async {
      final link = _excarLink;
      if (link != null) await _closeLink(link);
    });
    await step('excar loop', () => _excarLoop);
    // Only a successful close frees the port: retry any that failed.
    await step('excar links', () async {
      for (final link in [..._unclosedLinks]) {
        await link.close();
        _unclosedLinks.remove(link);
      }
      // Anything the platform opened that never became a link.
      await _excarRelease?.call();
    });
    await step('excar', () => _excar?.close());
    await step('lights', _lights.stop);
    await step('acc', () => _acc?.stop());
    await step('relay', () => _relay?.stop());
    await step('gps', _gps.stop);
    await step('battery', () => _battery?.stop());
    await step('pack', _packFusion.stop);
    await step('charger', () => _charger?.dispose());
    await step('gate', _gate.dispose);
    await step('sim charger', () => _simCharger?.dispose());
    await step('sim lights', () => simLights?.dispose());
    final f = failure;
    if (f != null) Error.throwWithStackTrace(f, trace!);
    _stopFinished = true;
  }
}

/// [TuningIo] over whichever controller source is current (a new one is
/// made at every connect). Only [session] looks at the current source:
/// every other call goes to the source the session names, so an operation
/// never moves to a newer connection.
class CurrentTuningIo implements TuningIo {
  CurrentTuningIo(this._current);
  final ExcarBusSource? Function() _current;

  @override
  TuningSession? get session => _current()?.session;

  static TuningIo? _owner(TuningSession s) =>
      s.owner is TuningIo ? s.owner as TuningIo : null;

  @override
  String? writeUnavailable(TuningSession s) {
    final o = _owner(s);
    if (o == null) return 'controller not connected';
    return o.writeUnavailable(s); // null: writes available
  }

  @override
  Future<TuningSnapshot> read(TuningSession s) {
    final o = _owner(s);
    if (o == null) {
      return Future.error(const TuningSessionLost('controller not connected'));
    }
    return o.read(s);
  }

  @override
  Future<TuningWriteOutcome> write(TuningSession s, TuningParam p, int raw,
      {required String? Function(TuningInterlock) guard}) async {
    final o = _owner(s);
    if (o == null) {
      return const TuningWriteOutcome(TuningWriteResult.sessionLost);
    }
    return o.write(s, p, raw, guard: guard);
  }

  @override
  Future<TuningWriteOutcome> writeCalibration(
      TuningSession s, CalibrationParam p, int raw,
      {required String? Function(TuningInterlock) guard}) async {
    final o = _owner(s);
    if (o == null) {
      return const TuningWriteOutcome(TuningWriteResult.sessionLost);
    }
    return o.writeCalibration(s, p, raw, guard: guard);
  }
}
