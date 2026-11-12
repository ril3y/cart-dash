// Parity fixture from BattleMesh 2.0 (BM2): battlemesh2/app/test/session/node_session_test.dart
// at commit c63d0f1. Kept as close to the original as the port allows, so
// drift from BM2 shows up as a failing test here.
// ignore_for_file: sort_unnamed_constructors_first -- verbatim BM2 test.
/// NodeSession FSM suite (plan §11 row 5): cold connect (resetsOnOpen
/// true/false); wake probe; banner from every state → resync + dedup reset;
/// JSON-drift retry-once; provisioning failure ladder; detach/re-attach.
///
/// The FSM is driven by scripted MockTransport BYTE CHUNKS (torn lines and
/// all); a fake clock drives every timer, so no test waits wall-clock time.
library;

import 'dart:async';

import 'package:bm2_client/protocol/models.dart';
import 'package:bm2_client/session/command_runner.dart';
import 'package:bm2_client/session/node_session.dart';
import 'package:bm2_client/transport/mock_transport.dart';
import 'package:bm2_client/transport/node_transport.dart';
import 'package:test/test.dart';

import 'fake_clock.dart';
import 'protocol_fakes.dart';

const ownId = '5D8914F85D8914F8';
const peerId = '89E2397189E23971';

/// The standard happy-path provisioning script (all sticky so re-provisioning
/// after reboots/reconnects works), responses chunked to exercise tearing.
List<Expect> provisioningScript() => [
  Expect(
    RegExp(r'^json on$'),
    Emit.text('{"jsonMode":true}\r\n> ', chunkSize: 7),
    sticky: true,
  ),
  Expect(
    RegExp(r'^log debug$'),
    Emit.text('Log level set to DEBUG\r\n> ', chunkSize: 9),
    sticky: true,
  ),
  Expect(
    RegExp(r'^identity$'),
    Emit.text(
      '{"nodeId":"$ownId","publicKey":"04AB12CD"}\r\n> ',
      chunkSize: 11,
    ),
    sticky: true,
  ),
  Expect(
    RegExp(r'^status$'),
    Emit.text(
      '{"state":"SYNCHRONIZED","score":87,"peers":2}\r\n> ',
      chunkSize: 13,
    ),
    sticky: true,
  ),
  Expect(
    RegExp(r'^peers$'),
    Emit.text('{"peers":[{"id":"$peerId","score":95}]}\r\n> ', chunkSize: 10),
    sticky: true,
  ),
];

class Harness {
  final FakeClock clock;
  final MockTransport mock;
  final RecordingTransport transport;
  final NodeSession session;
  final phases = <SessionPhase>[];
  final classified = <ClassifiedLine>[];
  int readyCount = 0;

  Harness._(this.clock, this.mock, this.transport, this.session) {
    session.phase.listen(phases.add);
    session.lines.listen(classified.add);
    session.becameReady.listen((_) => readyCount++);
  }

  factory Harness({
    List<Expect>? script,
    bool resetsOnOpen = true,
    Emit? onUnmatched,
  }) {
    final clock = FakeClock();
    final mock = MockTransport(
      script: script ?? provisioningScript(),
      onUnmatched: onUnmatched,
      caps: TransportCaps(
        resetsOnOpen: resetsOnOpen,
        name: 'Mock node',
        maxWrite: 512,
      ),
    );
    final transport = RecordingTransport(mock);
    final session = NodeSession(
      transport: transport,
      clock: clock,
      framer: FakeLineFramer(),
      classifier: FakeLineClassifier(),
    );
    return Harness._(clock, mock, transport, session);
  }

  List<String> get commands => transport.commands;

  Future<void> untilPhase(SessionPhase phase) =>
      waitUntil(() => session.currentPhase == phase);
}

