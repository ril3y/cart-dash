// Parity fixture from BattleMesh 2.0 (BM2): battlemesh2/app/test/protocol/receipts_test.dart
// at commit c63d0f1. Kept as close to the original as the port allows, so
// drift from BM2 shows up as a failing test here.
// ignore_for_file: no_adjacent_strings_in_list -- verbatim BM2 test.
/// Receipt wire parsing (docs/dm-receipts-plan.md §7).
///
/// The firmware half did not exist when these were written, so every shape
/// here is the plan's spec, pinned in `kReceiptLineSpec`. If receipts-fw
/// lands something different, these tests are the reconciliation point.
library;

import 'package:bm2_client/protocol/line_classifier.dart';
import 'package:bm2_client/protocol/models.dart';
import 'package:bm2_client/protocol/parsers.dart';
import 'package:bm2_client/protocol/receipts.dart';
import 'package:test/test.dart';

void main() {
  final classifier = LineClassifier();
  final peer = NodeId.parse('AABBCCDDEEFF0011');

  group('parseDmReceipt', () {
    test('delivered and read, off the spec line', () {
      final d = parseDmReceipt(
        classifier.classify(
          '[EVT] DM.RECEIPT peer=AABBCCDDEEFF0011 seq=1234567 kind=delivered',
        ),
      );
      expect(d, isNotNull);
      expect(d!.peer, peer);
      expect(d.seq, 1234567);
      expect(d.kind, DmReceiptKind.delivered);
      expect(d.status, MessageStatus.delivered);

      final r = parseDmReceipt(
        classifier.classify(
          '[EVT] DM.RECEIPT peer=AABBCCDDEEFF0011 seq=1234567 kind=read',
        ),
      );
      expect(r!.kind, DmReceiptKind.read);
      expect(r.status, MessageStatus.read);
    });

    test('an UNKNOWN kind is dropped, never guessed into a checkmark', () {
      expect(
        parseDmReceipt(
          classifier.classify(
            '[EVT] DM.RECEIPT peer=AABBCCDDEEFF0011 seq=1 kind=maybe',
          ),
        ),
        isNull,
      );
      // A future firmware adding a third kind must not silently render as
      // "delivered" on an app that predates it.
      expect(
        parseDmReceipt(
          classifier.classify(
            '[EVT] DM.RECEIPT peer=AABBCCDDEEFF0011 seq=1 kind=DELIVERED',
          ),
        ),
        isNull,
        reason:
            'the spec pins lowercase; a case mismatch is drift to flag, '
            'not to paper over',
      );
    });

    test('malformed peer/seq yields nothing', () {
      for (final line in const [
        '[EVT] DM.RECEIPT peer=NOTHEX seq=1 kind=delivered',
        '[EVT] DM.RECEIPT peer=AABBCCDDEEFF0011 seq=abc kind=delivered',
        '[EVT] DM.RECEIPT seq=1 kind=delivered',
        '[EVT] DM.RECEIPT peer=AABBCCDDEEFF0011 kind=delivered',
      ]) {
        expect(parseDmReceipt(classifier.classify(line)), isNull, reason: line);
      }
    });

    test('unrelated lines are not receipts', () {
      for (final line in const [
        '[EVT] DM.QUEUED dst=AABBCCDDEEFF0011 len=10',
        '[EVT] BEACON.RX type=AUTHORITY rssi=-37',
        '[DM] From AABBCCDDEEFF0011: hello',
        '[INF][DM] KEY_REQUEST sent for AABBCCDD...',
      ]) {
        expect(parseDmReceipt(classifier.classify(line)), isNull, reason: line);
      }
    });
  });

  group('parseSendAck carries the node-minted seq (§7.2)', () {
    test('JSON sent + queued shapes', () {
      expect(
        parseSendAck(
          '{"sent":true,"seq":1234567,"dst":"AABBCCDDEEFF0011"}',
        )?.seq,
        1234567,
      );
      final queued = parseSendAck(
        '{"sent":false,"queued":true,"seq":42,"dst":"AABBCCDDEEFF0011"}',
      );
      expect(queued!.kind, SendAckKind.queuedOnNode);
      expect(queued.seq, 42);
      // `detail` still carries dst — the typed seq did not overload it.
      expect(queued.detail, 'AABBCCDDEEFF0011');
    });

    test('prose shape', () {
      expect(
        parseSendAck('[DM] Sent 24 bytes encrypted seq=1234567')?.seq,
        1234567,
      );
    });

    test('RECEIPT-LESS firmware reports no seq — and still parses', () {
      // This is the graceful-degradation contract: an old node keeps working
      // and its messages simply cannot be tracked.
      final prose = parseSendAck('[DM] Sent 24 bytes encrypted');
      expect(prose!.kind, SendAckKind.sent);
      expect(prose.seq, isNull);

      final json = parseSendAck('{"sent":true}');
      expect(json!.kind, SendAckKind.sent);
      expect(json.seq, isNull);

      final legacyQueued = parseSendAck(
        '{"sent":false,"queued":true,"dst":"AABBCCDDEEFF0011"}',
      );
      expect(legacyQueued!.seq, isNull);
      expect(legacyQueued.detail, 'AABBCCDDEEFF0011');
    });
  });

  group('parseDmReceiptsPolicy (§6.3)', () {
    test('the documented shape', () {
      final p = parseDmReceiptsPolicy(const [
        '{"read":false,"delivery":true,"quiet":false,"tier":"MEDIUM",'
            '"airtimeMsPerMin":98,"ratioPct":2}',
      ]);
      expect(p.supported, isTrue);
      expect(p.read, isFalse);
      expect(p.delivery, isTrue);
      expect(p.quiet, isFalse);
    });

    test('OLD firmware is unsupported, NOT "off"', () {
      // The distinction matters: "off" is a promise the app cannot make
      // about a node that has never heard of receipts.
      final unknown = parseDmReceiptsPolicy(const ['Unknown command: dm']);
      expect(unknown.supported, isFalse);
      expect(unknown.read, isNull);

      final err = parseDmReceiptsPolicy(const ['{"error":"DM not enabled"}']);
      expect(err.supported, isFalse);
      expect(err.error, 'DM not enabled');
    });
  });

  test('the read opt-in command is exactly what the plan specifies', () {
    expect(dmReceiptsReadCommand(true), 'dm receipts read on');
    expect(dmReceiptsReadCommand(false), 'dm receipts read off');
  });
}
