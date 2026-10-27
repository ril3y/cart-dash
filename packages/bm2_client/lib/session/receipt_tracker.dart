// Ported from BattleMesh 2.0 (BM2): battlemesh2/app/lib/session/receipt_tracker.dart
// at commit c63d0f1 (read-only port for Cart Dash; see
// packages/bm2_client/README.md for what changed and why).
/// Outbound receipt tracking (docs/dm-receipts-plan.md §8.4).
///
/// LAYER 2 — pure Dart, no Flutter/plugin/DB imports (plan §3 hard rule).
/// Clock-injected and timer-free: the host drives [sweep], so every
/// transition here is deterministic under test.
///
/// Shape borrowed from `KeyExchangeTracker`, with the one correction the
/// plan calls out: expiry is PER ENTRY. That class's single `_lingerTimer`
/// is right for one-at-a-time key exchange and wrong for N concurrent
/// pending receipts.
library;

import '../protocol/models.dart';
import '../protocol/receipts.dart';

/// How long a tracked message waits for a receipt before the app says, in
/// plain words, that nothing came back.
///
/// ASSUMPTION to reconcile with the firmware (docs/dm-receipts-plan.md
/// §4/§5): the node lingers `RECEIPT_LINGER_MS` = 15 s hunting for a
/// piggyback opportunity, and under the §5.5 tier policy a standalone
/// receipt may be suppressed entirely — so in piggyback-only mode a receipt
/// rides the peer's NEXT frame, which may be much later or never.
///
/// This window therefore does not mean "failed"; it means "we have not been
/// told". A receipt arriving after it still upgrades the bubble
/// ([ingest] deliberately accepts late receipts).
const Duration kReceiptWait = Duration(seconds: 90);

/// How long an unattributable receipt is held before it is discarded.
///
/// A receipt can BEAT its own ack: the node prints the `dm send` JSON and can
/// emit the receipt in the same serial burst (piggybacked on a frame already
/// going out, or a peer one hop away), while the app only calls [track] after
/// `await runner.run(...)` resolves. Receipts landing in that window used to
/// be dropped on the floor, which is precisely how a delivered DM never got
/// its check (Riley, hardware, 2026-08-27).
const Duration kEarlyReceiptHold = Duration(seconds: 30);

/// Most unattributed receipts kept at once — a bound so a chatty or hostile
/// node cannot grow this without limit.
const int kMaxEarlyReceipts = 32;

class _Tracked {
  final String messageId;
  final NodeId peer;
  final int seq;

  /// When to declare [MessageStatus.unconfirmed]; null once the entry has
  /// been confirmed or has already said its piece.
  DateTime? deadline;

  /// Highest status this entry has reached — guards against an out-of-order
  /// DELIVERED demoting an already-READ bubble.
  MessageStatus status;

  _Tracked({
    required this.messageId,
    required this.peer,
    required this.seq,
    required this.deadline,
    required this.status,
  });
}

/// Correlates node-minted send seqs with the receipts that come back, and
/// ages out the ones that do not.
class ReceiptTracker {
  /// Receives every status transition this tracker decides.
  final void Function(String messageId, MessageStatus status) onStatus;

  /// Wait before [MessageStatus.unconfirmed]; see [kReceiptWait].
  final Duration wait;

  ReceiptTracker({required this.onStatus, this.wait = kReceiptWait});

  /// Keyed `peerHex:seq` — the pair the node actually acknowledges.
  final Map<String, _Tracked> _byKey = {};

  /// Receipts that arrived before their [track], with their arrival time.
  /// Replayed by [track]; aged out by [sweep].
  final Map<String, (DmReceipt, DateTime)> _early = {};

  static String _key(NodeId peer, int seq) => '${peer.hex}:$seq';

  /// Entries still waiting on a receipt (test/console visibility).
  int get waitingCount => _byKey.values.where((t) => t.deadline != null).length;

