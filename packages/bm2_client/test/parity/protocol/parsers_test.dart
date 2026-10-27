// Parity fixture from BattleMesh 2.0 (BM2): battlemesh2/app/test/protocol/parsers_test.dart
// at commit c63d0f1. Kept as close to the original as the port allows, so
// drift from BM2 shows up as a failing test here.
/// Parsers tests (plan §11 row 3): all send-ack shapes incl. legacy
/// NO_SESSION→pending; JSON shapes (`delivery:null`, pubKey absent-not-null,
/// error shape never merged); id case normalization — plus the inbound/EVT/
/// pending-flush parsers and the wire byte budget.
library;

import 'package:bm2_client/protocol/models.dart';
import 'package:bm2_client/protocol/parsers.dart';
import 'package:test/test.dart';

void main() {
  final t0 = DateTime.utc(2026, 8, 19, 12);

  group('parseInbound', () {
    test('DM line', () {
      final msg = parseInbound('[DM] From 89E23971C06E3B42: hey', t0)!;
      expect(msg.kind, InboundKind.dm);
      expect(msg.src.hex, '89E23971C06E3B42');
      expect(msg.body, 'hey');
      expect(msg.receivedAt, t0);
    });

    test('BC line with colons in the body', () {
      final msg = parseInbound(
        '[BC] From F1A9EF6F522D9DB8: eta: 5 min: ok',
        t0,
      )!;
      expect(msg.kind, InboundKind.broadcast);
      expect(msg.body, 'eta: 5 min: ok');
    });

    test('empty body allowed', () {
      expect(parseInbound('[DM] From 89E23971C06E3B42: ', t0)!.body, '');
    });

    test('non-inbound shapes return null', () {
      for (final line in [
        '[DM] Sent 48 bytes encrypted', // the named §5.2 trap
        '[DM] From 89E23971C06E3B4: short id',
        '[DM] From 89E23971C06E3B421: long id',
        '[DM] From 89e23971c06e3b42: lowercase',
        '[DM] From 89E23971C06E3B42:no space',
        '[INF][DM] Pending DM sent after key exchange',
        'From 89E23971C06E3B42: bare',
      ]) {
        expect(parseInbound(line, t0), isNull, reason: line);
      }
    });
  });

  group('parseEvtLine', () {
    test('kv pairs in wire order', () {
      final evt = parseEvtLine(
        '[EVT] BEACON.RX type=AUTHORITY rssi=-55 src=AB12',
      )!;
      expect(evt.category, 'BEACON');
      expect(evt.event, 'RX');
      expect(evt.kv.keys.toList(), ['type', 'rssi', 'src']);
      expect(evt.kv['rssi'], '-55');
    });

    test('value keeps everything after the first =', () {
      final evt = parseEvtLine('[EVT] CAP.STATE expr=a=b=c')!;
      expect(evt.kv['expr'], 'a=b=c');
    });

    test('empty value allowed', () {
      expect(parseEvtLine('[EVT] DM.QUEUED dst=')!.kv['dst'], '');
    });

    test('no kv section → empty map', () {
      expect(parseEvtLine('[EVT] SYNC.LOST')!.kv, isEmpty);
    });

    test('non-matching shapes return null', () {
      for (final line in [
        '[EVT] 5815 PACKET_TX RSSI=0 SNR=0 len=34', // legacy timestamped
        '[EVT] 6796 STATE_CHANGED 1->2',
        '[EVT] BEACON.RX flag then=1', // bare token breaks strict kv
        '[EVT]DM.QUEUED dst=X',
        '[DBG] DM.QUEUED dst=X',
      ]) {
        expect(parseEvtLine(line), isNull, reason: line);
      }
    });
  });

  group('parseSendAck — every §5.4 shape', () {
    test('prose sent', () {
      expect(
        parseSendAck('[DM] Sent 48 bytes encrypted')!.kind,
        SendAckKind.sent,
      );
    });

    test('JSON sent (real broadcast ack, sends.bin)', () {
      expect(parseSendAck('{"sent":true,"bytes":47}')!.kind, SendAckKind.sent);
    });

    test('prose queued → pending, never failed', () {
      expect(
        parseSendAck('Queued: key exchange')!.kind,
        SendAckKind.queuedOnNode,
      );
    });

    test('JSON queued (real first-contact ack, sends.bin) carries dst', () {
      final ack = parseSendAck(
        '{"sent":false,"queued":true,"dst":"89E23971C06E3B42"}',
      )!;
      expect(ack.kind, SendAckKind.queuedOnNode);
      expect(ack.detail, '89E23971C06E3B42');
    });

    test('legacy NO_SESSION → pending, never failed', () {
      expect(
        parseSendAck('{"sent":false,"error":"NO_SESSION"}')!.kind,
        SendAckKind.queuedOnNode,
      );
    });

    test('Encrypt failed with hint', () {
      final ack = parseSendAck('Encrypt failed: no session key')!;
      expect(ack.kind, SendAckKind.failed);
      expect(ack.detail, 'no session key');
    });

    test('TX failed with hint', () {
      final ack = parseSendAck('TX failed: LBT timeout')!;
      expect(ack.kind, SendAckKind.failed);
      expect(ack.detail, 'LBT timeout');
    });

    test('DM TX failure carries the [DM] prefix (DmCommand.h) → failed', () {
      final ack = parseSendAck('[DM] TX failed: -1')!;
      expect(ack.kind, SendAckKind.failed);
      expect(ack.detail, '-1');
    });

    test('JSON sent:false with a non-NO_SESSION error → failed with hint', () {
      final ack = parseSendAck('{"sent":false,"error":"RADIO_DOWN"}')!;
      expect(ack.kind, SendAckKind.failed);
      expect(ack.detail, 'RADIO_DOWN');
    });

    test('non-ack lines return null', () {
      for (final line in [
        '{"mode":"json","status":"enabled"}', // JSON but no sent key
        '{"sent":"yes"}', // wrong type
        '{"sent":', // malformed JSON
        '[42]', // JSON but not a map... not even { prefix
        'hello world',
        '[DM] From 89E23971C06E3B42: Queued: key exchange',
        '',
      ]) {
        expect(parseSendAck(line), isNull, reason: line);
      }
    });
  });

  group('parsePendingDmAction', () {
    test('the three verbs', () {
      expect(
        parsePendingDmAction(
          '[INF][DM] Pending DM sent after key exchange (55 bytes)',
        ),
        PendingDmAction.sent,
      );
      expect(
        parsePendingDmAction('[INF][DM] Pending DM re-queued (1 left)'),
        PendingDmAction.requeued,
      );
      // Real wire (DmHandler.cpp): dropped emits at WARN, not INF.
      expect(
        parsePendingDmAction(
          '[WRN][DM] Pending DM dropped: '
          'encrypt failed (KEY_EXCHANGE_FAILED)',
        ),
        PendingDmAction.dropped,
      );
      expect(
        parsePendingDmAction(
          '[WRN][DM] Pending DM dropped: encrypted but TX failed',
        ),
        PendingDmAction.dropped,
      );
    });

    test('non-flush lines return null', () {
      for (final line in [
        '[INF][DM] KEY_REQUEST sent for 89E23971...',
        '[INF][DM] Pending DM sentinel', // \b guard
        'Pending DM sent after key exchange',
      ]) {
        expect(parsePendingDmAction(line), isNull, reason: line);
      }
    });
  });

  group('parsePeersJson', () {
    const realShape =
        '{"active":2,"capacity":32,"rxQuality":100,"peers":['
        '{"nodeId":"89E23971C06E3B42","score":84,"rssi":-37,"delivery":100},'
        '{"nodeId":"F1A9EF6F522D9DB8","score":79,"rssi":-41,"delivery":100}]}';

    test('real wire shape (provisioning.bin): nodeId key, full rows', () {
      final peers = parsePeersJson(realShape, t0);
      expect(peers, hasLength(2));
      expect(peers[0].id.hex, '89E23971C06E3B42');
      expect(peers[0].score, 84);
      expect(peers[0].rssi, -37);
      expect(peers[0].delivery, 100);
      expect(peers[0].hasPubKey, isFalse); // absent-not-null
      expect(peers[0].lastSeen, t0);
    });

    test('mock/demo shape: id key, delivery:null stays null, hasPubKey', () {
      const json =
          '{"peers":['
          '{"id":"DE300DE3000000B2","score":180,"rssi":-72,"delivery":92,"hasPubKey":true},'
          '{"id":"DE300DE3000000C3","score":95,"rssi":-89,"delivery":null}]}';
      final peers = parsePeersJson(json, t0);
      expect(peers, hasLength(2));
      expect(peers[0].hasPubKey, isTrue);
      expect(peers[0].delivery, 92);
      expect(peers[1].delivery, isNull, reason: 'null ≠ 0 ≠ 100 — render --');
      expect(peers[1].hasPubKey, isFalse);
    });

    test(
      'id case normalization: lowercase wire id canonicalizes uppercase',
      () {
        final peers = parsePeersJson(
          '{"peers":[{"nodeId":"89e23971c06e3b42","score":1}]}',
          t0,
        );
        expect(peers.single.id.hex, '89E23971C06E3B42');
      },
    );

    test('error shape is never merged', () {
      expect(parsePeersJson('{"error":"BUSY"}', t0), isEmpty);
      expect(
        parsePeersJson(
          '{"error":"BUSY","peers":[{"nodeId":"89E23971C06E3B42","score":1}]}',
          t0,
        ),
        isEmpty,
      );
    });

    test('malformed / non-peers input yields empty, never throws', () {
      for (final json in [
        'not json',
        '{"active":2}', // no peers key
        '{"peers":"nope"}',
        '[1,2,3]',
        '',
      ]) {
        expect(parsePeersJson(json, t0), isEmpty, reason: json);
      }
    });

    test('rows with invalid ids are skipped, valid rows kept', () {
      final peers = parsePeersJson(
        '{"peers":[{"nodeId":"XYZ","score":9},'
        '{"nodeId":"89E23971C06E3B42","score":7}]}',
        t0,
      );
      expect(peers, hasLength(1));
      expect(peers.single.score, 7);
    });
  });

  group('parseIdentity', () {
    test('real JSON shape (provisioning.bin)', () {
      final info = parseIdentity([
        '{"publicKey":"8E9B5EE8C319C55106FEDC546AE63BB83B32187B22F742FED11649A1FBF713B2","nodeId":"56979EDBCF94AF44"}',
      ])!;
      expect(info.nodeId.hex, '56979EDBCF94AF44');
      expect(info.publicKey, startsWith('8E9B5EE8'));
    });

    test('prose shape with id case normalization', () {
      final info = parseIdentity([
        '[Identity] Public key: 8E9B5EE8C319C551...',
        '[Identity] Node ID: 56979edbcf94af44',
      ])!;
      expect(info.nodeId.hex, '56979EDBCF94AF44');
      expect(info.publicKey, '8E9B5EE8C319C551...');
    });

    test('no id anywhere → null', () {
      expect(parseIdentity(['Log level: INFO', '{"mode":"json"}']), isNull);
    });
  });

  group('parseStatus', () {
    test('real JSON shape (provisioning.bin) — no peer count on the wire', () {
      final status = parseStatus([
        '{"state":"SYNCHRONIZED","score":78,"txInfraBeacon":true,"txPeerBeacon":true,"relay":true,"sleepAggressive":false,"timeSynced":true}',
      ])!;
      expect(status.state, 'SYNCHRONIZED');
      expect(status.score, 78);
      expect(status.peerCount, 0);
    });

    test('peers count honored when present (mock/demo shape)', () {
      final status = parseStatus([
        '{"state":"SYNCHRONIZED","score":87,"peers":2}',
      ])!;
      expect(status.peerCount, 2);
    });

    test('prose where JSON expected → null (JSON-drift watchdog food)', () {
      expect(parseStatus(['State: SYNCHRONIZED', 'Score: 78']), isNull);
      expect(parseStatus([]), isNull);
    });
  });

  group('wire byte budget (plan §5.4)', () {
    test('constants', () {
      expect(kMaxDmWireBytes, 550);
      expect(kComposeCharCap, 198);
      // The real send limit: firmware DM_MAX_USER_PAYLOAD (DM + broadcast).
      expect(kMaxMessageBytes, 120);
    });

    test('550 ASCII bytes fit, 551 do not', () {
      expect(fitsWireBudget('a' * 550), isTrue);
      expect(fitsWireBudget('a' * 551), isFalse);
    });

    test('UTF-8-aware: chars ≠ bytes', () {
      expect(fitsWireBudget('é' * 275), isTrue); // 550 bytes
      expect(fitsWireBudget('é' * 276), isFalse); // 552 bytes, only 276 chars
    });
  });
}
