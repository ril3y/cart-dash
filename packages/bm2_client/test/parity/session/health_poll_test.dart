// Parity fixture from BattleMesh 2.0 (BM2): battlemesh2/app/test/session/health_poll_test.dart
// at commit c63d0f1. Kept as close to the original as the port allows, so
// drift from BM2 shows up as a failing test here.
/// HealthPoll (design spec D64/D65): the Node Health command set, run
/// sequentially — one command awaited at a time so the one-in-flight law and
/// user-lane preemption are untouched; a failed command is absent, never a
/// blank section.
library;

import 'package:bm2_client/session/command_runner.dart';
import 'package:bm2_client/session/poller.dart';
import 'package:test/test.dart';

void main() {
  test('runs the D64 command set in order, sequentially', () async {
    final ran = <String>[];
    var inFlight = 0;
    var maxInFlight = 0;
    final sections = await HealthPoll.fetch((cmd) async {
      inFlight++;
      if (inFlight > maxInFlight) maxInFlight = inFlight;
      ran.add(cmd);
      await Future<void>.delayed(Duration.zero);
      inFlight--;
      return CommandResult(cmd, ['{"cmd":"$cmd"}']);
    });
    expect(ran, HealthPoll.commands);
    expect(ran, ['status', 'power', 'radio', 'dm status', 'signals']);
    expect(maxInFlight, 1, reason: 'sequential — never stacks (plan §5.3)');
    expect(sections.keys, containsAll(HealthPoll.commands));
    expect(sections['power'], ['{"cmd":"power"}']);
  });

  test('a failing command is ABSENT (stale section kept, D66) '
      'and the rest still run', () async {
    final ran = <String>[];
    final sections = await HealthPoll.fetch((cmd) async {
      ran.add(cmd);
      if (cmd == 'radio') {
        throw const CommandError('timeout: no prompt for "radio"');
      }
      return CommandResult(cmd, ['{}']);
    });
    expect(
      ran,
      HealthPoll.commands,
      reason: 'one timeout must not abort the rest of the set',
    );
    expect(sections.containsKey('radio'), isFalse);
    expect(sections.containsKey('signals'), isTrue);
  });

  test('every command failing yields an empty map (footer keeps its old '
      'timestamp)', () async {
    final sections = await HealthPoll.fetch(
      (cmd) async => throw const CommandError('aborted: detach'),
    );
    expect(sections, isEmpty);
  });
}
