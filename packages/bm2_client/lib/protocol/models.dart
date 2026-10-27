// Ported from BattleMesh 2.0 (BM2): battlemesh2/app/lib/protocol/models.dart
// at commit c63d0f1 (read-only port for Cart Dash; see
// packages/bm2_client/README.md for what changed and why).
/// Core protocol models (plan §3 `protocol/models.dart`, §5).
///
/// LAYER 1 — pure Dart. This file (like everything under `protocol/` and
/// `session/`) imports no Flutter, no plugins, no DB; enforced by
/// `test/import_lint_test.dart` (plan §3 hard rule).
library;

/// A BM2 node identifier: exactly 16 hex characters, canonical form UPPERCASE
/// (plan §3: "NodeId (16-hex canonical)").
///
/// All ids entering the app (CLI lines, JSON, user input) are normalized
/// through [NodeId.parse] / [NodeId.tryParse] so equality is case-insensitive
/// by construction.
class NodeId {
  /// Canonical uppercase 16-hex representation.
  final String hex;

  const NodeId._(this.hex);

  /// Parses [input] as a node id, trimming whitespace and normalizing to
  /// uppercase. Throws [FormatException] if it is not exactly 16 hex chars.
  factory NodeId.parse(String input) {
    final id = tryParse(input);
    if (id == null) {
      throw FormatException('not a 16-hex node id: "$input"');
    }
    return id;
  }

  /// Like [NodeId.parse] but returns null instead of throwing.
  static NodeId? tryParse(String input) {
    final s = input.trim().toUpperCase();
    if (!_pattern.hasMatch(s)) return null;
    return NodeId._(s);
  }

  static final RegExp _pattern = RegExp(r'^[0-9A-F]{16}$');

  @override
  bool operator ==(Object other) => other is NodeId && other.hex == hex;

  @override
  int get hashCode => hex.hashCode;

  @override
  String toString() => hex;
}

/// A peer row from the `peers` poll (plan §7 screen 4: id, score, RSSI,
/// delivery, lock when hasPubKey).
///
/// `delivery: null ≠ 0 ≠ 100` — null means "no data", rendered `--`, never
/// coerced to zero (plan §5.4).
class Peer {
  final NodeId id;
  final int score;

  /// Average RSSI in dBm; null when the node did not report one.
  final int? rssi;

  /// Delivery percentage 0–100, or null when unknown (render `--`).
  final int? delivery;

  /// True when we hold this peer's X25519 public key (lock icon). Absent in
  /// JSON means false — "pubKey absent-not-null" (plan §11 parsers_test).
  final bool hasPubKey;

  /// Wall-clock time this row was last refreshed by a poll.
  final DateTime? lastSeen;

  const Peer({
    required this.id,
    required this.score,
    this.rssi,
    this.delivery,
    this.hasPubKey = false,
    this.lastSeen,
  });

  Peer copyWith({
    int? score,
    int? rssi,
    int? delivery,
    bool? hasPubKey,
    DateTime? lastSeen,
  }) {
    return Peer(
      id: id,
      score: score ?? this.score,
      rssi: rssi ?? this.rssi,
      delivery: delivery ?? this.delivery,
      hasPubKey: hasPubKey ?? this.hasPubKey,
      lastSeen: lastSeen ?? this.lastSeen,
    );
  }

  @override
  String toString() =>
      'Peer($id score=$score rssi=$rssi delivery=$delivery pk=$hasPubKey)';
}

/// Kind of an inbound message line (plan §5.2 rules 1–2).
enum InboundKind { dm, broadcast }

/// An inbound message parsed from `[DM] From <id>: …` / `[BC] From <id>: …`
/// (plan §1: render as bubbles, deduped, even interleaved mid-response).
class InboundMsg {
  final InboundKind kind;
  final NodeId src;
  final String body;

  /// Local receive time — the wire carries no timestamp; this also feeds the
  /// dedup bucket (plan §5.4: key = src|body|bucket(5 s)).
  final DateTime receivedAt;

  const InboundMsg({
    required this.kind,
    required this.src,
    required this.body,
    required this.receivedAt,
  });

