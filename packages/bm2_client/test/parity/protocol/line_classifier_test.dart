// Parity fixture from BattleMesh 2.0 (BM2): battlemesh2/app/test/protocol/line_classifier_test.dart
// at commit c63d0f1. Kept as close to the original as the port allows, so
// drift from BM2 shows up as a failing test here.
/// LineClassifier tests (plan §11 row 2): the full §5.2 rule table —
/// each rule row has at least one test — `[DM] Sent…` = response vs
/// `[DM] From…` = inbound; `[EVT]` kv incl. long `hex=`; banner variants;
/// orphan counting (classifier side: never OrphanLine, rule-7 lines are the
/// orphan candidates).
library;

import 'package:bm2_client/protocol/line_classifier.dart';
import 'package:bm2_client/protocol/models.dart';
import 'package:test/test.dart';

void main() {
  final t0 = DateTime.utc(2026, 8, 19, 12);
  final classifier = LineClassifier(now: () => t0);

  group('rule 1 — [DM] From', () {
    test('inbound DM parses src, body, timestamp', () {
      final c = classifier.classify('[DM] From 89E23971C06E3B42: hola isla');
      expect(c, isA<InboundDm>());
      final msg = (c as InboundDm).msg;
      expect(msg.kind, InboundKind.dm);
      expect(msg.src.hex, '89E23971C06E3B42');
      expect(msg.body, 'hola isla');
      expect(msg.receivedAt, t0);
      expect(c.raw, '[DM] From 89E23971C06E3B42: hola isla');
    });

    test('"[DM] Sent N bytes encrypted" is a RESPONSE line, not inbound', () {
      expect(
        classifier.classify('[DM] Sent 48 bytes encrypted'),
        isA<ResponseLine>(),
      );
    });

    test('other [DM]-prefixed prose is a response line (sends.bin shape)', () {
      expect(
        classifier.classify(
          '[DM] Created session for peer 89E23971... at slot 0',
        ),
        isA<ResponseLine>(),
      );
    });

    test('exactly `From ` required — 15-hex or lowercase ids do not match', () {
      expect(
        classifier.classify('[DM] From 89E23971C06E3B4: short'),
        isA<ResponseLine>(),
      );
      expect(
        classifier.classify('[DM] From 89e23971c06e3b42: lower'),
        isA<ResponseLine>(),
      );
    });
  });

  group('rule 2 — [BC] From', () {
    test('inbound broadcast', () {
      final c = classifier.classify(
        '[BC] From F1A9EF6F522D9DB8: anyone past the ridge?',
      );
      expect(c, isA<InboundBc>());
      final msg = (c as InboundBc).msg;
      expect(msg.kind, InboundKind.broadcast);
      expect(msg.src.hex, 'F1A9EF6F522D9DB8');
      expect(msg.body, 'anyone past the ridge?');
    });

    test('inbound body containing banner text stays inbound (rule order)', () {
      final c = classifier.classify(
        '[BC] From F1A9EF6F522D9DB8: ===== BattleMesh 2.0',
      );
      expect(c, isA<InboundBc>());
    });

    test('empty body is legal', () {
      final c = classifier.classify('[BC] From F1A9EF6F522D9DB8: ');
      expect(c, isA<InboundBc>());
      expect((c as InboundBc).msg.body, '');
    });
  });

  group('rule 3 — [EVT]', () {
    test('DM.QUEUED (the one v1 consumes), real fixture line', () {
      final c = classifier.classify(
        '[EVT] DM.QUEUED dst=89E23971C06E3B42 len=10',
      );
      expect(c, isA<EvtLine>());
      final evt = c as EvtLine;
      expect(evt.category, 'DM');
      expect(evt.event, 'QUEUED');
      expect(evt.kv, {'dst': '89E23971C06E3B42', 'len': '10'});
    });

    test('BEACON.RX with many kv pairs, real fixture line', () {
      final c = classifier.classify(
        '[EVT] BEACON.RX type=AUTHORITY rssi=-37 snr=8 src=89E23971C06E3B42',
      );
      expect(c, isA<EvtLine>());
      final evt = c as EvtLine;
      expect(evt.category, 'BEACON');
      expect(evt.event, 'RX');
      expect(evt.kv['rssi'], '-37');
      expect(evt.kv.keys.toList(), ['type', 'rssi', 'snr', 'src']);
    });

    test('long hex= payload survives intact', () {
      final hex = 'AB' * 200;
      final c = classifier.classify('[EVT] RADIO.TXFRAME len=400 hex=$hex');
      expect(c, isA<EvtLine>());
      expect((c as EvtLine).kv['hex'], hex);
    });

    test('kv-less event line parses with empty kv', () {
      final c = classifier.classify('[EVT] SYNC.LOST');
      expect(c, isA<EvtLine>());
      expect((c as EvtLine).kv, isEmpty);
    });

    test('legacy timestamped shape ([EVT] 5815 PACKET_TX …, sends.bin) goes '
        'to the console as DiagLine(EVT), never to the orphan pool', () {
      for (final line in [
        '[EVT] 5815 PACKET_TX RSSI=0 SNR=0 len=34',
        '[EVT] 6796 STATE_CHANGED 1->2',
        '[EVT] 0 SYNC_ACHIEVED',
      ]) {
        final c = classifier.classify(line);
        expect(c, isA<DiagLine>(), reason: line);
        expect((c as DiagLine).tag, 'EVT', reason: line);
      }
    });
  });

  group('rule 4 — boot banner variants (cold_boot.bin)', () {
    for (final line in [
      '=================================',
      ' BattleMesh 2.0',
      '[OK] BattleMesh 2.0 started',
      '=== BattleMesh ESP32-S3 Platform ===',
      'ESP-ROM:esp32s3-20210327',
    ]) {
      test('"$line" → BootBanner', () {
        expect(classifier.classify(line), isA<BootBanner>());
      });
    }

    test('near-banner lines do NOT fire', () {
      expect(
        classifier.classify('==== 4 equals is data ===='),
        isA<ResponseLine>(),
      );
      expect(
        classifier.classify('BattleMesh 2.0 is great'),
        isA<ResponseLine>(),
      );
      expect(
        classifier.classify('[OK] Radio initialized'),
        isA<ResponseLine>(),
      );
    });
  });

  group('rule 5 — pending-DM flush lines', () {
    test('sent → PendingDmAction.sent (real FIFO-flip line, sends.bin)', () {
      final c = classifier.classify(
        '[INF][DM] Pending DM sent after key exchange (55 bytes)',
      );
      expect(c, isA<PendingDmLine>());
      expect((c as PendingDmLine).action, PendingDmAction.sent);
    });

    test('re-queued → requeued', () {
      final c = classifier.classify('[INF][DM] Pending DM re-queued (1 left)');
      expect(c, isA<PendingDmLine>());
      expect((c as PendingDmLine).action, PendingDmAction.requeued);
    });

    test('dropped → dropped (real WRN-level lines, DmHandler.cpp)', () {
      for (final line in [
        '[WRN][DM] Pending DM dropped: encrypt failed (KEY_EXCHANGE_FAILED)',
        '[WRN][DM] Pending DM dropped: encrypted but TX failed',
      ]) {
        final c = classifier.classify(line);
        expect(c, isA<PendingDmLine>(), reason: line);
        expect((c as PendingDmLine).action, PendingDmAction.dropped);
      }
    });

    test('rule 5 beats rule 6 despite the [INF]/[WRN] prefix', () {
      expect(
        classifier.classify('[INF][DM] Pending DM sent after key exchange'),
        isNot(isA<DiagLine>()),
      );
      expect(
        classifier.classify(
          '[WRN][DM] Pending DM dropped: encrypted but TX failed',
        ),
        isNot(isA<DiagLine>()),
      );
    });

    test('other [INF][DM] lines fall through to DiagLine', () {
      final c = classifier.classify(
        '[INF][DM] KEY_REQUEST sent for 89E23971...',
      );
      expect(c, isA<DiagLine>());
      expect((c as DiagLine).tag, 'INF');
    });
  });

  group('rule 6 — diagnostic tags', () {
    const samples = {
      'INF': '[INF][BEACON] New authority: 89E23971C06E3B42 score=91',
      'WRN': '[WRN][RADIO] LBT: Max retries exceeded, forcing TX',
      'ERR': '[ERR][DM] decrypt failed',
      'DBG': '[DBG][RADIO] LBT: Channel busy, retry 1/5, backoff 19 ms',
      'RX': '[RX] beacon seq=30',
      'TX': '[TX] AUTHORITY_BEACON seq=0',
      'AUTH': '[AUTH] sync lost',
      'MERGE': '[MERGE] Epoch synced to BeaconHandler: 9133',
      'Power': '[Power] Initial state: MAINS (config: MAINS)',
    };
    samples.forEach((tag, line) {
      test('[$tag] → DiagLine($tag)', () {
        final c = classifier.classify(line);
        expect(c, isA<DiagLine>());
        expect((c as DiagLine).tag, tag);
        expect(c.raw, line);
      });
    });

    test('bracket tags OUTSIDE the table are rule-7 response lines', () {
      for (final line in [
        '[Identity] Node ID: 56979EDBCF94AF44',
        '[PWR] Boot grace period ended',
        '[BM2-NVS] Initialized, free entries: 421',
      ]) {
        expect(classifier.classify(line), isA<ResponseLine>(), reason: line);
      }
    });
  });

  group('rule 7 — otherwise ResponseLine (orphan candidates)', () {
    test('JSON replies, prose, blank lines', () {
      for (final line in [
        '{"sent":true,"bytes":47}',
        '{"mode":"json","status":"enabled"}',
        'Log level: INFO',
        '',
      ]) {
        expect(classifier.classify(line), isA<ResponseLine>(), reason: line);
      }
    });

    test('classifier never returns OrphanLine — promotion is downstream', () {
      for (final line in [
        '',
        'stray prose',
        '[DM] Sent 48 bytes encrypted',
        '{"sent":true}',
        '[EVT] DM.QUEUED dst=89E23971C06E3B42 len=10',
      ]) {
        expect(
          classifier.classify(line),
          isNot(isA<OrphanLine>()),
          reason: line,
        );
      }
    });

    test(
      'orphan counting hook: rule-7 lines are countable in a mixed burst',
      () {
        const burst = [
          '{"active":2,"capacity":32,"peers":[]}', // response
          '[BC] From F1A9EF6F522D9DB8: hi', // inbound
          '[DBG][PROTO]   -> OK', // diag
          'unexpected prose from future firmware', // response ← the smoke alarm
          '[EVT] BEACON.TX type=AUTHORITY seq=1 score=78', // evt
        ];
        final orphanCandidates = burst
            .map(classifier.classify)
            .whereType<ResponseLine>()
            .length;
        expect(orphanCandidates, 2);
      },
    );
  });

  test('every classified line keeps its raw text for the console tail', () {
    const line = '[EVT] DM.QUEUED dst=89E23971C06E3B42 len=10';
    expect(classifier.classify(line).raw, line);
  });

  group(
    'untagged task/lifecycle diagnostics (field 2026-08-21 attribution)',
    () {
      final c = LineClassifier();
      test('measured shapes classify as DiagLine, not orphan fodder', () {
        for (final line in [
          '[RadioTask] irqPending() fallback',
          '[BLE] client connected',
          '[BLE] client disconnected, advertising',
          '[CLITask] Started',
          '[NodeTask] Started',
        ]) {
          expect(c.classify(line), isA<DiagLine>(), reason: line);
        }
      });
      test('REGRESSION: [DM] Sent stays a response line — the diag rule must '
          'never swallow command output', () {
        expect(c.classify('[DM] Sent 55 bytes encrypted'), isA<ResponseLine>());
      });
    },
  );
}
