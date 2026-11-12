// Ported from BattleMesh 2.0 (BM2): battlemesh2/app/lib/protocol/parsers.dart
// at commit c63d0f1 (read-only port for Cart Dash; see
// packages/bm2_client/README.md for what changed and why).
/// Parsers (plan §3 `parsers.dart`, §5.2, §5.4).
///
/// `[DM]/[BC]` parse, `[EVT]` kv, JSON shapes, send acks.
///
/// LAYER 1 — pure Dart, no Flutter/plugin/DB imports (plan §3 hard rule).
/// JSON parsing uses `dart:convert` only.
///
/// Real wire shapes are pinned by test/fixtures/transcripts (2026-08-19
/// bench V3 captures): `identity` → `{"publicKey":…,"nodeId":…}`, `status`
/// → `{"state":…,"score":…,…}` (NO peer count), `peers` →
/// `{"active":…,"peers":[{"nodeId":…,"score":…,"rssi":…,"delivery":…}]}`.
library;

import 'dart:convert';

import 'models.dart';

final RegExp _inboundRe = RegExp(r'^\[(DM|BC)\] From ([0-9A-F]{16}): (.*)$');

/// Parses `[DM] From <16hex>: body` / `[BC] From <16hex>: body` into an
/// [InboundMsg], or returns null when [line] is not an inbound line.
/// `[DM] Sent N bytes encrypted` must return null (plan §5.2 rule 1 —
/// exactly `From `). [receivedAt] stamps the message (also feeds the dedup
/// bucket, plan §5.4).
InboundMsg? parseInbound(String line, DateTime receivedAt) {
  final m = _inboundRe.firstMatch(line);
  if (m == null) return null;
  return InboundMsg(
    kind: m.group(1) == 'DM' ? InboundKind.dm : InboundKind.broadcast,
    src: NodeId.parse(m.group(2)!),
    body: m.group(3)!,
    receivedAt: receivedAt,
  );
}

final RegExp _evtRe = RegExp(
  r'^\[EVT\] ([A-Z][A-Z0-9_]*)\.([A-Z][A-Z0-9_]*)(?: (.+))?$',
);

/// Parses `[EVT] CATEGORY.EVENT k=v k=v …` into an [EvtLine], or null when
/// [line] is not an event line of that shape. Values may include long
/// `hex=` payloads (plan §11 `line_classifier_test`); a value keeps
/// everything after the FIRST `=` in its token.
///
/// The legacy timestamped shape (`[EVT] 5815 PACKET_TX …`, seen live in the
/// fixtures) does NOT parse here — the classifier routes it to the console
/// as a [DiagLine] instead.
EvtLine? parseEvtLine(String line) {
  final m = _evtRe.firstMatch(line);
  if (m == null) return null;
  final kv = <String, String>{};
  final rest = m.group(3);
  if (rest != null) {
    for (final token in rest.split(' ')) {
      if (token.isEmpty) continue;
      final eq = token.indexOf('=');
      if (eq <= 0) return null; // not a k=v event line
      kv[token.substring(0, eq)] = token.substring(eq + 1);
    }
  }
  return EvtLine(line, m.group(1)!, m.group(2)!, kv);
}

// `[DM] Sent 24 bytes encrypted` — and, on receipt-capable firmware,
// `… encrypted seq=1234567` (docs/dm-receipts-plan.md §7.2). The seq tail is
// OPTIONAL so this keeps matching a node that has no receipts at all.
final RegExp _dmSentRe = RegExp(
  r'^\[DM\] Sent \d+ bytes encrypted(?:\s+seq=(\d+))?',
);
// The optional '[DM] ' prefix covers the DM path's TX failure — DmCommand.h
// prints '[DM] TX failed: -1' while the broadcast SendCommand.h prints the
// bare 'TX failed: -1' / 'Encrypt failed: …' shapes.
final RegExp _failedRe = RegExp(
  r'^(?:\[DM\] )?(Encrypt failed|TX failed):\s*(.*)$',
);

