// Ported from BattleMesh 2.0 (BM2): battlemesh2/app/lib/protocol/receipts.dart
// at commit c63d0f1 (read-only port for Cart Dash; see
// packages/bm2_client/README.md for what changed and why).
/// DM delivery + read receipts — the node→app wire contract.
///
/// LAYER 1 — pure Dart, no Flutter/plugin/DB imports (plan §3 hard rule).
///
/// Design of record: `docs/dm-receipts-plan.md` §7.1. The firmware half is
/// being built in parallel (worktree `receipts-fw`) and had emitted NOTHING
/// at the time this was written, so [kReceiptLineSpec] below is the single
/// place the assumed format lives — reconcile there, not in five parsers.
///
/// THE HONEST RULE THIS FILE EXISTS TO SERVE: a checkmark is earned by a
/// receipt that actually arrived. No receipt is never a checkmark, and it is
/// never a failure either — it is [MessageStatus.unconfirmed], which is a
/// real state with its own words (plan §8.1: "there is no transition from
/// 'no receipt' to failed").
library;

import 'dart:convert';

import 'models.dart';

/// **THE WIRE CONTRACT — the one place to reconcile with the firmware.**
///
/// ```
/// [EVT] DM.RECEIPT peer=AABBCCDDEEFF0011 seq=1234567 kind=delivered
/// [EVT] DM.RECEIPT peer=AABBCCDDEEFF0011 seq=1234567 kind=read
/// ```
///
/// Assumptions taken from `docs/dm-receipts-plan.md` §7.1, all UNVERIFIED
/// against real firmware as of 2026-08-26:
///
/// - category `DM`, event `RECEIPT` (so [parseEvtLine] already yields it —
///   §7.1 property 1: "it parses today with zero app parser changes");
/// - `peer` is the full 16-hex node id, uppercase;
/// - `seq` is the decimal seq minted by the sender's `dm send` and echoed in
///   its ack (§7.2), NOT the E2E counter;
/// - `kind` is exactly `delivered` or `read`, lowercase;
/// - the line is emitted UNGATED (not a `TEST_EVENT`), so a phone sees it
///   without putting the node in Debug (§7.1 property 2).
///
/// An unknown `kind` is DROPPED rather than guessed at — inventing a state
/// from a line we do not understand is the failure mode this whole feature
/// is trying not to have.
const String kReceiptLineSpec =
    '[EVT] DM.RECEIPT peer=<16hex> seq=<decimal> kind=delivered|read';

/// The node's `SEQ_NONE`: an UNTRACKED send.
///
/// The firmware reports `"seq":0` when it minted no sequence — receipts are
/// disabled, or the typed prefix did not fit in the frame. Its own contract
/// (`cli/commands/DmCommand.h`, send path) is explicit: a client must read 0
/// as "no receipt will ever arrive for this", NOT as one that is merely
/// late. Treating it as trackable ages a perfectly healthy message into
/// `unconfirmed`.
const int kSeqNone = 0;

/// `[EVT]` category carrying receipts.
const String kReceiptCategory = 'DM';

/// `[EVT]` event name carrying receipts.
const String kReceiptEvent = 'RECEIPT';

/// What a receipt claims. Deliberately only two: the node either decrypted
/// the message ([delivered]) or a human opened it ([read]).
enum DmReceiptKind {
  /// A REAL authenticated DELIVERED receipt: the peer's node decrypted it.
  /// Says nothing about a human having seen it — that is what [read] is for.
  delivered,

  /// A REAL authenticated READ receipt: the recipient explicitly opened
  /// that one message (`inbox read <rec>`; a bulk mark-all emits nothing,
  /// plan §6.3).
  read,
}

/// One parsed receipt line.
class DmReceipt {
  /// The peer whose node emitted the receipt.
  final NodeId peer;

  /// The sender-minted message seq being acknowledged (§7.2).
  final int seq;

