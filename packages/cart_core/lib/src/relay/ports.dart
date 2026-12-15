import 'accessory_map.dart';
import 'box_binding.dart';
import 'console_guard.dart' show SanitizedText;
import 'mesh_node_session.dart' show BlePosture, ConsoleLogLine;
import 'message_store.dart' show MessageView;

// The three command surfaces of the relay box (docs/specs/relay-box-and-
// mesh-integration.md §3, §4.2). Each is claimed once by the dash
// controller and handed to one built-in: AccessoryCommandPort to Lighting
// and its Home widget, MeshMessagePort to Messages, BoxAdminPort to
// Settings › Devices. No scope reaches any of them.

/// Where a command comes from: the Lighting app, its Home widget (guarded
/// accessories refuse the widget), or the Lighting app's automations
/// (daytime running lights, auto headlights), which issue the same
/// commands a tap would and are held to the same policy.
enum AccessorySurface { app, homeWidget, automation }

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

/// The hold id for All lights off (`beginHold(kAllLightsOff, on: false)`);
/// an action a physical button can be mapped to later.
const String kAllLightsOff = 'lights.all_off';

/// What All lights off says when the headlights are still lit: they are
/// wired in parallel with the cart's own switch.
const String kDashSwitchHint = 'Turn the dash headlight switch off too';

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

  /// The relay box's driving rule: moving, or no live speed (fails safe).
  bool get moving;

  /// Why All lights off cannot run now (the box offline), or null. It
  /// works parked or moving, whatever reads on.
  String? get allLightsOffBlocked;

  /// While moving (or with no live speed) All lights off is a hold:
  /// `beginHold(kAllLightsOff, on: false)` then [releaseHold].
  bool get allLightsOffNeedsHold;

  /// A tap (parked): every mapped light function (`light.*`) off. Nothing
  /// stays locked. The result's message is [kDashSwitchHint] when the
  /// head unit's ILL input still reads the headlights on afterwards.
  Future<AccessoryResult> allLightsOff();

  /// Polls faster while the returned watch is open.
  AccessoryWatch watch();
}

/// Send refused before anything went to the box ("Relay box offline, not
/// sent"); the draft stays.
class MeshSendBlocked implements Exception {
  const MeshSendBlocked(this.reason);
  final String reason;
  @override
  String toString() => 'MeshSendBlocked: $reason';
}

/// A message landed in the store (messages spec §7.1). No body: the
/// Messages app's alert policy reads only who, where and what kind.
class MeshInbound {
  const MeshInbound({
    required this.id,
    required this.conv,
    required this.from,
    required this.dm,
    this.petname,
    this.starred = false,
  });
  final int id;
  final String conv;
  final String from;
  final bool dm;
  final String? petname;
  final bool starred;
}

/// A node the box hears (`peers`).
class MeshPeer {
  const MeshPeer(this.node, {this.score, this.rssi, required this.heardAt});
  final String node;
  final int? score;
  final int? rssi;
  final DateTime heardAt;
}

/// The box's receipt setting (`dm receipts`). [supported] false on
/// firmware without receipts: never shown as "off".
class ReceiptPolicy {
  const ReceiptPolicy({this.read, this.delivery, this.error});
  final bool? read;
  final bool? delivery;
  final String? error;
  bool get supported => error == null && read != null;
}

/// The bound box as the mesh sees it: this cart's identity.
class MeshSelf {
  const MeshSelf(this.nodeId, this.fingerprint);
  final String nodeId;
  final String fingerprint;
}

/// The Messages app's port (messages spec §8.5). Every write goes through
/// `MeshService`, so the store and the bus counts never disagree.
abstract interface class MeshMessagePort {
  /// `ready`, `offline`, `yielded`, `unbound`, `wrong_box`,
  /// `misconfigured`, `off`, or `sim` (ready, on the simulated box).
  String get link;

  /// The bound box's id and key fingerprint; null when none is bound.
  MeshSelf? get self;

  /// History, read-only.
  MessageView get view;