/// Parses a send acknowledgment line — prose or JSON — into a [SendAck],
/// or null when [line] is not an ack (plan §5.4 "Send acks"):
/// - `[DM] Sent N bytes encrypted` / `{"sent":true}` → [SendAckKind.sent]
/// - `Queued: key exchange` / `{"sent":false,"queued":true}` / legacy
///   `{"sent":false,"error":"NO_SESSION"}` → [SendAckKind.queuedOnNode]
///   (pending, NEVER failed)
/// - `Encrypt failed:` / `TX failed:` / `[DM] TX failed:` →
///   [SendAckKind.failed] with hint
///
/// A queued JSON ack's `dst` field (real fixture shape:
/// `{"sent":false,"queued":true,"dst":"89E23971C06E3B42"}`) is surfaced as
/// [SendAck.detail].
SendAck? parseSendAck(String line) {
  final dmSent = _dmSentRe.firstMatch(line);
  if (dmSent != null) {
    return SendAck(SendAckKind.sent, seq: int.tryParse(dmSent.group(1) ?? ''));
  }
  if (line.startsWith('Queued: key exchange')) {
    return const SendAck(SendAckKind.queuedOnNode);
  }
  final failed = _failedRe.firstMatch(line);
  if (failed != null) {
    final hint = failed.group(2)!;
    return SendAck(SendAckKind.failed, detail: hint.isEmpty ? null : hint);
  }
  if (line.startsWith('{')) {
    final Object? decoded;
    try {
      decoded = jsonDecode(line);
    } on FormatException {
      return null;
    }
    if (decoded is! Map<String, dynamic>) return null;
    final sent = decoded['sent'];
    if (sent is! bool) return null; // JSON, but not a send ack
    // `seq` rides both the sent and queued shapes (§7.2); absent on
    // receipt-less firmware, which stays a plain untracked send.
    final rawSeq = decoded['seq'];
    final seq = rawSeq is num ? rawSeq.toInt() : null;
    if (sent) return SendAck(SendAckKind.sent, seq: seq);
    final error = decoded['error'];
    if (decoded['queued'] == true || error == 'NO_SESSION') {
      final dst = decoded['dst'];
      return SendAck(
        SendAckKind.queuedOnNode,
        detail: dst is String ? dst : null,
        seq: seq,
      );
    }
    return SendAck(SendAckKind.failed, detail: error is String ? error : null);
  }
  return null;
}

// Real wire (DmHandler.cpp): `sent`/`re-queued` emit at INF, but `dropped`
// emits at WARN — '[WRN][DM] Pending DM dropped: encrypt failed (…)' /
// '[WRN][DM] Pending DM dropped: encrypted but TX failed'. Plan §5.2 rule 5
// says INF only; that is drift from the real wire, so WRN is accepted here
// (the classifier runs rule 5 before the rule-6 diag fallback either way).
final RegExp _pendingRe = RegExp(
  r'^\[(?:INF|WRN)\]\[DM\] Pending DM (sent|re-queued|dropped)\b',
);

/// Parses a `[INF][DM]`/`[WRN][DM]` `Pending DM …` flush line into its
/// action, or null (plan §5.2 rule 5 — see the wire-drift note above —
/// §5.4 FIFO flip).
PendingDmAction? parsePendingDmAction(String line) {
  final m = _pendingRe.firstMatch(line);
  if (m == null) return null;
  switch (m.group(1)) {
    case 'sent':
      return PendingDmAction.sent;
    case 're-queued':
      return PendingDmAction.requeued;
    default:
      return PendingDmAction.dropped;
  }
}

/// Parses the `peers` JSON response body into peer rows.
/// JSON semantics (plan §11 `parsers_test`): `delivery: null` stays null
/// (render `--`), `pubKey` absent means false (absent-not-null), ids are
/// case-normalized through [NodeId]. An error shape is never merged —
/// error/malformed/non-peers input yields the empty list.
///
/// Accepts both the real wire key `nodeId` (fixtures) and the compact `id`
/// (mock/demo).
List<Peer> parsePeersJson(String json, DateTime seenAt) {
  final Object? decoded;
  try {
    decoded = jsonDecode(json);
  } on FormatException {
    return const [];
  }
  if (decoded is! Map<String, dynamic>) return const [];
  if (decoded.containsKey('error')) return const []; // never merged
  final rows = decoded['peers'];
  if (rows is! List) return const [];
  final peers = <Peer>[];
  for (final row in rows) {
    if (row is! Map<String, dynamic>) continue;
    final rawId = row['nodeId'] ?? row['id'];
    if (rawId is! String) continue;
    final id = NodeId.tryParse(rawId);
    if (id == null) continue;
    final score = row['score'];
    final rssi = row['rssi'];
    final delivery = row['delivery'];
    peers.add(
      Peer(
        id: id,
        score: score is num ? score.toInt() : 0,
        rssi: rssi is num ? rssi.toInt() : null,
        delivery: delivery is num ? delivery.toInt() : null,
        hasPubKey: row['hasPubKey'] == true,
        lastSeen: seenAt,
      ),
    );
  }
  return peers;
}

