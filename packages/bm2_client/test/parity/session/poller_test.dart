// Parity fixture from BattleMesh 2.0 (BM2): battlemesh2/app/test/session/poller_test.dart
// at commit c63d0f1. Kept as close to the original as the port allows, so
// drift from BM2 shows up as a failing test here.
/// Poller suite (plan §3/§6: `peers` @10 s, poll lane, pausable).
library;

import 'package:bm2_client/session/command_runner.dart';
import 'package:bm2_client/session/poller.dart';
import 'package:test/test.dart';

import 'fake_clock.dart';

void main() {
  late FakeClock clock;
  late List<String> writes;
  late CommandRunner runner;
  late List<CommandResult> results;
  late Poller poller;

  setUp(() {
    clock = FakeClock();
    writes = [];
    runner = CommandRunner(send: (w) async => writes.add(w), clock: clock);
    results = [];
    poller = Poller(runner: runner, onPeersResult: results.add, clock: clock);
  });

  Future<void> answerPoll() async {
    await pumpEventQueue2();
    runner.feedResponseLine('{"peers":[]}');
    runner.feedPromptSeen();
    await pumpEventQueue2();
  }

  test('polls peers on the poll lane every 10 s', () async {
    poller.start();
    expect(writes, isEmpty);

    await clock.advance(const Duration(seconds: 10));
    expect(writes, ['peers\r']);
    await answerPoll();
    expect(results, hasLength(1));
    expect(results.single.lines, ['{"peers":[]}']);

    await clock.advance(const Duration(seconds: 10));
    expect(writes, ['peers\r', 'peers\r']);
    await answerPoll();
    expect(results, hasLength(2));
  });

  test('start is idempotent', () async {
    poller.start();
    poller.start();
    await clock.advance(const Duration(seconds: 10));
    expect(writes, ['peers\r']);
    poller.stop();
  });

  test('a user command preempts a queued poll at dequeue', () async {
    // Occupy the runner so the poll tick lands in the queue. Long timeout so
    // the blocker survives the 10 s advance to the poll tick.
    final blocker = runner.run('blocker', timeout: const Duration(seconds: 60));
    await pumpEventQueue2();

    poller.start();
    await clock.advance(const Duration(seconds: 10)); // poll queued
    final user = runner.run('usercmd');
    await pumpEventQueue2();
    expect(writes, ['blocker\r']);

    runner.feedPromptSeen(); // blocker done → user lane preempts
    await pumpEventQueue2();
    expect(writes, ['blocker\r', 'usercmd\r']);
    runner.feedPromptSeen();
    await pumpEventQueue2();
    expect(writes, ['blocker\r', 'usercmd\r', 'peers\r']);
    runner.feedPromptSeen();
    await blocker;
    await user;
    poller.stop();
  });

  test('does not stack polls while one is still unresolved', () async {
    // Keep the runner busy with a long user command; the first tick's poll
    // sits queued and unresolved, so later ticks must not enqueue more.
    final blocker = runner.run('blocker', timeout: const Duration(seconds: 60));
    await pumpEventQueue2();

    poller.start();
    await clock.advance(const Duration(seconds: 30)); // 3 ticks
    expect(writes, ['blocker\r'], reason: 'one poll queued, none written yet');

    runner.feedPromptSeen(); // blocker completes → the single queued poll runs
    await pumpEventQueue2();
    expect(writes, [
      'blocker\r',
      'peers\r',
    ], reason: 'three ticks yielded exactly one poll');
    await answerPoll();
    expect(results, hasLength(1));
    await blocker;
    poller.stop();
  });

  test('a failed poll releases the slot for the next tick', () async {
    poller.start();
    await clock.advance(const Duration(seconds: 10));
    expect(writes, ['peers\r']);

    runner.abortAll(CommandAbortReason.reboot); // poll fails typed
    await pumpEventQueue2();
    expect(results, isEmpty);

    await clock.advance(const Duration(seconds: 10));
    expect(writes, ['peers\r', 'peers\r']);
    poller.stop();
  });

  test('pause holds ticks; resume restores the cadence', () async {
    poller.start();
    poller.pause();
    await clock.advance(const Duration(seconds: 30));
    expect(writes, isEmpty);

    poller.resume();
    await clock.advance(const Duration(seconds: 10));
    expect(writes, ['peers\r']);
    poller.stop();
  });

  test('stop cancels future ticks', () async {
    poller.start();
    await clock.advance(const Duration(seconds: 10));
    expect(writes, ['peers\r']);
    await answerPoll();

    poller.stop();
    await clock.advance(const Duration(seconds: 60));
    expect(writes, ['peers\r']);
  });

  test(
    'unhandled poll timeout does not leak: timeout error is swallowed',
    () async {
      poller.start();
      await clock.advance(const Duration(seconds: 10)); // poll in flight
      // 3 s timeout → CommandError; the poller's catchError must absorb it.
      await clock.advance(const Duration(seconds: 3));
      await pumpEventQueue2();
      expect(results, isEmpty);
      poller.stop();
      // Silence the runner's pending resync probe timers.
      runner.abortAll(CommandAbortReason.shutdown);
    },
  );
}
