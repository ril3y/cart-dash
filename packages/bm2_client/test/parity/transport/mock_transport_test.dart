// Parity fixture from BattleMesh 2.0 (BM2): battlemesh2/app/test/transport/mock_transport_test.dart
// at commit c63d0f1. Kept as close to the original as the port allows, so
// drift from BM2 shows up as a failing test here.
/// MockTransport tests (plan §4 `MockTransport`): Expect/Emit script with
/// byte-exact chunks + delays, unsolicited Inject, injectDetach /
/// injectBootBanner, and the Demo node's canned conversation.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:bm2_client/transport/mock_transport.dart';
import 'package:bm2_client/transport/node_transport.dart';
import 'package:test/test.dart';

const noResetCaps = TransportCaps(
  resetsOnOpen: false,
  name: 'test node',
  maxWrite: 512,
);

/// Collects raw byte chunks and errors from a transport.
class ByteSink {
  final chunks = <Uint8List>[];
  final errors = <Object>[];
  late final StreamSubscription<Uint8List> _sub;

  ByteSink(NodeTransport t) {
    _sub = t.bytes.listen(chunks.add, onError: errors.add);
  }

  String get text =>
      utf8.decode(chunks.expand((c) => c).toList(), allowMalformed: true);

  Future<void> cancel() => _sub.cancel();
}

Future<void> pump([int ms = 20]) =>
    Future<void>.delayed(Duration(milliseconds: ms));

Uint8List wire(String s) => Uint8List.fromList(utf8.encode(s));