final RegExp _proseNodeIdRe = RegExp(r'Node ID:\s*([0-9A-Fa-f]{16})\s*$');
final RegExp _prosePubKeyRe = RegExp(r'Public key:\s*([0-9A-Fa-f.]+)\s*$');

/// Parses the `identity` response (JSON or prose `Node ID: …`) into
/// [IdentityInfo] — own id drives convKeys (plan §5.3 PROVISIONING).
/// Real JSON shape (provisioning.bin): `{"publicKey":"…","nodeId":"…"}`.
IdentityInfo? parseIdentity(List<String> responseLines) {
  NodeId? proseId;
  String? prosePubKey;
  for (final line in responseLines) {
    if (line.startsWith('{')) {
      final Object? decoded;
      try {
        decoded = jsonDecode(line);
      } on FormatException {
        continue;
      }
      if (decoded is! Map<String, dynamic>) continue;
      final rawId = decoded['nodeId'];
      if (rawId is! String) continue;
      final id = NodeId.tryParse(rawId);
      if (id == null) continue;
      final pub = decoded['publicKey'];
      return IdentityInfo(nodeId: id, publicKey: pub is String ? pub : null);
    }
    proseId ??= NodeId.tryParse(
      _proseNodeIdRe.firstMatch(line)?.group(1) ?? '',
    );
    prosePubKey ??= _prosePubKeyRe.firstMatch(line)?.group(1);
  }
  if (proseId != null) {
    return IdentityInfo(nodeId: proseId, publicKey: prosePubKey);
  }
  return null;
}

/// Parses the `status` response into an own-node [NodeStatus] for the header
/// strip, or null on drift (prose where JSON was expected feeds the
/// JSON-drift watchdog, plan §5.3 READY).
///
/// Real JSON shape (provisioning.bin) carries NO peer count — peerCount
/// defaults to 0 and the `peers` poll is the authoritative count; a `peers`
/// key is honored when present (mock/demo shape).
NodeStatus? parseStatus(List<String> responseLines) {
  for (final line in responseLines) {
    if (!line.startsWith('{')) continue;
    final Object? decoded;
    try {
      decoded = jsonDecode(line);
    } on FormatException {
      continue;
    }
    if (decoded is! Map<String, dynamic>) continue;
    final state = decoded['state'];
    if (state is! String) continue;
    final score = decoded['score'];
    final peers = decoded['peers'] ?? decoded['peerCount'];
    return NodeStatus(
      state: state,
      score: score is num ? score.toInt() : 0,
      peerCount: peers is num ? peers.toInt() : 0,
    );
  }
  return null;
}

// ---------------------------------------------------------------------------
// Node Health parsers (design spec §7, D57–D63)
//
// Wire shapes pinned by the firmware CLI sources at capture-era HEAD:
// StatusCommand.h, PowerCommand.h, RadioCommand.h, DmCommand.h,
// SignalsCommand.h — all `{…}` one-liners in json mode; every command's
// not-initialized path is `{"error":"…"}` (rendered per D63, never hidden).
// ---------------------------------------------------------------------------

/// Finds and decodes the first JSON-object line in [responseLines], or null.
Map<String, dynamic>? _firstJsonMap(List<String> responseLines) {
  for (final line in responseLines) {
    final t = line.trim();
    if (!t.startsWith('{')) continue;
    final Object? decoded;
    try {
      decoded = jsonDecode(t);
    } on FormatException {
      continue;
    }
    if (decoded is Map<String, dynamic>) return decoded;
  }
  return null;
}

/// The `error` string of an `{"error":…}` shape, else null (D63).
String? _errorOf(Map<String, dynamic> map) {
  final e = map['error'];
  return e is String ? e : null;
}

int? _intOf(Map<String, dynamic> map, String key) {
  final v = map[key];
  return v is num ? v.toInt() : null;
}

bool? _boolOf(Map<String, dynamic> map, String key) {
  final v = map[key];
  return v is bool ? v : null;
}

String? _stringOf(Map<String, dynamic> map, String key) {
  final v = map[key];
  return v is String ? v : null;
}