void main() {
  group('cold connect', () {
    test('resetsOnOpen=true: banner plays, provisioning sequence runs in '
        'order, READY', () async {
      final h = Harness();
      final connected = h.session.connect();
      await h.untilPhase(SessionPhase.ready);
      await connected;

      expect(
        h.phases,
        containsAllInOrder([
          SessionPhase.opening,
          SessionPhase.bootWait,
          SessionPhase.provisioning,
          SessionPhase.ready,
        ]),
      );
      expect(h.commands, [
        'json on',
        'log debug',
        'identity',
        'status',
        'peers',
      ]);
      expect(
        h.commands,
        isNot(contains('json save')),
        reason: 'plan §5.3: NEVER json save',
      );
      expect(h.session.ownId, NodeId.parse(ownId));
      expect(h.readyCount, 1);
      expect(h.classified.whereType<BootBanner>(), isNotEmpty);
      await h.session.disconnect();
    });

    test('resetsOnOpen=false: no banner; bare-\\r wake probe at 2 s → prompt '
        '→ provisioning', () async {
      final h = Harness(resetsOnOpen: false);
      final connected = h.session.connect();
      await h.untilPhase(SessionPhase.bootWait);
      expect(h.transport.writes, isEmpty, reason: 'nothing sent yet');

      await h.clock.advance(const Duration(seconds: 2));
      expect(h.transport.writes.first, '\r', reason: 'wake probe');

      // The probe's empty command draws the default bare prompt → exit.
      await h.untilPhase(SessionPhase.ready);
      await connected;
      expect(h.session.ownId, NodeId.parse(ownId));
      expect(
        h.transport.writes.where((w) => w == '\r'),
        hasLength(1),
        reason: 'prompt answered the first probe — no further knocking',
      );
      await h.session.disconnect();
    });

    test('probes repeat every 3 s while the prompt is missing', () async {
      // No banner, and swallow every probe (no prompt back).
      final h = Harness(resetsOnOpen: false, onUnmatched: Emit([]));
      unawaited(h.session.connect());
      await h.untilPhase(SessionPhase.bootWait);

      await h.clock.advance(const Duration(seconds: 2)); // first probe
      expect(h.transport.writes, ['\r']);
      await h.clock.advance(const Duration(seconds: 3));
      await h.clock.advance(const Duration(seconds: 3));
      expect(h.transport.writes, [
        '\r',
        '\r',
        '\r',
      ], reason: 'periodic knocking, one probe per interval');
      expect(h.session.currentPhase, SessionPhase.bootWait);
      await h.session.disconnect();
    });

    test('REGRESSION (field 2026-08-20): continuous chatter does not starve '
        'the wake probe', () async {
      // A non-rebooting BLE reconnect: log debug is still on, so the node
      // emits a line every second. The old quiet-gated probe never fired.
      final h = Harness(resetsOnOpen: false, onUnmatched: Emit([]));
      unawaited(h.session.connect());
      await h.untilPhase(SessionPhase.bootWait);

      for (var i = 0; i < 4; i++) {
        h.mock.inject(Emit.text('[DBG][RADIO] chatter line $i\r\n'));
        await h.clock.advance(const Duration(seconds: 1));
      }
      expect(
        h.transport.writes,
        isNotEmpty,
        reason: 'probe fired at 2 s despite sub-2 s chatter gaps',
      );
      expect(h.transport.writes.first, '\r');
      await h.session.disconnect();
    });

    test('boot budget expiry keeps knocking with another probe', () async {
      final h = Harness(resetsOnOpen: false, onUnmatched: Emit([]));
      unawaited(h.session.connect());
      await h.untilPhase(SessionPhase.bootWait);

      await h.clock.advance(const Duration(seconds: 15)); // budget expiry
      expect(h.transport.writes, isNotEmpty);
      expect(
        h.transport.writes.every((w) => w == '\r'),
        isTrue,
        reason: 'only bare-CR probes while BOOT_WAIT lasts',
      );
      expect(h.session.currentPhase, SessionPhase.bootWait);
      await h.session.disconnect();
    });
  });

  group('mid-session boot banner (any state → BOOT_WAIT)', () {
    test('banner at READY: abort(reboot), dedup reset, re-provision, '
        'becameReady fires again', () async {
      final h = Harness();
      await h.session.connect();
      expect(h.readyCount, 1);

      // Seed the dedup window; the reboot must clear it.
      final seen = InboundMsg(
        kind: InboundKind.dm,
        src: NodeId.parse(peerId),
        body: 'hi',
        receivedAt: DateTime.fromMillisecondsSinceEpoch(1000000001000),
      );
      expect(h.session.dedup.accept(seen), isTrue);
      expect(h.session.dedup.accept(seen), isFalse);

      h.mock.injectBootBanner();
      await waitUntil(() => h.readyCount == 2);
      expect(h.session.currentPhase, SessionPhase.ready);
      expect(
        h.session.dedup.accept(seen),
        isTrue,
        reason: 'dedup window resets on reboot (plan §5.4)',
      );
      await h.session.disconnect();
    });

    test('banner mid-response: in-flight command aborts with reason=reboot, '
        'session re-provisions', () async {
      final h = Harness(
        script: [
          ...provisioningScript(),
          // Response that never reaches a prompt — the banner interrupts it.
          Expect(RegExp(r'^hang$'), Emit.text('partial output\r\n')),
        ],
      );
      await h.session.connect();

      final errors = <Object>[];
      unawaited(
        h.session.runner.run('hang').then<void>((_) {}, onError: errors.add),
      );
      await waitUntil(() => h.transport.commands.contains('hang'));

      h.mock.injectBootBanner();
      await waitUntil(() => errors.isNotEmpty);
      expect(
        (errors.single as CommandError).abortReason,
        CommandAbortReason.reboot,
      );

      await h.untilPhase(SessionPhase.ready);
      expect(h.readyCount, 2);
      await h.session.disconnect();
    });
  });

  group('JSON-drift watchdog', () {
    test(
      'prose where JSON expected → resend json on, retry once → READY',
      () async {
        final h = Harness(
          script: [
            // First `identity` answers prose (consumed), the sticky JSON one
            // handles the retry.
            Expect(
              RegExp(r'^identity$'),
              Emit.text('Identity: prose drift\r\n> '),
            ),
            ...provisioningScript(),
          ],
        );
        await h.session.connect();

        expect(h.session.currentPhase, SessionPhase.ready);
        expect(h.session.ownId, NodeId.parse(ownId));
        final identityRuns = h.commands.where((c) => c == 'identity').length;
        final jsonOnRuns = h.commands.where((c) => c == 'json on').length;
        expect(identityRuns, 2, reason: 'retried exactly once');
        expect(jsonOnRuns, 2, reason: 'json on resent before the retry');
        await h.session.disconnect();
      },
    );

    test('second drift failure → treated as reboot (BOOT_WAIT)', () async {
      final script =
          provisioningScript()
              .where((e) => !e.cmd.hasMatch('identity'))
              .toList()
            ..add(
              Expect(
                RegExp(r'^identity$'),
                Emit.text('Identity: still prose\r\n> '),
                sticky: true,
              ),
            );
      final h = Harness(script: script);
      unawaited(h.session.connect());

      // identity drifts twice → treat as reboot → back to BOOT_WAIT.
      await waitUntil(
        () =>
            h.commands.where((c) => c == 'identity').length >= 2 &&
            h.session.currentPhase == SessionPhase.bootWait,
      );
      expect(h.session.ownId, isNull);
      await h.session.disconnect();
    });
  });

  group('provisioning failure ladder', () {
    test(
      'a provisioning timeout retreats to BOOT_WAIT, then recovers',
      () async {
        final h = Harness(
          script: [
            // First identity: response but NO prompt → 3 s timeout.
            Expect(RegExp(r'^identity$'), Emit.text('{"partial":true}\r\n')),
            ...provisioningScript(),
          ],
        );
        unawaited(h.session.connect());
        await waitUntil(() => h.commands.contains('identity'));

        await h.clock.advance(const Duration(seconds: 3)); // command timeout
        await h.untilPhase(SessionPhase.bootWait);

        // Quiet → probe → prompt → provisioning retries with the sticky script.
        await h.clock.advance(const Duration(seconds: 2));
        await h.untilPhase(SessionPhase.ready);
        expect(h.session.ownId, NodeId.parse(ownId));
        await h.session.disconnect();
      },
    );
  });

  group('detach / re-attach', () {
    test('PortGone → RECONNECT_WAIT, in-flight aborts detach, backoff '
        'reopen → BOOT_WAIT → READY', () async {
      final h = Harness(
        script: [
          ...provisioningScript(),
          Expect(RegExp(r'^hang$'), Emit.text('no prompt here\r\n')),
        ],
      );
      await h.session.connect();

      final errors = <Object>[];
      unawaited(
        h.session.runner.run('hang').then<void>((_) {}, onError: errors.add),
      );
      await waitUntil(() => h.transport.commands.contains('hang'));

      h.mock.injectDetach();
      await waitUntil(() => errors.isNotEmpty);
      expect(
        (errors.single as CommandError).abortReason,
        CommandAbortReason.detach,
      );
      expect(h.session.currentPhase, SessionPhase.reconnectWait);

      final opensBefore = h.transport.openCalls;
      await h.clock.advance(const Duration(seconds: 1)); // backoff rung 1
      expect(h.transport.openCalls, opensBefore + 1);

      // Reopen resets the node (CP2102): banner → provisioning → ready.
      await h.untilPhase(SessionPhase.ready);
      expect(h.readyCount, 2);
      await h.session.disconnect();
    });

    test('open failures walk the 1/2/5/5 s ladder', () async {
      final h = Harness();
      await h.mock.close(); // every open() now throws OpenFailed
      unawaited(h.session.connect());
      await h.untilPhase(SessionPhase.reconnectWait);
      expect(h.transport.openCalls, 1);

      await h.clock.advance(const Duration(seconds: 1));
      expect(h.transport.openCalls, 2);
      await h.clock.advance(const Duration(seconds: 2));
      expect(h.transport.openCalls, 3);
      await h.clock.advance(const Duration(seconds: 5));
      expect(h.transport.openCalls, 4);
      await h.clock.advance(const Duration(seconds: 5)); // last rung repeats
      expect(h.transport.openCalls, 5);
      expect(h.session.currentPhase, SessionPhase.reconnectWait);
      await h.session.disconnect();
    });
  });

  group('line routing', () {
    test('inbound [BC]/[DM] interleaved mid-response reach the line stream; '
        'the command response stays clean', () async {
      final h = Harness(
        script: [
          ...provisioningScript(),
          Expect(
            RegExp(r'^score$'),
            Emit.text(
              'line one\r\n'
              '[BC] From $peerId: mid-response shout\r\n'
              'line two\r\n> ',
            ),
          ),
        ],
      );
      await h.session.connect();

      final result = await h.session.runner.run('score');
      expect(result.lines, [
        'line one',
        'line two',
      ], reason: 'async traffic routed away by the classifier');
      await waitUntil(() => h.classified.whereType<InboundBc>().isNotEmpty);
      final bc = h.classified.whereType<InboundBc>().single;
      expect(bc.msg.body, 'mid-response shout');
      expect(bc.msg.src, NodeId.parse(peerId));
      await h.session.disconnect();
    });

    test(
      'response lines with nothing in flight surface as OrphanLine',
      () async {
        final h = Harness();
        await h.session.connect();
        final orphansBefore = h.session.runner.orphanCount;

        h.mock.inject(Emit.text('mystery prose from nowhere\r\n'));
        await waitUntil(() => h.session.runner.orphanCount > orphansBefore);
        expect(
          h.classified.whereType<OrphanLine>().map((l) => l.raw),
          contains('mystery prose from nowhere'),
        );
        await h.session.disconnect();
      },
    );

    test(
      'pending-flush and EVT lines are classified onto the stream',
      () async {
        final h = Harness();
        await h.session.connect();

        h.mock.inject(
          Emit.text(
            '[INF][DM] Pending DM sent after key exchange\r\n'
            '[EVT] DM.QUEUED dst=$peerId\r\n',
          ),
        );
        await waitUntil(() => h.classified.whereType<EvtLine>().isNotEmpty);
        final pending = h.classified.whereType<PendingDmLine>().single;
        expect(pending.action, PendingDmAction.sent);
        final evt = h.classified.whereType<EvtLine>().single;
        expect(evt.category, 'DM');
        expect(evt.event, 'QUEUED');
        expect(evt.kv['dst'], peerId);
        await h.session.disconnect();
      },
    );
  });

  test('disconnect: shutdown abort, transport closed, DISCONNECTED', () async {
    final h = Harness();
    await h.session.connect();

    final errors = <Object>[];
    unawaited(
      h.session.runner.run('hang').then<void>((_) {}, onError: errors.add),
    );

    await h.session.disconnect();
    expect(h.session.currentPhase, SessionPhase.disconnected);
    await pumpEventQueue2();
    if (errors.isNotEmpty) {
      expect(
        (errors.single as CommandError).abortReason,
        CommandAbortReason.shutdown,
      );
    }
    expect(h.mock.linkState, TransportLink.detached);
  });
}