  @override
  String toString() => 'InboundMsg(${kind.name} $src: "$body")';
}

/// One record pulled from the node's on-device inbox (`inbox since <cursor>`,
/// emergency-comms F3). The node holds messages that arrived while the phone
/// was disconnected; the phone drains the backlog on connect (the Meshtastic
/// PhoneAPI-queue pattern, docs/ble-power-and-inbox-plan.md).
///
/// [rec] is the node's GAP-honest receiver-owned cursor — the phone stores
/// "synced through highWater" and asks for `inbox since highWater` next time,
/// and the (node id, [rec]) pair is the app-side dedup identity so a record
/// pulled twice never doubles.
class InboxRecord {
  /// Receiver-owned cursor for this record (never 0, monotonic on the node).
  final int rec;

  /// The message's origin node id (16-hex). For a DM this is the DM peer; for
  /// a broadcast it is the sender — the id is never hidden (plan §7).
  final NodeId from;

  /// The origin's per-message sequence number (F1 MsgSeq identity).
  final int seq;

  /// True for a direct message, false for a mesh broadcast.
  final bool isDm;

  /// Whether the node's own operator already marked this record read — drives
  /// whether the drained record contributes to the phone's unread badge.
  final bool read;

  /// Node-local monotonic ms at arrival (0-based since the node's boot — NOT a
  /// wall clock; the wire carries no phone time).
  final int rxMs;

  /// Mesh-time seconds at arrival, 0 when the node was unsynced.
  final int meshS;

  final String text;

  const InboxRecord({
    required this.rec,
    required this.from,
    required this.seq,
    required this.isDm,
    required this.read,
    required this.rxMs,
    required this.meshS,
    required this.text,
  });

  @override
  String toString() =>
      'InboxRecord(rec=$rec ${isDm ? 'DM' : 'BC'} $from${read ? '' : ' *'})';
}

/// A parsed `inbox since <cursor>` response (emergency-comms F3). [highWater]
/// is the node's "you are synced through here" cursor — the app persists it
/// per node so the next connect pulls only the new backlog.
class InboxSnapshot {
  /// Total records held on the node (badge-glance count, not the backlog size).
  final int count;

  /// Records the node itself still holds unread (its own badge — the phone's
  /// badge is derived per-record from [InboxRecord.read], not from this).
  final int unread;

  /// Highest record cursor the node has ever issued — the persisted
  /// "synced through" watermark. Survives eviction (it is the allocator's
  /// position), so a cursor advanced to it never repeats or skips.
  final int highWater;

  /// Backlog records newer than the requested cursor, arrival order (oldest
  /// first).
  final List<InboxRecord> messages;

  const InboxSnapshot({
    required this.count,
    required this.unread,
    required this.highWater,
    required this.messages,
  });
}

/// Outcome classes for a send acknowledgment (plan §5.4 "Send acks").
enum SendAckKind {
  /// `[DM] Sent N bytes encrypted` / `{"sent":true}` → sent.
  sent,

  /// `Queued: key exchange` / `{"sent":false,"queued":true}` / legacy
  /// `{"sent":false,"error":"NO_SESSION"}` → pending on the node,
  /// NEVER failed (first-contact DM doctrine, plan §1).
  queuedOnNode,

  /// `Encrypt failed:` / `TX failed:` / `[DM] TX failed:` → failed, with
  /// hint.
  failed,
}

/// A parsed send acknowledgment (plan §5.4).
class SendAck {
  final SendAckKind kind;

  /// Failure hint (`Encrypt failed: …` tail) or other detail text; null when
  /// the ack carries none.
  final String? detail;

  /// The node-minted message seq this send was given, when the firmware
  /// reports one (`{"sent":true,"seq":1234567,…}` /
  /// `[DM] Sent 24 bytes encrypted seq=1234567`, docs/dm-receipts-plan.md
  /// §7.2). Null on receipt-less firmware — which is exactly how the app
  /// tells "cannot be tracked" from "tracked, nothing back yet".
  ///
  /// A TYPED field on purpose: [detail] already carries the queued ack's
  /// `dst` and must not be overloaded (plan §7.2).
  final int? seq;