void main() {
  group('open / boot banner', () {
    test('resetsOnOpen caps play the boot banner in multiple chunks', () async {
      final t = MockTransport(); // default caps: resetsOnOpen=true
      final sink = ByteSink(t);
      await t.open();
      await pump();
      expect(sink.text, MockTransport.bootBannerText);
      expect(
        sink.chunks.length,
        greaterThan(1),
        reason: 'banner must arrive torn into byte chunks',
      );
      expect(sink.text, endsWith(MockTransport.prompt));
      await t.close();
    });

    test('no-reset caps stay silent on open', () async {
      final t = MockTransport(caps: noResetCaps);
      final sink = ByteSink(t);
      await t.open();
      await pump();
      expect(sink.text, isEmpty);
      await t.close();
    });

    test('link stream reports opening -> open', () async {
      final t = MockTransport(caps: noResetCaps);
      final states = <TransportLink>[];
      final sub = t.link.listen(states.add);
      await t.open();
      await pump();
      expect(states, [TransportLink.opening, TransportLink.open]);
      await sub.cancel();
      await t.close();
    });
  });

  group('Expect/Emit script', () {
    test('matching command emits echo then the scripted chunks', () async {
      final t = MockTransport(
        caps: noResetCaps,
        script: [
          Expect(RegExp(r'^peers$'), Emit.text('no peers\r\n> ', chunkSize: 4)),
        ],
      );
      final sink = ByteSink(t);
      await t.open();
      await t.write(wire('peers\r'));
      await pump();
      expect(sink.text, 'peers\r\nno peers\r\n> ');
      expect(
        sink.chunks.length,
        greaterThan(2),
        reason: 'chunkSize 4 must tear the response',
      );
      await t.close();
    });

    test('echoCommands=false suppresses the echo', () async {
      final t = MockTransport(
        caps: noResetCaps,
        echoCommands: false,
        script: [Expect(RegExp(r'^status$'), Emit.text('OK\r\n> '))],
      );
      final sink = ByteSink(t);
      await t.open();
      await t.write(wire('status\r'));
      await pump();
      expect(sink.text, 'OK\r\n> ');
      await t.close();
    });

    test('command may arrive torn across multiple writes', () async {
      final t = MockTransport(
        caps: noResetCaps,
        echoCommands: false,
        script: [Expect(RegExp(r'^identity$'), Emit.text('id-resp\r\n> '))],
      );
      final sink = ByteSink(t);
      await t.open();
      await t.write(wire('ident'));
      await t.write(wire('ity\r'));
      await pump();
      expect(sink.text, 'id-resp\r\n> ');
      await t.close();
    });

    test('non-sticky entries are consumed; sticky entries repeat', () async {
      final t = MockTransport(
        caps: noResetCaps,
        echoCommands: false,
        script: [
          Expect(RegExp(r'^once$'), Emit.text('first\r\n> ')),
          Expect(RegExp(r'^always$'), Emit.text('again\r\n> '), sticky: true),
        ],
        onUnmatched: Emit.text('?\r\n> '),
      );
      final sink = ByteSink(t);
      await t.open();
      await t.write(wire('once\ronce\ralways\ralways\r'));
      await pump();
      expect(sink.text, 'first\r\n> ?\r\n> again\r\n> again\r\n> ');
      await t.close();
    });

    test('inter-chunk delays are honored', () async {
      final t = MockTransport(
        caps: noResetCaps,
        echoCommands: false,
        script: [
          Expect(
            RegExp(r'^slow$'),
            Emit(
              [utf8.encode('AB'), utf8.encode('CD')],
              delays: const [Duration.zero, Duration(milliseconds: 80)],
            ),
          ),
        ],
      );
      final sink = ByteSink(t);
      await t.open();
      await t.write(wire('slow\r'));
      await pump();
      expect(sink.text, 'AB', reason: 'second chunk still delayed');
      await pump(100);
      expect(sink.text, 'ABCD');
      await t.close();
    });

    test('followUps arrive after their delay (pending-flush doctrine)', () async {
      final t = MockTransport(
        caps: noResetCaps,
        echoCommands: false,
        script: [
          Expect(
            RegExp(r'^dm send [0-9A-F]{16} .+$'),
            Emit.text('Queued: key exchange\r\n> '),
            followUps: [
              Inject(
                Emit.text('[INF][DM] Pending DM sent after key exchange\r\n'),
                at: const Duration(milliseconds: 60),
              ),
            ],
          ),
        ],
      );
      final sink = ByteSink(t);
      await t.open();
      await t.write(wire('dm send DE300DE3000000C3 hello\r'));
      await pump();
      expect(sink.text, 'Queued: key exchange\r\n> ');
      await pump(100);
      expect(
        sink.text,
        'Queued: key exchange\r\n> [INF][DM] Pending DM sent after key exchange\r\n',
      );
      await t.close();
    });
  });

  group('injection', () {
    test('inject() delivers unsolicited bytes without a write', () async {
      final t = MockTransport(caps: noResetCaps);
      final sink = ByteSink(t);
      await t.open();
      t.inject(Emit.text('[BC] From DE300DE3000000C3: hi\r\n', chunkSize: 7));
      await pump();
      expect(sink.text, '[BC] From DE300DE3000000C3: hi\r\n');
      expect(sink.chunks.length, greaterThan(1));
      await t.close();
    });

    test('scheduled Inject fires at its offset after open', () async {
      final t = MockTransport(
        caps: noResetCaps,
        injects: [
          Inject(Emit.text('late\r\n'), at: const Duration(milliseconds: 70)),
        ],
      );
      final sink = ByteSink(t);
      await t.open();
      await pump();
      expect(sink.text, isEmpty);
      await pump(100);
      expect(sink.text, 'late\r\n');
      await t.close();
    });

    test('injectBootBanner emits the banner mid-session', () async {
      final t = MockTransport(caps: noResetCaps);
      final sink = ByteSink(t);
      await t.open();
      t.injectBootBanner();
      await pump();
      expect(sink.text, MockTransport.bootBannerText);
      await t.close();
    });

    test('injectDetach: PortGone on bytes, link detached, write throws, '
        're-open recovers', () async {
      final t = MockTransport(caps: noResetCaps);
      final sink = ByteSink(t);
      final states = <TransportLink>[];
      final linkSub = t.link.listen(states.add);
      await t.open();
      await pump();

      t.injectDetach();
      await pump();
      expect(sink.errors.single, isA<PortGone>());
      expect(states.last, TransportLink.detached);
      expect(t.linkState, TransportLink.detached);
      await expectLater(t.write(wire('x\r')), throwsA(isA<PortGone>()));

      // Re-attach path (plan §5.3): a later open succeeds again.
      await t.open();
      expect(t.linkState, TransportLink.open);
      await linkSub.cancel();
      await t.close();
    });
  });

  group('write guards', () {
    test('write before open throws PortGone', () async {
      final t = MockTransport(caps: noResetCaps);
      await expectLater(t.write(wire('x\r')), throwsA(isA<PortGone>()));
      await t.close();
    });

    test('write larger than maxWrite throws WriteFailed', () async {
      final t = MockTransport(
        caps: const TransportCaps(
          resetsOnOpen: false,
          name: 'tiny',
          maxWrite: 8,
        ),
      );
      await t.open();
      await expectLater(
        t.write(wire('123456789\r')),
        throwsA(isA<WriteFailed>()),
      );
      await t.close();
    });
  });

  group('demo node', () {
    test('boots, provisions, answers peers, and acks sends', () async {
      final t = MockTransport.demo();
      expect(t.caps.resetsOnOpen, isTrue);
      expect(t.caps.name, 'Demo node');

      final sink = ByteSink(t);
      await t.open();
      await pump();
      expect(sink.text, contains('BattleMesh 2.0'));

      await t.write(wire('json on\r'));
      await t.write(wire('identity\r'));
      await t.write(wire('status\r'));
      await t.write(wire('peers\r'));
      await t.write(wire('send hello island\r'));
      await pump(50);

      expect(sink.text, contains('{"jsonMode":true}'));
      expect(sink.text, contains('"nodeId":"DE300DE3000000A1"'));
      expect(sink.text, contains('"state":"SYNCHRONIZED"'));
      expect(sink.text, contains('"id":"DE300DE3000000B2"'));
      expect(sink.text, contains('"delivery":null'));
      expect(sink.text, contains('Broadcast sent'));
      await t.close();
    });

    test('known peer DM acks sent; fresh peer queues then flushes', () async {
      final t = MockTransport.demo();
      final sink = ByteSink(t);
      await t.open();
      await pump();

      await t.write(wire('dm send DE300DE3000000B2 hi neighbor\r'));
      await pump(50);
      expect(sink.text, contains('[DM] Sent 48 bytes encrypted'));

      await t.write(wire('dm send DE300DE3000000C3 first contact\r'));
      await pump(50);
      expect(sink.text, contains('Queued: key exchange'));
      expect(
        sink.text,
        isNot(contains('Pending DM sent')),
        reason: 'flush arrives only after the keyx delay',
      );
      await t.close();
    });
  });
}