/// Parses the full `status` response for Node Health (D57): state, score,
/// behavior flags. Null when no JSON object was found (prose drift).
StatusDetails? parseStatusDetails(List<String> responseLines) {
  final map = _firstJsonMap(responseLines);
  if (map == null) return null;
  final error = _errorOf(map);
  if (error != null) return StatusDetails(error: error);
  final state = _stringOf(map, 'state');
  if (state == null) return null; // JSON, but not a status shape
  return StatusDetails(
    state: state,
    score: _intOf(map, 'score'),
    txInfraBeacon: _boolOf(map, 'txInfraBeacon'),
    txPeerBeacon: _boolOf(map, 'txPeerBeacon'),
    relay: _boolOf(map, 'relay'),
    sleepAggressive: _boolOf(map, 'sleepAggressive'),
    timeSynced: _boolOf(map, 'timeSynced'),
  );
}

/// Parses the `power` response (D59 + the D57 score breakdown). A battery
/// reading of 0 mV means "no battery ADC" (the firmware's own prose renders
/// `(N/A)`) and becomes null — `--` on screen, never a fake 0% (D17).
PowerInfo? parsePowerInfo(List<String> responseLines) {
  final map = _firstJsonMap(responseLines);
  if (map == null) return null;
  final error = _errorOf(map);
  if (error != null) return PowerInfo(error: error);
  if (!map.containsKey('powerState') && !map.containsKey('batteryMv')) {
    return null; // JSON, but not a power shape
  }
  final mv = _intOf(map, 'batteryMv');
  final smoothed = _intOf(map, 'smoothedMv');
  ScoreBreakdown? authority;
  final auth = map['authority'];
  if (auth is Map<String, dynamic>) {
    authority = ScoreBreakdown(
      power: _intOf(auth, 'power'),
      time: _intOf(auth, 'time'),
      rf: _intOf(auth, 'rf'),
      uptime: _intOf(auth, 'uptime'),
      composite: _intOf(auth, 'composite'),
      isAuthority: _boolOf(auth, 'isAuthority'),
    );
  }
  return PowerInfo(
    usbConnected: _boolOf(map, 'usbConnected'),
    batteryMv: (mv == null || mv == 0) ? null : mv,
    batteryPercent: (mv == null || mv == 0)
        ? null
        : _intOf(map, 'batteryPercent'),
    chargeTrend: _stringOf(map, 'chargeTrend'),
    smoothedMv: (smoothed == null || smoothed == 0) ? null : smoothed,
    powerState: _stringOf(map, 'powerState'),
    powerScore: _intOf(map, 'powerScore'),
    mode: _stringOf(map, 'mode'),
    sleepInhibit: _intOf(map, 'sleepInhibit'),
    canSleep: _boolOf(map, 'canSleep'),
    authority: authority,
  );
}

/// Parses the `radio` response into the D60 diagnostic set. The firmware's
/// "Radio not initialized" error shape is carried as [RadioStatsInfo.error].
RadioStatsInfo? parseRadioStats(List<String> responseLines) {
  final map = _firstJsonMap(responseLines);
  if (map == null) return null;
  final error = _errorOf(map);
  if (error != null) return RadioStatsInfo(error: error);
  if (!map.containsKey('packetsReceived')) return null;
  return RadioStatsInfo(
    rx: _intOf(map, 'packetsReceived'),
    dropped: _intOf(map, 'packetsDropped'),
    crcErrors: _intOf(map, 'crcErrors'),
    radioErrors: _intOf(map, 'radioErrors'),
    timeouts: _intOf(map, 'timeoutCount'),
    rxRestarts: _intOf(map, 'rxRestartCount'),
    queueHigh: _intOf(map, 'maxQueueDepth'),
  );
}

/// Parses the `dm status` response (D61): `{"sessions":3,"capacity":8}`.
DmStatusInfo? parseDmStatus(List<String> responseLines) {
  final map = _firstJsonMap(responseLines);
  if (map == null) return null;
  final error = _errorOf(map);
  if (error != null) return DmStatusInfo(error: error);
  if (!map.containsKey('sessions')) return null;
  return DmStatusInfo(
    sessions: _intOf(map, 'sessions'),
    capacity: _intOf(map, 'capacity'),
  );
}