  /// Each stored inbound message (no body).
  Stream<MeshInbound> get inbound;

  /// Why Send is disabled now ("Relay box offline, not sent"), or null.
  String? get sendBlockedReason;

  /// What [text] will go out as (printable ASCII, 120 bytes), for the
  /// composer's counter and its "plain letters only" offer.
  SanitizedText preview(String text);

  /// Sanitizes [text], writes `send` ([kEveryone]) or `dm send`, and
  /// returns the new row's id. Throws [MeshSendBlocked] unless ready.
  Future<int> send(String conv, String text);

  /// Sends a Not sent row again; an Unknown row only with [confirmed]
  /// (the owner's hold), since it may already have gone out.
  Future<int> resend(int id, {bool confirmed = false});

  /// The owner has seen [conv] through [through]: the store, the bus, and
  /// `inbox read <rec>` per record of the current box boot (never the bare
  /// mark-all).
  Future<void> markRead(String conv, DateTime through);

  /// The owner heard the one inbound row [id] (Hear): the store marks just
  /// that row read, and the box gets `inbox read <rec>` for its record
  /// alone when it is from the current box boot.
  Future<void> markHeard(int id);

  /// Saves (or with a null [name] removes) a petname, then mirrors it to
  /// the box's favourites (`fav add`/`fav del`) while 16 or fewer.
  Future<void> setPetname(String node, String? name, {bool starred = false});

  /// Adds the box's own favourites (bare `fav`) the store does not have yet
  /// (at first bind). Returns how many were added.
  Future<int> importPetnames();

  /// The last `peers` poll.
  List<MeshPeer> get peers;

  Future<ReceiptPolicy> receiptPolicy();

  /// Writes `dm receipts read on|off` (the owner's tap only).
  Future<ReceiptPolicy> setReadReceipts(bool on);

  /// Keeps a draft for [conv] (never sent on its own).
  void setDraft(String conv, String? draft);
}

/// The simulated box's mesh traffic (`relay=sim` only): what arrives over
/// the radio and what the box does on its own. Apps cannot depend on
/// bm2_client (the import fence), so this narrow seam is how the Messages
/// app's tests (and a developer on the Mac) make the scripted box receive a
/// message or a receipt, queue a DM for a key exchange, or restart. It sends
/// nothing anywhere: the box it drives is a script.
abstract interface class SimMeshKnobs {
  /// A message arrives from [from] (16 hex): a DM, or a broadcast.
  void receive(String from, String text, {bool dm = false});

  /// A delivery (or read) receipt for the DM the box sent [seq] to [peer].
  void receipt(String peer, int seq, {bool read = false});

  /// DMs to [peer] wait on the box for a key exchange ...
  void queueFor(String peer);

  /// ... until the box sends (or drops) the oldest one.
  void flushPending({bool dropped = false});

  /// The box restarts (its inbox and queue are RAM: gone).
  void restart();

  /// The cable is pulled, and back.
  void detach();
  void attach();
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
    this.stalls = 0,
    this.usbResets = 0,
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

  /// Times the box stopped answering with its port open, and the USB port
  /// resets that followed (BM2's console stuck after a USB suspend).
  final int stalls, usbResets;

  /// When [link] last changed.
  final DateTime? since;

  bool get bleOpen => ble == BlePosture.open;

  /// How a transport's [detail] starts when the box is attached but nothing
  /// comes back through the head unit's USB, even after USB resets.
  static const String headUnitUsbStuck = 'Head unit USB stuck';

  /// [detail] says the head unit's USB is stuck ([headUnitUsbStuck]).
  bool get usbHostStuck => detail?.startsWith(headUnitUsbStuck) ?? false;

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

  /// Binds the attached box instead of the bound one ("Use this box", a
  /// tap). With no box bound, the first one that provisions cleanly over
  /// USB is bound on its own.
  Future<BoxBinding> bind();

  /// Forgets the binding (a tap and a confirm in the UI); writes stop, and
  /// the forgotten box is not bound again on its own this session.
  Future<void> forget();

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
