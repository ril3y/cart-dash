// Parity fixture from BattleMesh 2.0 (BM2): battlemesh2/app/test/session/dm_send_tracker_test.dart
// at commit c63d0f1. Kept as close to the original as the port allows, so
// drift from BM2 shows up as a failing test here.
/// DmSendTracker suite (plan §11 row 7): FIFO pending→sent flip one-per-line;
/// dropped→failed; reboot fails pre-boot pendings.
library;

import 'package:bm2_client/protocol/models.dart';
import 'package:bm2_client/session/dm_send_tracker.dart';
import 'package:test/test.dart';

void main() {
  final peerA = NodeId.parse('5D8914F85D8914F8');
  final peerB = NodeId.parse('89E2397189E23971');

  late List<(String, MessageStatus, String?)> changes;
  late DmSendTracker tracker;

  setUp(() {
    changes = [];
    tracker = DmSendTracker(
      onStatus: (id, status, {hint}) => changes.add((id, status, hint)),
    );
  });

  test('recordPending reports pending in FIFO order', () {
    tracker.recordPending('m1', peerA);
    tracker.recordPending('m2', peerB);
    expect(tracker.pendingCount, 2);
    expect(changes, [
      ('m1', MessageStatus.pending, null),
      ('m2', MessageStatus.pending, null),
    ]);
  });

  test('pending-flush "sent" flips the OLDEST record, one flip per line', () {
    tracker.recordPending('m1', peerA);
    tracker.recordPending('m2', peerB);
    changes.clear();

    tracker.handlePendingFlush(PendingDmAction.sent);
    expect(changes, [('m1', MessageStatus.sent, null)]);
    expect(tracker.pendingCount, 1);

    tracker.handlePendingFlush(PendingDmAction.sent);
    expect(changes.last, ('m2', MessageStatus.sent, null));
    expect(tracker.pendingCount, 0);
  });

  test('pending-flush "dropped" fails the oldest', () {
    tracker.recordPending('m1', peerA);
    tracker.recordPending('m2', peerB);
    changes.clear();

    tracker.handlePendingFlush(PendingDmAction.dropped);
    expect(changes, [('m1', MessageStatus.failed, 'dropped by node')]);
    expect(tracker.pendingCount, 1);
  });

  test('pending-flush "re-queued" is a no-op', () {
    tracker.recordPending('m1', peerA);
    changes.clear();

    tracker.handlePendingFlush(PendingDmAction.requeued);
    expect(changes, isEmpty);
    expect(tracker.pendingCount, 1);
  });

  test('flush with nothing pending is ignored', () {
    tracker.handlePendingFlush(PendingDmAction.sent);
    tracker.handlePendingFlush(PendingDmAction.dropped);
    expect(changes, isEmpty);
  });

  test('reboot fails every pre-boot pending record', () {
    tracker.recordPending('m1', peerA);
    tracker.recordPending('m2', peerB);
    changes.clear();

    tracker.failAllPendingOnReboot();
    expect(changes, [
      ('m1', MessageStatus.failed, 'node rebooted'),
      ('m2', MessageStatus.failed, 'node rebooted'),
    ]);
    expect(tracker.pendingCount, 0);

    // A post-reboot flush must not resurrect anything.
    tracker.handlePendingFlush(PendingDmAction.sent);
    expect(changes, hasLength(2));
  });

  test('resolveImmediate removes the record so a later flush cannot '
      'mis-attribute', () {
    tracker.recordPending('m1', peerA);
    tracker.recordPending('m2', peerB);
    changes.clear();

    tracker.resolveImmediate('m1', MessageStatus.sent);
    expect(changes, [('m1', MessageStatus.sent, null)]);
    expect(tracker.pendingCount, 1);

    tracker.handlePendingFlush(PendingDmAction.sent);
    expect(changes.last, ('m2', MessageStatus.sent, null));
  });

  test('resolveImmediate passes the failure hint through', () {
    tracker.resolveImmediate(
      'm9',
      MessageStatus.failed,
      hint: 'Encrypt failed: no session',
    );
    expect(changes, [
      ('m9', MessageStatus.failed, 'Encrypt failed: no session'),
    ]);
  });
}
