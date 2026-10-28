import 'package:vehicle_bus/vehicle_bus.dart';

/// The controller link as the dash should present it, from `ctrl.link`
/// and the age of the controller's own figures (see
/// docs/still-to-do.md, "Controller link states").
///
/// The EXCAR controller is powered by the key: with the key off and the
/// head unit on ACC, the FTDI cable stays on the USB bus but nothing
/// answers. The protocol has no "key off" reply (KSI voltage is read from
/// the controller itself), so silence on a present cable is the signal.
enum ControllerState {
  /// No `ctrl.link` yet (no controller source has reported).
  unknown,

  /// No cable: the link could not be opened because it is not there.
  none,

  /// Opening the cable and identifying the controller.
  connecting,

  /// The cable is there and the controller is silent: the cart is off.
  cartOff,

  /// Connected and its figures are fresh.
  live,

  /// Connected (or just dropped) but its figures have aged out. Usually
  /// short: a run of failed reads ends in `lost`, then `off` or `none`.
  stale;

  /// Controller figures are not shown at all (not even dimmed): there is
  /// no controller to have read them from right now.
  bool get blanksFigures => this == none || this == cartOff;

  /// Figures are fresh controller readings.
  bool get isLive => this == live;
}

/// Fast-lane keys (10 Hz, 1 s max age) that tell a connected controller
/// is still answering: any one fresh is enough.
const List<String> kControllerHeartbeatKeys = [
  Keys.packVoltage,
  Keys.speedMph,
  Keys.motorRpm,
  Keys.throttlePct,
];

/// Classifies `ctrl.link` plus the heartbeat keys' freshness.
///
/// `ctrl.link` values: `none` (no cable), `connecting`, `connected`,
/// `off` (cable present, no reply to GETINFO), `lost` (dropped mid-session
/// or failed to identify).
ControllerState controllerState(Signal? Function(String key) read) {
  switch (read(Keys.ctrlLink)?.value) {
    case null:
      return ControllerState.unknown;
    case 'none':
      return ControllerState.none;
    case 'connecting':
      return ControllerState.connecting;
    case 'off':
      return ControllerState.cartOff;
    case 'connected':
      for (final k in kControllerHeartbeatKeys) {
        final s = read(k);
        if (s != null && s.isFresh && s.value != null) {
          return ControllerState.live;
        }
      }
      return ControllerState.stale;
    default:
      return ControllerState.stale;
  }
}

/// Keys whose value comes from the controller's own readings (drive.*,
/// pack.*, fault.*, and ctrl.* except the link and input-map bookkeeping).
bool isControllerFigure(String key) {
  switch (Namespace.of(key)) {
    case Namespace.drive || Namespace.pack || Namespace.fault:
      return true;
    case Namespace.ctrl:
      return key != Keys.ctrlLink &&
          key != Keys.ctrlInputMap &&
          key != Keys.ctrlInputsVerified;
    default:
      return false;
  }
}
