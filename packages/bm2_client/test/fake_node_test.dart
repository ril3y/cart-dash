// FakeNode and the Cart Dash additions to the session (ProvisionProfile,
// the open preamble), driven through the ported NodeSession with fake time.
import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:bm2_client/bm2_client.dart';
import 'package:bm2_client/testing.dart';
import 'package:fake_async/fake_async.dart';
import 'package:test/test.dart';

/// 160 x BS: the line-kill Cart Dash sends before the first `\r`.
final _lineKill = Uint8List.fromList(List.filled(160, 0x08));

void main() {
  NodeSession session(FakeNode node, {Uint8List? preamble}) => NodeSession(
    transport: node,
    profile: ProvisionProfile.cartDash,
    openPreamble: preamble,
  );

  group('provisioning with the Cart Dash profile', () {
    for (final (name, make) in [
      ('USB packets', FakeNode.new),
      ('USB, torn at random', () => FakeNode(tear: Random(7))),
      (
        'BLE notifications, torn at random',
        () => FakeNode.nus(tear: Random(3)),
      ),
      ('BLE, MTU 23', () => FakeNode.nus(mtu: 23, tear: Random(11))),
    ]) {
      test('reaches READY over $name', () {
        fakeAsync((fa) {
          final node = make();
          final s = session(node);
          var ready = false;
          unawaited(s.connect().then((_) => ready = true));
          fa.elapse(const Duration(seconds: 5));
          expect(ready, isTrue);
          expect(s.currentPhase, SessionPhase.ready);
          expect(s.ownId?.hex, node.nodeId);
          expect(s.ownIdentity?.publicKey, node.publicKey);
          expect(node.commands, ProvisionProfile.cartDash.commands);
          expect(s.provisioned.keys, ['status', 'ble', 'control gpio list']);
          final list =
              jsonDecode(s.provisioned['control gpio list']!.lines.single)
                  as Map<String, Object?>;
          expect((list['gpios']! as List).length, 6);
          expect(
            s.provisioned['ble']!.lines,
            contains('Pairing:    passkey (set)'),
          );
        });
      });
    }

    test('the default profile is still BM2 (parity)', () {
      expect(ProvisionProfile.bm2App.commands, [
        'json on',
        'log debug',
        'identity',
        'status',
        'peers',
      ]);
    });

    test('a JSON step that answers prose is retried after `json on`', () {
      fakeAsync((fa) {
        final node = FakeNode();
        final s = NodeSession(
          transport: node,
          profile: const ProvisionProfile(
            setup: ['json off'],
            seed: [ProvisionStep('control gpio list')],
          ),
        );
        s.connect().ignore();
        fa.elapse(const Duration(seconds: 5));
        expect(s.currentPhase, SessionPhase.ready);
        expect(node.commands, [
          'json off',
          'identity',
          'json on',
          'identity',
          'control gpio list',
        ]);
      });
    });
  });

  group('line-kill preamble', () {
    test('without it a command torn by a detach runs on reconnect', () {
      fakeAsync((fa) {
        final node = FakeNode();
        final s = session(node);
        s.connect().ignore();
        fa.elapse(const Duration(seconds: 5));
        node.detachAfterBytes = 9; // "send hell" reaches the box, then gone
        s.runner.run('send hello mesh').ignore();
        fa.elapse(const Duration(milliseconds: 10));
        expect(node.partialLine, 'send hell');
        node.attach();
        fa.elapse(const Duration(seconds: 6));
        // BOOT_WAIT's bare "\r" probe completed the fragment.
        expect(node.commands, contains('send hell'));
      });
    });

    for (final (name, make) in [
      ('USB', FakeNode.new),
      ('BLE', () => FakeNode.nus(tear: Random(5))),
    ]) {
      test('with it the torn command is erased first ($name)', () {
        fakeAsync((fa) {
          final node = make();
          final s = session(node, preamble: _lineKill);
          s.connect().ignore();
          fa.elapse(const Duration(seconds: 5));
          node.detachAfterBytes = 9;
          s.runner.run('send hello mesh').ignore();
          fa.elapse(const Duration(milliseconds: 10));
          expect(node.partialLine, 'send hell');
          node.attach();
          fa.elapse(const Duration(seconds: 6));
          expect(s.currentPhase, SessionPhase.ready);
          expect(node.commands.where((c) => c.startsWith('send')), isEmpty);
          // The preamble is the first thing written after each open.
          final opens = node.written.indexed.where((e) => e.$2 == 0x08).length;
          expect(opens, 2 * 160);
        });
      });
    }

    test('the longest guarded command fits inside the preamble', () {
      final longest = 'dm send ${'A' * 16} ${'x' * 120}';
      expect(longest.length, lessThanOrEqualTo(_lineKill.length));
    });
  });

  group('control gpio', () {
    late FakeNode node;
    setUp(() => node = FakeNode()..json = true);

    void run(String line) =>
        unawaited(node.write(Uint8List.fromList(utf8.encode('$line\r'))));

    test('read answers JSON, write prose; list declares six relays', () {
      fakeAsync((fa) {
        final out = <String>[];
        node.bytes.listen((b) => out.add(utf8.decode(b)));
        unawaited(node.open());
        run('control gpio write RELAY_5 1');
        run('control gpio read RELAY_5');
        fa.flushTimers();
        final text = out.join();
        expect(text, contains('RELAY_5 (pin 45) <- 1'));
        expect(text, contains('{"role":"RELAY_5","pin":45,"value":1}'));
        expect(node.roles.values, [1, 2, 41, 42, 45, 46]);
      });
    });

    test('a write cancels an armed pulse', () {
      fakeAsync((fa) {
        unawaited(node.open());
        run('control gpio pulse RELAY_6 1 1500');
        expect(node.levels['RELAY_6'], 1);
        run('control gpio write RELAY_6 0');
        expect(node.armedPulses, isEmpty);
        fa.elapse(const Duration(seconds: 2));
        expect(node.levels['RELAY_6'], 0);
      });
    });

    test('a console pulse reverts to the level it read', () {
      fakeAsync((fa) {
        unawaited(node.open());
        node.levels['RELAY_2'] = 1;
        run('control gpio pulse RELAY_2 1 300');
        fa.elapse(const Duration(milliseconds: 400));
        expect(node.levels['RELAY_2'], 1);
      });
    });

    test('a second pulse on the same pin is PIN_BUSY', () {
      fakeAsync((fa) {
        final out = <String>[];
        node.bytes.listen((b) => out.add(utf8.decode(b)));
        unawaited(node.open());
        run('control gpio pulse RELAY_1 1 1000');
        run('control gpio pulse RELAY_1 1 1000');
        fa.flushMicrotasks();
        fa.elapse(Duration.zero);
        expect(
          out.join(),
          contains('Pulse already active on this pin (or no free timer slot)'),
        );
      });
    });

    test('a remote pulse always ends at 0; a remote write has no cap', () {
      fakeAsync((fa) {
        node.levels['RELAY_3'] = 1;
        node.remotePulse('RELAY_3', 500);
        fa.elapse(const Duration(seconds: 1));
        expect(node.levels['RELAY_3'], 0);
        node.remoteWrite('RELAY_3', 1);
        fa.elapse(const Duration(minutes: 1));
        expect(node.levels['RELAY_3'], 1);
      });
    });

    test('restart parks every relay and clears the inbox', () {
      fakeAsync((fa) {
        unawaited(node.open());
        run('control gpio write RELAY_1 1');
        node.receive('89E23971C06E3B42', 'hi', dm: true);
        node.restart();
        expect(node.levels.values, everyElement(0));
        expect(node.inboxCount, 0);
        expect(node.linkState, TransportLink.detached);
        fa.elapse(const Duration(seconds: 1));
        expect(node.linkState, TransportLink.attached);
      });
    });
  });

  test('inbox since/read and the async lines a message prints', () {
    fakeAsync((fa) {
      final node = FakeNode();
      final s = session(node);
      final lines = <ClassifiedLine>[];
      s.lines.listen(lines.add);
      s.connect().ignore();
      fa.elapse(const Duration(seconds: 5));
      node.receive('89E23971C06E3B42', 'Ride at 5?', dm: true);
      fa.elapse(Duration.zero);
      expect(lines.whereType<InboundDm>().single.msg.body, 'Ride at 5?');
      expect(
        lines.whereType<EvtLine>().where((e) => e.event == 'RX'),
        hasLength(1),
      );
      InboxSnapshot? snap;
      unawaited(
        s.runner.run('inbox since 0').then((r) {
          snap = parseInboxSince(r.lines);
        }),
      );
      fa.elapse(Duration.zero);
      expect(snap!.highWater, 1);
      expect(snap!.messages.single.text, 'Ride at 5?');
    });
  });

  test('`ble mode` reboots the box (firmware bug, bench 2026-10-27)', () {
    fakeAsync((fa) {
      final node = FakeNode();
      unawaited(node.open());
      unawaited(node.write(Uint8List.fromList(utf8.encode('ble mode off\r'))));
      expect(node.restarts, 1);
    });
  });

  test('a busy port refuses to open', () {
    final node = FakeNode()..busy = true;
    expect(node.open(), throwsA(isA<OpenFailed>()));
  });
}
