import 'accessory_map.dart';
import 'box_binding.dart';
import 'console_guard.dart' show SanitizedText;
import 'mesh_node_session.dart' show BlePosture, ConsoleLogLine;
import 'message_store.dart';

// The three command surfaces of the relay box (docs/specs/relay-box-and-
// mesh-integration.md §3, §4.2). Each is claimed once by the dash
// controller and handed to one built-in: AccessoryCommandPort to Lighting
// and its Home widget, MeshMessagePort to Messages, BoxAdminPort to
// Settings › Devices. No scope reaches any of them.

/// Where a command comes from: the Lighting app, or its Home widget
/// (guarded accessories refuse the widget).
enum AccessorySurface { app, homeWidget }

enum AccessoryOutcome {
  /// The box read the new level back.
  confirmed,

  /// No confirming readback within the Pending timeout ("Didn't switch,
  /// tap to retry"). Never retried automatically.
  notConfirmed,

  /// The box went away mid-command (the tile goes Stale, the tap is never
  /// replayed).
  interrupted,

  /// Refused before anything was sent; [AccessoryResult.message] says why.
  refused,
}

class AccessoryResult {
  const AccessoryResult(this.outcome, [this.message]);
  final AccessoryOutcome outcome;
  final String? message;

  bool get ok => outcome == AccessoryOutcome.confirmed;

  @override
  String toString() =>
      'AccessoryResult(${outcome.name}${message == null ? '' : ': $message'})';
}

/// A hold in progress on a guarded control, stamped with cart_core's own
/// clock (the caller never reports how long it held).
abstract interface class AccessoryHold {
  String get id;
  bool get on;
}

/// A screen showing accessory state: while any is open the box is polled
/// every 2 s instead of 5 s.
abstract interface class AccessoryWatch {
  void cancel();
}

/// Switches accessories by id. Every command is absolute (never a toggle)
/// and confirmed by a readback; state itself is read from the bus
/// (`accessory.<id>`, `accessory.<id>_src`, `relay.link`).
abstract interface class AccessoryCommandPort {
  /// Fires when something not on the bus changes (chips, restorable
  /// channels, the map).
  Stream<void> get changes;

  /// Short notices for a toast: "Restored: Overhead LEDs", "Horn turned
  /// off: held on remotely".
  Stream<String> get toasts;

  /// The accessory map in force, in grid order.
  List<AccessoryConfig> get accessories;

  /// Why [id] cannot be used at all right now (box offline, not mapped,
  /// role missing on the box, provider not wired), or null.
  String? unavailableReason(String id);

  /// Turning [id] to [on] needs a hold (guarded tier, or a lock-while-
  /// moving channel turned off while moving).
  bool needsHold(String id, {required bool on});

  /// Why [set] (or [press] for a momentary accessory) would be refused
  /// now, or null.
  String? blockedReason(String id,
      {required bool on, AccessorySurface from = AccessorySurface.app});

  /// A tap: absolute write, then readback.
  Future<AccessoryResult> set(String id,
      {required bool on, AccessorySurface from = AccessorySurface.app});

  /// Finger down on a hold-to-confirm control ...
  AccessoryHold beginHold(String id, {required bool on});

  /// ... and up: rejected (nothing sent) when held under [holdTime].
  Future<AccessoryResult> releaseHold(AccessoryHold hold);

  /// How long a guarded control must be held.
  Duration get holdTime;

  /// A momentary accessory: press starts a pulse capped at its `maxOn`
  /// ("hold to sound") ...
  Future<AccessoryResult> press(String id,
      {AccessorySurface from = AccessorySurface.app});

  /// ... release ends it (`write 0`, which also cancels the box's timer).
  Future<void> release(String id);

  /// A recent note for the tile ("Changed remotely", "Kept on while
  /// driving (remote off)"), shown for 4 s; null otherwise.
  String? chip(String id);

  /// Channels that were on before the box restarted (or before key-off)
  /// and are off now; offered by one-tap Restore for this session.
  List<String> get restorable;

  /// Turns the [restorable] channels back on.
  Future<List<String>> restore();

  /// Parked, and some light reads on.
  String? get allLightsOffBlocked;
  Future<int> allLightsOff();