  const SendAck(this.kind, {this.detail, this.seq});

  @override
  String toString() =>
      'SendAck(${kind.name}'
      '${detail == null ? '' : ': $detail'}'
      '${seq == null ? '' : ' seq=$seq'})';
}

/// Lifecycle of an outbound message bubble (plan §5.4, §7 screen 3).
enum MessageStatus {
  /// Recorded in ChatStore BEFORE the wire write; a mid-command reboot
  /// auto-retries it after READY instead of losing the send (plan §5.4
  /// "queuedOnPhone", from ux-first).
  queuedOnPhone,

  /// Queued ON THE NODE awaiting key exchange — amber bubble, "queued on
  /// node — key exchange in progress". Flips to [sent] on the FIFO
  /// pending-flush line (plan §5.4 "FIFO flip").
  pending,

  /// The wire accepted it; NO receipt has come back yet. Still no checkmark
  /// — this is the honest "we cannot know" state and it is where a message
  /// sent to an old (receipt-less) node stays forever.
  sent,

  /// A REAL, authenticated DELIVERED receipt arrived: the peer's NODE
  /// decrypted it. Single check. Says nothing about a human seeing it —
  /// that is what [read] is for (docs/dm-receipts-plan.md §8.2).
  delivered,

  /// A REAL, authenticated READ receipt arrived: the recipient explicitly
  /// opened that message. Double check.
  read,

  /// Tracked for a receipt, and none came back inside the linger window.
  ///
  /// THE INVARIANT THAT MUST NOT BEND (plan §8.1): a missing receipt is
  /// NEVER [failed]. The node accepted the send; the mesh simply could not
  /// confirm it. Distinct copy, distinct glyph, never a red X.
  unconfirmed,

  /// The NODE rejected the send; red bubble, tap-to-retry. Never reachable
  /// from a missing receipt.
  failed,
}

/// True when [status] was earned by a real receipt off the wire — the ONLY
/// states allowed to render a checkmark anywhere in this app.
bool statusHasReceipt(MessageStatus? status) =>
    status == MessageStatus.delivered || status == MessageStatus.read;

/// Own-node snapshot for the header strip (plan §7 screen 2: own id, state
/// dot, score, peer count).
class NodeStatus {
  /// Firmware state name, e.g. ORPHAN / SYNCING / SYNCHRONIZED.
  final String state;
  final int score;
  final int peerCount;

  const NodeStatus({
    required this.state,
    required this.score,
    required this.peerCount,
  });

  @override
  String toString() => 'NodeStatus($state score=$score peers=$peerCount)';
}

/// Own cryptographic identity, from `identity` during PROVISIONING — "own id
/// drives convKeys" (plan §5.3).
class IdentityInfo {
  final NodeId nodeId;

  /// Public key hex as printed by the node, possibly truncated with `...`.
  final String? publicKey;

  const IdentityInfo({required this.nodeId, this.publicKey});

  @override
  String toString() => 'IdentityInfo($nodeId)';
}

// ---------------------------------------------------------------------------
// Node Health models (design spec §7, D57–D62) — one class per CLI section.
//
// Honesty pattern (D17): a field the node did not report is null and renders
// `--`; an error JSON (`{"error":"Radio not initialized"}`) is carried as
// [error] so the card can render the string instead of hiding (D63).
// ---------------------------------------------------------------------------

/// Full `status` response for Node Health (D57): state + score + behavior
/// flags. [NodeStatus] stays the header-strip slice; this carries the flags.
class StatusDetails {
  final String? state;
  final int? score;

  /// Behavior flags (`status` JSON booleans). Null = not reported — the chip
  /// is simply absent, same as false (D57: "False flags are simply absent").
  final bool? txInfraBeacon;
  final bool? txPeerBeacon;
  final bool? relay;
  final bool? sleepAggressive;
  final bool? timeSynced;

  /// Error string from an `{"error":…}` response (D63), else null.
  final String? error;

  const StatusDetails({
    this.state,
    this.score,
    this.txInfraBeacon,
    this.txPeerBeacon,
    this.relay,
    this.sleepAggressive,
    this.timeSynced,
    this.error,
  });
}