/// Parses the `signals` response (D62). Returns null when the output is not
/// the expected shape — the card then renders the raw lines in mono
/// (honesty over blankness, D17/D62).
SignalsInfo? parseSignals(List<String> responseLines) {
  final map = _firstJsonMap(responseLines);
  if (map == null) return null;
  final error = _errorOf(map);
  if (error != null) return SignalsInfo(error: error);
  if (!map.containsKey('published')) return null;
  return SignalsInfo(
    published: _intOf(map, 'published'),
    dispatched: _intOf(map, 'dispatched'),
    dropped: _intOf(map, 'dropped'),
    queueHighWater: _intOf(map, 'queueHighWater'),
  );
}

/// Parses an `inbox since <cursor>` response (emergency-comms F3) into an
/// [InboxSnapshot], or null when the lines are not that shape.
///
/// Null is the graceful-degrade signal (the caller skips the drain): it covers
/// OLD FIRMWARE that answers prose (`Unknown command: inbox`), an
/// `{"error":…}` shape (never merged), and any JSON that is not an inbox
/// document. Returning null instead of throwing is what keeps a stale-firmware
/// node's session healthy — the drain must never look like a reboot.
///
/// Real wire shape (InboxCommand.h, json mode):
/// `{"count":N,"unread":M,"highWater":H,"messages":[{"rec":R,"from":"<16hex>",
/// "seq":S,"dm":bool,"read":bool,"rxMs":..,"meshS":..,"text":".."}, …]}`.
InboxSnapshot? parseInboxSince(List<String> responseLines) {
  final map = _firstJsonMap(responseLines);
  if (map == null) return null; // prose / unknown-command → graceful skip
  if (map.containsKey('error')) return null; // error shape is never merged
  final hw = map['highWater'];
  final rawMsgs = map['messages'];
  // Both keys identify the inbox document; either missing means "not an inbox
  // shape" — a foreign JSON line must not be mistaken for an empty backlog.
  if (hw is! num || rawMsgs is! List) return null;

  final records = <InboxRecord>[];
  for (final row in rawMsgs) {
    if (row is! Map<String, dynamic>) continue;
    final rec = row['rec'];
    final fromRaw = row['from'];
    final text = row['text'];
    // rec (the dedup cursor), from (the id), and text are load-bearing; a row
    // missing any of them is dropped rather than merged half-formed.
    if (rec is! num || fromRaw is! String || text is! String) continue;
    final from = NodeId.tryParse(fromRaw);
    if (from == null) continue;
    records.add(
      InboxRecord(
        rec: rec.toInt(),
        from: from,
        seq: row['seq'] is num ? (row['seq'] as num).toInt() : 0,
        isDm: row['dm'] == true,
        read: row['read'] == true,
        rxMs: row['rxMs'] is num ? (row['rxMs'] as num).toInt() : 0,
        meshS: row['meshS'] is num ? (row['meshS'] as num).toInt() : 0,
        text: text,
      ),
    );
  }

  final count = map['count'];
  final unread = map['unread'];
  return InboxSnapshot(
    count: count is num ? count.toInt() : records.length,
    unread: unread is num ? unread.toInt() : 0,
    highWater: hw.toInt(),
    messages: records,
  );
}

/// Wire byte budget for a DM body:
/// `575 − len("dm send XXXXXXXXXXXXXXXX ")` = 550 bytes (plan §5.4). This is the
/// SERIAL-LINE transport budget, not the message limit — [kMaxMessageBytes] is
/// far smaller and binds first.
const int kMaxDmWireBytes = 550;

/// The largest message BM2 will actually send — DM **or** broadcast. The
/// firmware rejects anything longer as `PLAINTEXT_TOO_LONG`
/// (`features/dm/DmCrypto.h` DM_MAX_USER_PAYLOAD, enforced in DmHandler's
/// sendDm AND sendBroadcast). Measured in BYTES of UTF-8, not characters.
///
/// The old [kComposeCharCap] (198) mistakenly tracked the crypto *ceiling*
/// MAX_PLAINTEXT rather than this *enforced* limit, so the app let you compose
/// messages the node then silently dropped. This constant is the real gate.
const int kMaxMessageBytes = 120;

/// Legacy crypto-ceiling figure (firmware MAX_PLAINTEXT). NOT the send limit —
/// see [kMaxMessageBytes], which binds first. Retained for the wire-contract
/// test only.
const int kComposeCharCap = 198;

/// True when [body] fits the wire byte budget once UTF-8 encoded
/// (plan §5.4 byte cap).
bool fitsWireBudget(String body) => utf8.encode(body).length <= kMaxDmWireBytes;