  /// Polls faster while the returned watch is open.
  AccessoryWatch watch();
}

/// Send state of one outgoing message (spec §6.5). A missing receipt
/// stays [sent]; a link drop mid-send is [unknown], never failed.
class MeshSendBlocked implements Exception {
  const MeshSendBlocked(this.reason);
  final String reason;
  @override
  String toString() => 'MeshSendBlocked: $reason';
}

/// The Messages app's port: send, mark read, and the store it reads.
abstract interface class MeshMessagePort {
  /// History on the head unit (the box inbox is RAM-only).
  MessageStore get store;

  /// Why Send is disabled now ("Relay box offline, not sent"), or null.
  String? get sendBlockedReason;

  /// What [text] will go out as (printable ASCII, 120 bytes), for the
  /// composer's counter and ASCII warning.
  SanitizedText preview(String text);

  /// Broadcast ([to] null) or DM. Throws [MeshSendBlocked] when the box is
  /// offline or yielded (nothing is queued for later: v1 has no outbox).
  Future<OutgoingMessage> send(String text, {String? to});

  /// `inbox read <rec>` once the owner has seen it.
  Future<void> markRead(MeshMessage message);
}

/// One controller on the box's allowlist (`control auth list`).
class BoxController {
  const BoxController({
    required this.id,
    required this.fingerprint,
    required this.mask,
    required this.enabled,
    required this.ours,
  });
  final String id;
  final String fingerprint;
  final int mask;
  final bool enabled;

  /// Cart Dash enrolled it; anything else is flagged red.
  final bool ours;
}

/// Read-only snapshot of the relay box for the status card, the status-bar
/// glyph and notices. Holds no message bodies.
class RelayStatus {
  const RelayStatus({
    required this.mode,
    required this.link,
    required this.transport,
    this.binding,
    this.boxNodeId,
    this.boxFingerprint,
    this.ble,
    this.detail,
    this.missingRoles = const {},
    this.controllers = const [],
    this.detaches = 0,
    this.timeouts = 0,
    this.reboots = 0,
    this.since,
  });

  /// `off`, `sim` or `live`.
  final String mode;

  /// `relay.link`.
  final String link;

  /// `usb` or `none` (the box is USB-only).
  final String transport;
  final BoxBinding? binding;

  /// The box attached now (may differ from [binding]).
  final String? boxNodeId;
  final String? boxFingerprint;

  /// The box's BLE console, from `ble`. Expected off (the box is
  /// USB-only); open without a PIN is a red alarm.
  final BlePosture? ble;

  /// Why the link is down, when the transport can say ("No USB host: ...",
  /// "Another app has the relay box"); null otherwise.
  final String? detail;

  /// Mapped roles the box does not declare.
  final Set<String> missingRoles;
  final List<BoxController> controllers;
  final int detaches, timeouts, reboots;

  /// When [link] last changed.
  final DateTime? since;

  bool get bleOpen => ble == BlePosture.open;
  Iterable<BoxController> get unknownControllers =>
      controllers.where((c) => !c.ours);
}

/// Settings › Devices › Relay box.
abstract interface class BoxAdminPort {
  RelayStatus get status;
  Stream<RelayStatus> get statusChanges;

  AccessoryMap get accessoryMap;

  /// Saves a new map (Cart Dash's own settings; nothing goes to the box).
  Future<void> setAccessoryMap(AccessoryMap map);

  /// Binds the attached box (hold-to-confirm in the UI) ...
  AccessoryHold beginBind();
  Future<BoxBinding> bind(AccessoryHold hold);

  /// ... or forgets the binding (writes stop until a box is bound again).
  AccessoryHold beginForget();
  Future<void> forget(AccessoryHold hold);

  /// A 300 ms pulse on [role], parked only. Returns the box's reply.
  Future<String> clickTest(String role);
  String? get clickTestBlocked;

  /// Disables a controller the owner did not enrol (hold in the UI).
  AccessoryHold beginDisable(String controllerId);
  Future<void> disableController(AccessoryHold hold);

  /// Read-only console log.
  List<ConsoleLogLine> get consoleLog;

  /// Drops and re-opens the link.
  Future<void> reprovision();
}