/// The authority-score breakdown nested in the `power` JSON (D57 bars).
class ScoreBreakdown {
  final int? power;
  final int? time;
  final int? rf;
  final int? uptime;
  final int? composite;
  final bool? isAuthority;

  const ScoreBreakdown({
    this.power,
    this.time,
    this.rf,
    this.uptime,
    this.composite,
    this.isAuthority,
  });
}

/// `power` response (D59 — "the island's survival panel").
///
/// `batteryMv`/`batteryPercent`/`smoothedMv` are null when the node printed 0
/// — firmware prints `0 mV` for "no battery ADC on this board" (its own prose
/// mode says `(N/A)`), and 0 mV is not a measurement (D17).
class PowerInfo {
  final bool? usbConnected;
  final int? batteryMv;
  final int? batteryPercent;

  /// `charging` / `flat` / `discharging` / `unknown` (EnergyModel names).
  final String? chargeTrend;
  final int? smoothedMv;
  final String? powerState;
  final int? powerScore;
  final String? mode;

  /// Raw sleep-inhibit bitmask (UI renders the set-bit count, D59).
  final int? sleepInhibit;
  final bool? canSleep;
  final ScoreBreakdown? authority;
  final String? error;

  const PowerInfo({
    this.usbConnected,
    this.batteryMv,
    this.batteryPercent,
    this.chargeTrend,
    this.smoothedMv,
    this.powerState,
    this.powerScore,
    this.mode,
    this.sleepInhibit,
    this.canSleep,
    this.authority,
    this.error,
  });
}

/// `radio` response — the seven D60 diagnostic counters (wire keys mapped:
/// packetsReceived/packetsDropped/crcErrors/radioErrors/timeoutCount/
/// rxRestartCount/maxQueueDepth).
class RadioStatsInfo {
  final int? rx;
  final int? dropped;
  final int? crcErrors;
  final int? radioErrors;
  final int? timeouts;
  final int? rxRestarts;
  final int? queueHigh;
  final String? error;

  const RadioStatsInfo({
    this.rx,
    this.dropped,
    this.crcErrors,
    this.radioErrors,
    this.timeouts,
    this.rxRestarts,
    this.queueHigh,
    this.error,
  });
}

/// `dm status` response (D61): `{"sessions":3,"capacity":8}`.
class DmStatusInfo {
  final int? sessions;
  final int? capacity;
  final String? error;

  const DmStatusInfo({this.sessions, this.capacity, this.error});
}

/// `signals` response (D62): the four surfaced counters. A response that is
/// not this shape parses to null and the card falls back to raw lines
/// ("the signals shape is the least contractual of the set").
class SignalsInfo {
  final int? published;
  final int? dispatched;
  final int? dropped;
  final int? queueHighWater;
  final String? error;

  const SignalsInfo({
    this.published,
    this.dispatched,
    this.dropped,
    this.queueHighWater,
    this.error,
  });
}

// ---------------------------------------------------------------------------
// FramerEvent — output alphabet of LineFramer (plan §5.1)
// ---------------------------------------------------------------------------

/// Event emitted by `LineFramer.push` (plan §5.1: bytes →
/// LineOut | PromptSeen | OverlongLine).
sealed class FramerEvent {
  const FramerEvent();
}

/// A complete line: split on `\n`, trailing `\r` stripped, bare `\r`
/// accepted as terminator; UTF-8 decoded with `allowMalformed` at line-emit
/// only so a multibyte char torn across chunks reassembles (plan §5.1).
class LineOut extends FramerEvent {
  final String line;
  const LineOut(this.line);

  @override
  bool operator ==(Object other) => other is LineOut && other.line == line;

  @override
  int get hashCode => Object.hash(LineOut, line);

  @override
  String toString() => 'LineOut("$line")';
}

/// The CLI prompt `"> "` seen as the exact tail after a push — fires only on
/// exact match so `"score> "` inside data can never false-fire (plan §5.1).
class PromptSeen extends FramerEvent {
  const PromptSeen();

  @override
  bool operator ==(Object other) => other is PromptSeen;

