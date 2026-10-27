// Ported from BattleMesh 2.0 (BM2): battlemesh2/app/lib/session/dm_send_tracker.dart
// at commit c63d0f1 (read-only port for Cart Dash; see
// packages/bm2_client/README.md for what changed and why).
/// DmSendTracker (plan §3 `dm_send_tracker.dart`, §5.4).
///
/// LAYER 2 — pure Dart, no Flutter/plugin/DB imports (plan §3 hard rule).
library;

import '../protocol/models.dart';

/// A status change the tracker wants applied to a message record.
typedef DmStatusChange =
    void Function(String messageId, MessageStatus status, {String? hint});

class _PendingRecord {
  final String messageId;
  final NodeId peer;
  const _PendingRecord(this.messageId, this.peer);
}

/// Tracks outbound DM lifecycle: sent/pending/failed + the FIFO
/// pending→sent flip (plan §5.4):
///
/// - `[INF][DM] Pending DM sent after key exchange` carries NO peer id —
///   flips the OLDEST pending record, one flip per line (web-UI doctrine).
/// - `Pending DM dropped` fails the oldest.
/// - Reboot: pre-reboot `pending` (on-node) records flip to failed(rebooted)
///   (plan §5.4 queuedOnPhone semantics; §11 `dm_send_tracker_test`).
class DmSendTracker {
  /// Receives every status transition the tracker decides.
  final DmStatusChange onStatus;

  DmSendTracker({required this.onStatus});

  final List<_PendingRecord> _fifo = [];

  /// Registers [messageId] (to [peer]) as pending ON THE NODE, in FIFO order,
  /// and reports the `pending` status (amber bubble, "queued on node — key
  /// exchange in progress", plan §7).
  void recordPending(String messageId, NodeId peer) {
    _fifo.add(_PendingRecord(messageId, peer));
    onStatus(messageId, MessageStatus.pending);
  }

  /// Removes a record that resolved directly (ack said sent/failed before it
  /// ever queued) and reports [status].
  void resolveImmediate(
    String messageId,
    MessageStatus status, {
    String? hint,
  }) {
    _fifo.removeWhere((r) => r.messageId == messageId);
    onStatus(messageId, status, hint: hint);
  }

  /// Applies one `[INF][DM] Pending DM …` flush line: sent → flip oldest to
  /// sent; dropped → fail oldest; re-queued → no-op. ONE flip per line
  /// (plan §5.4 FIFO flip). A flush with nothing pending is ignored.
  void handlePendingFlush(PendingDmAction action) {
    switch (action) {
      case PendingDmAction.sent:
        if (_fifo.isEmpty) return;
        final record = _fifo.removeAt(0);
        onStatus(record.messageId, MessageStatus.sent);
      case PendingDmAction.dropped:
        if (_fifo.isEmpty) return;
        final record = _fifo.removeAt(0);
        onStatus(
          record.messageId,
          MessageStatus.failed,
          hint: 'dropped by node',
        );
      case PendingDmAction.requeued:
        break; // still pending — nothing changes
    }
  }

  /// Reboot detected: every on-node pending record → failed(rebooted).
  void failAllPendingOnReboot() {
    final victims = List<_PendingRecord>.of(_fifo);
    _fifo.clear();
    for (final record in victims) {
      onStatus(record.messageId, MessageStatus.failed, hint: 'node rebooted');
    }
  }

  /// Number of on-node pending records (test/console visibility).
  int get pendingCount => _fifo.length;
}
