// Parity fixture from BattleMesh 2.0 (BM2): battlemesh2/app/test/session/receipt_tracker_test.dart
// at commit c63d0f1. Kept as close to the original as the port allows, so
// drift from BM2 shows up as a failing test here.
/// ReceiptTracker (docs/dm-receipts-plan.md §8.4).
///
/// The invariant under test throughout: a MISSING receipt never becomes a
/// failure, and a checkmark state is only ever reached from a receipt that
/// actually arrived.
library;

import 'package:bm2_client/protocol/models.dart';
import 'package:bm2_client/protocol/receipts.dart';
import 'package:bm2_client/session/receipt_tracker.dart';
import 'package:test/test.dart';

void main() {
  final peer = NodeId.parse('AABBCCDDEEFF0011');
  final other = NodeId.parse('89E23971C06E3B42');
  final t0 = DateTime(2026, 8, 26, 12);

  late List<(String, MessageStatus)> seen;
  late ReceiptTracker tracker;

  setUp(() {
    seen = [];
    tracker = ReceiptTracker(
      onStatus: (id, status) => seen.add((id, status)),
      wait: const Duration(seconds: 30),
    );
  });

  DmReceipt receipt(NodeId p, int seq, DmReceiptKind kind) =>
      DmReceipt(peer: p, seq: seq, kind: kind);

  test('a DELIVERED receipt earns the delivered state', () {
    tracker.track('m1', peer, 7, t0);
    tracker.ingest(receipt(peer, 7, DmReceiptKind.delivered), t0);
    expect(seen, [('m1', MessageStatus.delivered)]);
  });

  test('READ upgrades a delivered message', () {
    tracker.track('m1', peer, 7, t0);
    tracker.ingest(receipt(peer, 7, DmReceiptKind.delivered), t0);
    tracker.ingest(
      receipt(peer, 7, DmReceiptKind.read),
      t0.add(const Duration(seconds: 5)),
    );
    expect(seen, [('m1', MessageStatus.delivered), ('m1', MessageStatus.read)]);
  });

  test('an out-of-order DELIVERED never demotes a READ bubble', () {
    tracker.track('m1', peer, 7, t0);
    tracker.ingest(receipt(peer, 7, DmReceiptKind.read), t0);
    tracker.ingest(
      receipt(peer, 7, DmReceiptKind.delivered),
      t0.add(const Duration(seconds: 1)),
    );
    expect(seen, [('m1', MessageStatus.read)]);
  });

  test('a duplicate DELIVERED does not re-fire (the node re-acks '
      'retransmits, D7)', () {
    tracker.track('m1', peer, 7, t0);
    tracker.ingest(receipt(peer, 7, DmReceiptKind.delivered), t0);
    tracker.ingest(
      receipt(peer, 7, DmReceiptKind.delivered),
      t0.add(const Duration(seconds: 3)),
    );
    expect(seen, [('m1', MessageStatus.delivered)]);
  });

  test('receipts are attributed by (peer, seq) — a seq collision across '
      'peers must not cross the wires', () {
    tracker.track('mine', peer, 7, t0);
    tracker.track('theirs', other, 7, t0);
    tracker.ingest(receipt(other, 7, DmReceiptKind.delivered), t0);
    expect(seen, [('theirs', MessageStatus.delivered)]);
  });

  test('an unattributable receipt changes nothing', () {
    tracker.track('m1', peer, 7, t0);
    tracker.ingest(receipt(peer, 999, DmReceiptKind.delivered), t0);
    tracker.ingest(receipt(other, 7, DmReceiptKind.read), t0);
    expect(seen, isEmpty);
  });

  group('the wait expiring', () {
    test('says UNCONFIRMED — never failed', () {
      tracker.track('m1', peer, 7, t0);
      tracker.sweep(t0.add(const Duration(seconds: 29)));
      expect(seen, isEmpty, reason: 'still inside the window');

      tracker.sweep(t0.add(const Duration(seconds: 31)));
      expect(seen, [('m1', MessageStatus.unconfirmed)]);
      expect(seen.map((e) => e.$2), isNot(contains(MessageStatus.failed)));
    });

    test('fires exactly once, however often it is swept', () {
      tracker.track('m1', peer, 7, t0);
      for (var i = 0; i < 5; i++) {
        tracker.sweep(t0.add(Duration(seconds: 31 + i)));
      }
      expect(seen, [('m1', MessageStatus.unconfirmed)]);
    });

    test('a LATE receipt still upgrades an unconfirmed bubble', () {
      // Piggyback-only mode (D9) means a receipt can ride the peer's next
      // frame minutes later. "Never confirmed" must stay correctable.
      tracker.track('m1', peer, 7, t0);
      tracker.sweep(t0.add(const Duration(seconds: 31)));
      tracker.ingest(
        receipt(peer, 7, DmReceiptKind.delivered),
        t0.add(const Duration(minutes: 4)),
      );
      expect(seen, [
        ('m1', MessageStatus.unconfirmed),
        ('m1', MessageStatus.delivered),
      ]);
    });

    test('a confirmed message never later ages into unconfirmed', () {
      tracker.track('m1', peer, 7, t0);
      tracker.ingest(receipt(peer, 7, DmReceiptKind.delivered), t0);
      tracker.sweep(t0.add(const Duration(minutes: 10)));
      expect(seen, [('m1', MessageStatus.delivered)]);
    });
  });

  test('reboot reconciles waiting messages to unconfirmed, not failed', () {
    tracker.track('m1', peer, 7, t0);
    tracker.track('m2', peer, 8, t0);
    tracker.ingest(receipt(peer, 8, DmReceiptKind.delivered), t0);
    seen.clear();

    tracker.reconcileAfterReboot();
    expect(seen, [
      ('m1', MessageStatus.unconfirmed),
    ], reason: 'only the one still waiting; m2 was already confirmed');
  });

  test('waitingCount reflects only the still-open entries', () {
    expect(tracker.waitingCount, 0);
    tracker.track('m1', peer, 7, t0);
    tracker.track('m2', peer, 8, t0);
    expect(tracker.waitingCount, 2);
    tracker.ingest(receipt(peer, 7, DmReceiptKind.delivered), t0);
    expect(tracker.waitingCount, 1);
    tracker.sweep(t0.add(const Duration(minutes: 1)));
    expect(tracker.waitingCount, 0);
  });
}