  @override
  int get hashCode => (PromptSeen).hashCode;

  @override
  String toString() => 'PromptSeen';
}

/// Overlong-tail guard: a tail >1 KiB without newline is flushed as this and
/// framing continues (plan §5.1).
class OverlongLine extends FramerEvent {
  final String line;
  const OverlongLine(this.line);

  @override
  bool operator ==(Object other) => other is OverlongLine && other.line == line;

  @override
  int get hashCode => Object.hash(OverlongLine, line);

  @override
  String toString() => 'OverlongLine(${line.length} chars)';
}

// ---------------------------------------------------------------------------
// ClassifiedLine — output alphabet of LineClassifier (plan §5.2 rule table)
// ---------------------------------------------------------------------------

/// A line classified by the async-first ordered rule table (plan §5.2).
/// Every subtype keeps [raw] for the console tail.
sealed class ClassifiedLine {
  /// The full original line text.
  final String raw;
  const ClassifiedLine(this.raw);
}

/// Rule 1: `^\[DM\] From ([0-9A-F]{16}): ` — exactly `From `;
/// `[DM] Sent N bytes encrypted` is a RESPONSE line and must not match.
class InboundDm extends ClassifiedLine {
  final InboundMsg msg;
  const InboundDm(super.raw, this.msg);
}

/// Rule 2: `^\[BC\] From ([0-9A-F]{16}): `.
class InboundBc extends ClassifiedLine {
  final InboundMsg msg;
  const InboundBc(super.raw, this.msg);
}

/// Rule 3: `^\[EVT\] CAT.EVENT k=v…` — only DM.QUEUED is consumed in v1.
class EvtLine extends ClassifiedLine {
  /// e.g. "DM".
  final String category;

  /// e.g. "QUEUED".
  final String event;

  /// key=value pairs in wire order.
  final Map<String, String> kv;

  const EvtLine(super.raw, this.category, this.event, this.kv);
}

/// Rule 4: boot banner set (`BattleMesh 2.0`, `=====`, `[OK] … started`) —
/// routed to the session FSM, top priority (any state + BootBanner →
/// framer.reset(), dedup reset, abortAll(reboot) → BOOT_WAIT, plan §5.3).
class BootBanner extends ClassifiedLine {
  const BootBanner(super.raw);
}

/// The verb on a rule-5 pending-flush line.
enum PendingDmAction {
  /// `Pending DM sent after key exchange` → flip OLDEST pending → sent.
  sent,

  /// `Pending DM re-queued` → still pending.
  requeued,

  /// `Pending DM dropped` → fail the oldest. Real wire emits this verb at
  /// WARN (`[WRN][DM] Pending DM dropped: …`, DmHandler.cpp).
  dropped,
}

/// Rule 5: `^\[(INF|WRN)\]\[DM\] Pending DM sent/re-queued/dropped` —
/// forwarded to
/// DmSendTracker (it is also a DiagLine for the console). Carries no peer id:
/// flips the OLDEST pending record, one flip per line (plan §5.4 FIFO flip).
class PendingDmLine extends ClassifiedLine {
  final PendingDmAction action;
  const PendingDmLine(super.raw, this.action);
}

/// Rule 6: `^\[(INF|WRN|ERR|DBG|RX|TX|AUTH|MERGE|Power)\]` → console tail.
class DiagLine extends ClassifiedLine {
  /// The leading bracket tag, e.g. "INF".
  final String tag;
  const DiagLine(super.raw, this.tag);
}

/// Rule 7 (otherwise): a response line — attributed to the in-flight command
/// by CommandRunner. The classifier is pure of queue state (echo strip and
/// in-flight attribution live in the runner, plan §5.2).
class ResponseLine extends ClassifiedLine {
  const ResponseLine(super.raw);
}

/// A [ResponseLine] that arrived with NO command in flight — counted and
/// shown in the console; an orphan burst is the firmware-drift smoke alarm
/// (plan §5.2 rule 7). Produced by the session layer, not the classifier.
class OrphanLine extends ClassifiedLine {
  const OrphanLine(super.raw);
}
