/// Cart Dash core: the only package that imports drivers.
///
/// - [CartCore]: builds the [VehicleBus], picks a source per bus
///   ([SourceMode]: sim | replay | bridge | live) and runs it.
/// - Charger commands (Start / Stop) exist only behind [ConfirmedIntent]:
///   logged in sim mode; sent to the live charger and checked on the bus in
///   live mode ([ChargerCommandGate]).
/// - "Release charger" via [CartCore.releaseCharger].
/// - `body.lights` from a [LightsInput] (the sim toggle, or the app's
///   [SelectableLightsInput]: the owner's headlight input, e.g. ILL).
/// - `gps.*` from a [LocationSource] (sim loop on the Mac; the head unit's
///   receiver from the app on Android).
/// - The relay box (accessories and the mesh radio) behind three
///   claim-once ports: [AccessoryCommandPort], [MeshMessagePort] and
///   [BoxAdminPort]; `accessory.*`, `relay.*` and `mesh.*` on the bus.
///
/// Re-exports `vehicle_bus` so apps need only this import plus the bus;
/// it does NOT re-export any driver package.
library;

export 'package:location_source/location_source.dart'
    show LocationSource, LocationFix, NoLocationSource, SimLocationSource;
export 'package:vehicle_bus/vehicle_bus.dart';

export 'src/acc.dart' show AccInput, BodyAccSource;
export 'src/battery_estimate.dart'
    show
        BatteryCheckpointStore,
        BatteryEstimateStore,
        BatteryEstimator,
        PackChemistry,
        PackModel,
        restVoltsToTruePct;
export 'src/battery_health.dart'
    show BatteryHealthView, CycleSample, HealthFindingView, WateringLog;
export 'src/cart_core.dart'
    show
        CartCore,
        CartAssets,
        BridgeConnector,
        ChargerConnector,
        SerialConnector,
        SerialLinkAbsentException;
export 'src/cart_inputs.dart' show CartInputs;
export 'src/charger_source.dart' show chargerStage;
export 'src/charging_script.dart' show ChargeStage, ChargeFrame;
export 'src/clock_sync.dart';
export 'src/confirmed_intent.dart';
export 'src/controller_state.dart';
export 'src/controller_views.dart'
    show
        ControllerInfoView,
        ControllerReadout,
        ControllerValue,
        InputMapInputView,
        InputMapView,
        ReadoutKind;
export 'src/drive_modes.dart';
export 'src/fault_views.dart'
    show
        FaultCatalog,
        FaultHistoryEntry,
        FaultHistoryView,
        FaultInfo,
        FaultSnapshot,
        runtimeHms;
export 'src/gps.dart';
export 'src/launch_capture.dart';
export 'src/lights.dart';
export 'src/pack_adapters.dart' show ControllerPackAdapter, LesterPackAdapter;
export 'src/pack_fusion.dart'
    show
        ChargeOutcome,
        ChargePhase,
        MeasurementPoint,
        PackAdapter,
        PackBusRead,
        PackField,
        PackFusion,
        PackReading,
        PackRole,
        PackStates,
        PushedPackAdapter,
        SocKind;
export 'src/relay/accessory_map.dart';
export 'src/relay/box_binding.dart';
export 'src/relay/console_guard.dart'
    show
        ConsoleRefused,
        SanitizedText,
        kMaxMessageBytes,
        kMaxPetnameLength,
        sanitizeMessage;
export 'src/relay/mesh_node_session.dart'
    show BlePosture, ConsoleLogLine, OpenErrorReporter;
export 'src/relay/message_store.dart';
export 'src/relay/motion.dart';
export 'src/relay/ports.dart';
export 'src/relay/relay_box.dart'
    show MeshConnector, MemoryRelayBoxStore, RelayBoxStore;
export 'src/relay/relay_diag.dart' show RelayDiag, UsbResettable;
export 'src/source_mode.dart';
