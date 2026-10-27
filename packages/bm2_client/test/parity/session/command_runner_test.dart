// Parity fixture from BattleMesh 2.0 (BM2): battlemesh2/app/test/session/command_runner_test.dart
// at commit c63d0f1. Kept as close to the original as the port allows, so
// drift from BM2 shows up as a failing test here.
/// CommandRunner suite (plan §11 row 4): echo strip present/absent/noisy;
/// one-in-flight under concurrent callers; priority lanes; timeout→resync→
/// recover; abortAll typed reasons; reboot special case.
library;

import 'dart:async';

import 'package:bm2_client/session/command_runner.dart';
import 'package:test/test.dart';

import 'fake_clock.dart';

void main() {
  late FakeClock clock;
  late List<String> writes;
  late CommandRunner runner;

  setUp(() {
    clock = FakeClock();
    writes = [];
    runner = CommandRunner(
      send: (wire) async => writes.add(wire),
      clock: clock,
    );
  });

  Future<CommandResult> completeInFlight(
    Future<CommandResult> future,
    List<String> responseLines,
  ) async {
    await pumpEventQueue2();
    for (final line in responseLines) {
      runner.feedResponseLine(line);
    }
    runner.feedPromptSeen();
    return future;
  }

  group('wire format', () {
    test('writes cmd + \\r, never \\r\\n', () async {
      final f = runner.run('peers');
      await pumpEventQueue2();
      expect(writes, ['peers\r']);
      runner.feedPromptSeen();
      await f;
    });
  });

  group('echo strip', () {
    test('echo present: first line equal to command is dropped', () async {
      final result = await completeInFlight(runner.run('peers'), [
        'peers',
        '{"peers":[]}',
      ]);
      expect(result.lines, ['{"peers":[]}']);
    });

    test('echo absent: first data line is kept', () async {
      final result = await completeInFlight(runner.run('peers'), [
        '{"peers":[]}',
      ]);
      expect(result.lines, ['{"peers":[]}']);
    });

    test('noisy echo: whitespace-padded echo stripped, later identical '
        'data line kept', () async {
      final result = await completeInFlight(runner.run('status'), [
        '  status  ',
        'STATE: OK',
        'status',
      ]);
      // First line (echo, padded) dropped; the LATER literal 'status' is data.
      expect(result.lines, ['STATE: OK', 'status']);
    });

    test('only the first line is echo-eligible', () async {
      final result = await completeInFlight(runner.run('score'), [
        'not-echo',
        'score',
      ]);
      expect(result.lines, ['not-echo', 'score']);
    });
  });

  group('one in flight', () {
    test('second command waits for the first prompt', () async {
      final f1 = runner.run('first');
      final f2 = runner.run('second');
      await pumpEventQueue2();
      expect(writes, ['first\r']);

      runner.feedResponseLine('one');
      runner.feedPromptSeen();
      await pumpEventQueue2();
      expect(writes, ['first\r', 'second\r']);

      runner.feedResponseLine('two');
      runner.feedPromptSeen();
      final r1 = await f1;
      final r2 = await f2;
      expect(r1.lines, ['one']);
      expect(r2.lines, ['two']);
    });

    test('user lane preempts poll lane at dequeue', () async {
      final inflight = runner.run('inflight');
      final poll = runner.run('pollcmd', lane: CommandLane.poll);
      final user = runner.run('usercmd');
      await pumpEventQueue2();
      expect(writes, ['inflight\r']);

      runner.feedPromptSeen(); // completes inflight → user must go next
      await pumpEventQueue2();
      expect(writes, ['inflight\r', 'usercmd\r']);

      runner.feedPromptSeen();
      await pumpEventQueue2();
      expect(writes, ['inflight\r', 'usercmd\r', 'pollcmd\r']);

      runner.feedPromptSeen();
      await inflight;
      await user;
      await poll;
    });
  });

  group('timeout → resync', () {
    test('timeout fails the command, probe after 1 s silence, prompt '
        'releases the queue', () async {
      final errors = <Object>[];
      final f1 = runner.run('slow');
      unawaited(f1.then<void>((_) {}, onError: errors.add));
      final results = <CommandResult>[];
      unawaited(runner.run('next').then<void>(results.add));
      await pumpEventQueue2();
      expect(writes, ['slow\r']);

      await clock.advance(const Duration(seconds: 3)); // timeout
      expect(errors, hasLength(1));
      expect(errors.single, isA<CommandError>());
      expect((errors.single as CommandError).abortReason, isNull);
      expect(writes, ['slow\r'], reason: 'queue held during resync');

      // A straggler line is swallowed, not an orphan, and restarts silence.
      runner.feedResponseLine('late straggler');
      expect(runner.orphanCount, 0);
      await clock.advance(const Duration(milliseconds: 900));
      expect(writes, ['slow\r'], reason: 'silence window was restarted');

      await clock.advance(const Duration(milliseconds: 1000));
      expect(writes, ['slow\r', '\r'], reason: 'bare-\\r probe after silence');

      runner.feedPromptSeen(); // probe answered → release queue
      await pumpEventQueue2();
      expect(writes, ['slow\r', '\r', 'next\r']);

      runner.feedResponseLine('next'); // echo
      runner.feedResponseLine('ok');
      runner.feedPromptSeen();
      await pumpEventQueue2();
      expect(results.single.lines, ['ok']);
    });

    test(
      'PromptSeen during the swallow phase releases without a probe',
      () async {
        final errors = <Object>[];
        unawaited(runner.run('slow').then<void>((_) {}, onError: errors.add));
        unawaited(runner.run('next').then<void>((_) {}, onError: errors.add));
        await pumpEventQueue2();

        await clock.advance(const Duration(seconds: 3));
        runner.feedPromptSeen(); // genuine prompt → resynced, no probe needed
        await pumpEventQueue2();
        expect(writes, ['slow\r', 'next\r']);
        runner.feedPromptSeen();
        await pumpEventQueue2();
        expect(errors, hasLength(1)); // only the timed-out command failed
      },
    );

    test('unanswered probe is re-sent', () async {
      unawaited(runner.run('slow').then<void>((_) {}, onError: (_) {}));
      await pumpEventQueue2();
      await clock.advance(const Duration(seconds: 3)); // timeout
      await clock.advance(const Duration(seconds: 1)); // probe 1
      expect(writes, ['slow\r', '\r']);
      await clock.advance(const Duration(seconds: 3)); // probe retry
      expect(writes, ['slow\r', '\r', '\r']);
    });
  });

  group('abortAll', () {
    test('typed reason reaches in-flight and every queued waiter', () async {
      final errors = <Object>[];
      unawaited(runner.run('a').then<void>((_) {}, onError: errors.add));
      unawaited(runner.run('b').then<void>((_) {}, onError: errors.add));
      unawaited(
        runner
            .run('c', lane: CommandLane.poll)
            .then<void>((_) {}, onError: errors.add),
      );
      await pumpEventQueue2();

      runner.abortAll(CommandAbortReason.detach);
      await pumpEventQueue2();
      expect(errors, hasLength(3));
      for (final e in errors) {
        expect(e, isA<CommandError>());
        expect((e as CommandError).abortReason, CommandAbortReason.detach);
      }
    });

    test('runner works again after abortAll', () async {
      unawaited(runner.run('a').then<void>((_) {}, onError: (_) {}));
      await pumpEventQueue2();
      runner.abortAll(CommandAbortReason.reboot);

      final f = runner.run('fresh');
      await pumpEventQueue2();
      expect(writes, ['a\r', 'fresh\r']);
      runner.feedResponseLine('ok');
      runner.feedPromptSeen();
      expect((await f).lines, ['ok']);
    });

    test('abortAll clears an in-progress resync', () async {
      unawaited(runner.run('slow').then<void>((_) {}, onError: (_) {}));
      await pumpEventQueue2();
      await clock.advance(const Duration(seconds: 3)); // resync begins
      runner.abortAll(CommandAbortReason.reboot);
      expect(runner.isIdle, isTrue);

      // No probe fires later from the dead resync.
      await clock.advance(const Duration(seconds: 10));
      expect(writes, ['slow\r']);
    });
  });

  group('reboot special case', () {
    test('resolves immediately after the write, no prompt needed', () async {
      final result = await runner.run('reboot');
      expect(result.command, 'reboot');
      expect(result.lines, isEmpty);
      expect(writes, ['reboot\r']);
      expect(runner.isIdle, isTrue);

      // No timeout/resync was armed for it.
      await clock.advance(const Duration(seconds: 10));
      expect(writes, ['reboot\r']);
    });

    test('queue continues after reboot resolves', () async {
      final r = runner.run('reboot');
      final f = runner.run('after');
      await r;
      await pumpEventQueue2();
      expect(writes, ['reboot\r', 'after\r']);
      runner.feedPromptSeen();
      await f;
    });
  });

  group('orphans', () {
    test('line with nothing in flight is counted and surfaced', () async {
      final orphans = <String>[];
      runner.onOrphanLine = orphans.add;
      runner.feedResponseLine('unexpected prose');
      expect(runner.orphanCount, 1);
      expect(orphans, ['unexpected prose']);
    });

    test('idle prompt is ignored', () {
      runner.feedPromptSeen();
      expect(runner.orphanCount, 0);
      expect(runner.isIdle, isTrue);
    });
  });

  test('write failure fails that command and the queue moves on', () async {
    var failFirst = true;
    final failingRunner = CommandRunner(
      send: (wire) async {
        if (failFirst) {
          failFirst = false;
          throw StateError('port fell over');
        }
        writes.add(wire);
      },
      clock: clock,
    );
    final errors = <Object>[];
    unawaited(failingRunner.run('bad').then<void>((_) {}, onError: errors.add));
    final f2 = failingRunner.run('good');
    await pumpEventQueue2();
    expect(errors.single, isA<CommandError>());
    expect(writes, ['good\r']);
    failingRunner.feedPromptSeen();
    await f2;
  });
}