  /// Starts tracking [messageId], sent to [peer] as node seq [seq].
  ///
  /// Call this ONLY when the send ack actually carried a seq. A node with no
  /// receipt support reports none, and an untracked message must stay
  /// [MessageStatus.sent] forever rather than drifting to `unconfirmed` —
  /// "this firmware cannot tell us" and "this firmware told us nothing" are
  /// different claims and the app must not conflate them.
  void track(String messageId, NodeId peer, int seq, DateTime at) {
    // SEQ_NONE means the node did NOT track this send (receipts disabled, or
    // the typed prefix did not fit) — "no receipt will ever arrive for this",
    // per the firmware's own contract at `DmCommand.h`'s send path. Tracking
    // it would age a perfectly fine message into `unconfirmed`.
    if (seq == kSeqNone) return;
    final key = _key(peer, seq);
    _byKey[key] = _Tracked(
      messageId: messageId,
      peer: peer,
      seq: seq,
      deadline: at.add(wait),
      status: MessageStatus.sent,
    );
    // A receipt that beat this call is waiting here — apply it now.
    final early = _early.remove(key);
    if (early != null) ingest(early.$1, early.$2);
  }

  /// Applies one receipt off the wire. Unknown (peer, seq) pairs are ignored
  /// — a receipt we cannot attribute changes nothing on screen.
  ///
  /// Upgrades only: a late DELIVERED never demotes a bubble already READ.
  void ingest(DmReceipt receipt, DateTime at) {
    final key = _key(receipt.peer, receipt.seq);
    final entry = _byKey[key];
    if (entry == null) {
      // Not (yet) attributable. Hold it briefly rather than dropping it:
      // the ack it belongs to may still be in flight (see
      // [kEarlyReceiptHold]). Bounded, oldest evicted first.
      if (_early.length >= kMaxEarlyReceipts) {
        final oldest = _early.entries.reduce(
          (a, b) => a.value.$2.isBefore(b.value.$2) ? a : b,
        );
        _early.remove(oldest.key);
      }
      _early[key] = (receipt, at);
      return;
    }
    final next = receipt.status;
    if (entry.status == MessageStatus.read) return; // already terminal
    if (next == MessageStatus.delivered &&
        entry.status == MessageStatus.delivered) {
      return; // duplicate DELIVERED (the node re-acks retransmits, §D7)
    }
    entry.status = next;
    entry.deadline = null; // confirmed; stop the unconfirmed clock
    onStatus(entry.messageId, next);
    if (next == MessageStatus.read) {
      // Nothing further can arrive for this message.
      _byKey.remove(_key(receipt.peer, receipt.seq));
    }
  }

  /// Ages out entries whose wait has elapsed. Each fires ONCE; the mapping
  /// is kept so a late receipt can still upgrade the bubble afterwards.
  void sweep(DateTime now) {
    _early.removeWhere(
      (_, held) => now.difference(held.$2) >= kEarlyReceiptHold,
    );
    for (final entry in _byKey.values) {
      final deadline = entry.deadline;
      if (deadline == null || now.isBefore(deadline)) continue;
      entry.deadline = null;
      entry.status = MessageStatus.unconfirmed;
      onStatus(entry.messageId, MessageStatus.unconfirmed);
    }
  }

  /// The node rebooted: its pending-receipt state is gone, so nothing more
  /// is coming for anything still waiting (plan §8.4 — reconcile rather than
  /// leave bubbles spinning). Says `unconfirmed`, never `failed`: the send
  /// itself was accepted.
  void reconcileAfterReboot() {
    final waiting = _byKey.values
        .where((t) => t.deadline != null)
        .toList(growable: false);
    for (final entry in waiting) {
      entry.deadline = null;
      entry.status = MessageStatus.unconfirmed;
      onStatus(entry.messageId, MessageStatus.unconfirmed);
    }
  }

  /// Drops everything (session teardown).
  void clear() {
    _byKey.clear();
    _early.clear();
  }
}