  final DmReceiptKind kind;

  const DmReceipt({required this.peer, required this.seq, required this.kind});

  /// The status this receipt earns.
  MessageStatus get status =>
      kind == DmReceiptKind.read ? MessageStatus.read : MessageStatus.delivered;

  @override
  String toString() => 'DmReceipt(${peer.hex} seq=$seq ${kind.name})';
}

/// The node's own receipt policy, as reported by `dm receipts`
/// (docs/dm-receipts-plan.md §6.3).
///
/// Every field is nullable ON PURPOSE: the app must be able to say "this
/// node did not tell us" rather than defaulting to a comfortable answer. An
/// old node has no `dm receipts` command at all, which lands here as
/// [supported] == false.
class DmReceiptsPolicy {
  /// Node emits READ receipts. Node-side default is OFF (§6.2).
  final bool? read;

  /// Node emits DELIVERED receipts.
  final bool? delivery;

  /// "Appear offline" backstop.
  final bool? quiet;

  /// The node answered with an `{"error":…}` shape.
  final String? error;

  const DmReceiptsPolicy({this.read, this.delivery, this.quiet, this.error});

  /// This firmware understands receipts at all.
  bool get supported => error == null && read != null;
}

/// The command that flips READ receipts on the node.
///
/// This is the app's ONE sanctioned write of persisted node config
/// (plan §8.5/D3 — the app otherwise never persists node state and never
/// sends `json save`). It is narrow, explicit and user-initiated: nothing
/// but a deliberate toggle ever calls it, and `off` is the node's own
/// default so a virgin node needs no write at all.
String dmReceiptsReadCommand(bool on) =>
    'dm receipts read ${on ? 'on' : 'off'}';

/// The read-only query.
const String kDmReceiptsQuery = 'dm receipts';

/// Parses the `dm receipts` response. Returns a policy with [supported]
/// false when the lines are not a receipts shape (old firmware answers
/// `Unknown command`, which must read as "no receipts here", never as off).
DmReceiptsPolicy parseDmReceiptsPolicy(List<String> responseLines) {
  for (final raw in responseLines) {
    final line = raw.trim();
    if (!line.startsWith('{')) continue;
    final Object? decoded;
    try {
      decoded = jsonDecode(line);
    } on FormatException {
      continue;
    }
    if (decoded is! Map<String, dynamic>) continue;
    final error = decoded['error'];
    if (error is String) return DmReceiptsPolicy(error: error);
    final read = decoded['read'];
    if (read is! bool) continue; // JSON, but not a receipts shape
    final delivery = decoded['delivery'];
    final quiet = decoded['quiet'];
    return DmReceiptsPolicy(
      read: read,
      delivery: delivery is bool ? delivery : null,
      quiet: quiet is bool ? quiet : null,
    );
  }
  return const DmReceiptsPolicy();
}

/// Parses one classified line into a [DmReceipt], or null when it is not a
/// receipt (or is a malformed/unknown one — see [kReceiptLineSpec]).
///
/// Takes the already-classified [EvtLine] rather than raw text so there is
/// exactly one `[EVT]` tokenizer in the app ([parseEvtLine]).
DmReceipt? parseDmReceipt(ClassifiedLine line) {
  if (line is! EvtLine) return null;
  if (line.category != kReceiptCategory || line.event != kReceiptEvent) {
    return null;
  }
  final peer = NodeId.tryParse(line.kv['peer'] ?? '');
  if (peer == null) return null;
  final seq = int.tryParse(line.kv['seq'] ?? '');
  if (seq == null || seq < 0) return null;
  final kind = switch (line.kv['kind']) {
    'delivered' => DmReceiptKind.delivered,
    'read' => DmReceiptKind.read,
    _ => null, // unknown kind: drop it, never guess
  };
  if (kind == null) return null;
  return DmReceipt(peer: peer, seq: seq, kind: kind);
}
