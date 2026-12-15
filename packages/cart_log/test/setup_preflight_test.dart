import 'dart:io';

import 'package:cart_log/cart_log.dart';
import 'package:cart_log/sqlite.dart';
import 'package:test/test.dart';

void main() {
  test(
      'preflight identifies a durable replay before checking the current revision',
      () {
    final dir = Directory.systemTemp.createTempSync('setup_preflight');
    final path = '${dir.path}/cart.db';
    var store = SqliteLogStore.open(path);
    addTearDown(() {
      store.close();
      dir.deleteSync(recursive: true);
    });
    const initial = SetupRequest(
        opId: 'initial',
        kind: SetupCommitKind.initialize,
        baseRev: 0,
        setup: {});
    SetupEffect classify(SetupCommitKind k, Map<String, Object?>? a,
            Map<String, Object?> b) =>
        const SetupEffect(changes: ['changed']);
    store.commitSetup(initial, classify);
    const first = SetupRequest(
        opId: 'one',
        kind: SetupCommitKind.edit,
        baseRev: 1,
        setup: {'b': 1, 'a': 2},
        calibration: {'soc': 3});
    final written = store.commitSetup(first, classify);
    const second = SetupRequest(
        opId: 'two', kind: SetupCommitKind.edit, baseRev: 2, setup: {});
    store.commitSetup(second, classify);
    store.close();
    store = SqliteLogStore.open(path);
    final writer = LeasedLogStore(store);
    // Order of JSON keys and the clock by which the second delivery arrived
    // do not change operation identity.
    final replay = writer.preflightSetup(SetupRequest(
        opId: 'one',
        kind: SetupCommitKind.edit,
        baseRev: 1,
        setup: const {'a': 2, 'b': 1},
        calibration: const {'soc': 3},
        wallAt: DateTime.utc(2027)))!;
    expect(replay.replayed, isTrue);
    expect((replay.rev, replay.epochSeq, replay.projection),
        (written.rev, written.epochSeq, written.projection));
    expect(replay.changes, written.changes);
    for (final changed in [
      const SetupRequest(
          opId: 'one',
          kind: SetupCommitKind.replacePack,
          baseRev: 1,
          setup: {'a': 2, 'b': 1},
          calibration: {'soc': 3}),
      const SetupRequest(
          opId: 'one',
          kind: SetupCommitKind.edit,
          baseRev: 1,
          setup: {'a': 3, 'b': 1},
          calibration: {'soc': 3}),
      const SetupRequest(
          opId: 'one',
          kind: SetupCommitKind.edit,
          baseRev: 1,
          setup: {'a': 2, 'b': 1},
          calibration: {'soc': 4}),
    ]) {
      expect(() => store.preflightSetup(changed), throwsA(isA<OpIdReused>()));
    }
    expect(
        () => store.preflightSetup(const SetupRequest(
            opId: 'new', kind: SetupCommitKind.edit, baseRev: 1, setup: {})),
        throwsA(isA<SetupConflict>()));
    expect(
        store.preflightSetup(const SetupRequest(
            opId: 'new', kind: SetupCommitKind.edit, baseRev: 3, setup: {})),
        isNull);
    expect(store.committedSetup()!.rev, 3);
    writer.putCartState({'alive': 'yes'}); // checking never took another lease
  });
}
