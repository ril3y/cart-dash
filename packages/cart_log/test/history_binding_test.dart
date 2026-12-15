import 'dart:async';
import 'dart:io';

import 'package:cart_log/cart_log.dart';
import 'package:cart_log/sqlite.dart';
import 'package:test/test.dart';
import 'package:vehicle_bus/vehicle_bus.dart';

import 'history_sync_test.dart'
    show
        FakeHistory,
        at,
        charge,
        checkedClock,
        observed,
        page,
        primary,
        rightClock;

class _BufferedSource extends FakeHistory implements CutoverHistorySource {
  final baselines = <FutureOr<HistoryBaseline> Function()>[];

  @override
  Future<HistoryBaseline> baselineAfterCutover() async =>
      baselines.removeAt(0)();
}

void main() {
  late Directory dir;
  late SqliteLogStore store;
  late String path;

  void commit(SetupCommitKind kind,
      {SetupEffect effect = const SetupEffect(), int? minute}) {
    final rev = store.committedSetup()?.rev ?? 0;
    store.commitSetup(
        SetupRequest(
            opId: 'op-$rev',
            kind: kind,
            baseRev: rev,
            setup: {'revision': rev},
            wallAt: minute == null ? null : at(minute),
            wallTrusted: minute != null),
        (kind, committed, candidate) => effect);
  }

  HistoryScope active() => (
        device: primary.device,
        pack: store.currentPack().historyKey,
        simulated: false
      );

  setUp(() {
    dir = Directory.systemTemp.createTempSync('history_binding');
    path = '${dir.path}/cart.db';
    store = SqliteLogStore.open(path);
    commit(SetupCommitKind.initialize);
  });
  tearDown(() {
    store.close();
    dir.deleteSync(recursive: true);
  });

  for (final kind in [SetupCommitKind.replacePack, SetupCommitKind.edit]) {
    test('${kind.name} finalizes the old history and fences the retired scope',
        () {
      checkedClock(store, primary);
      store.applyHistoryBatch(
          primary, null, page('one', [charge('cycle')]), at(61));
      expect(
          store.historyRecords().single.disposition, HistoryDisposition.missed);
      final old = observed(store);
      // The old reader never got another tick to recognize the recorded session.
      commit(kind, effect: const SetupEffect(rebinds: true));
      expect(store.historyRecords().single.sessionId, old.id);
      final next = active();
      expect(next.pack, isNot(primary.pack));
      // Two physically distinct cycles with identical observed wall times.
      final newer = observed(store);
      store.applyHistoryBatch(next, null,
          page('head', [], coverage: HistoryCoverage.baseline), at(65));
      checkedClock(store, next);
      store.applyHistoryBatch(
          next, 'head', page('next', [charge('cycle')]), at(125));
      expect(store.historyRecords(scope: next).single.sessionId, newer.id);
      expect(store.historyRecords(scope: primary).single.sessionId, old.id);
      final retired = throwsA(isA<RetiredHistoryBinding>());
      expect(() => store.reconcileHistory(primary), retired);
      expect(() => store.addClockCheck(primary, rightClock.first), retired);
      expect(
          () => store.applyHistoryBatch(
              primary, 'one', page('late', []), at(126)),
          retired);
      expect(store.historyCursor(primary), 'one');
      expect(() => store.maintenanceLease(next), throwsStateError);
      final repair = store.maintenanceLease(primary);
      expect(repair.reconcile(), isFalse);
      store.lease();
      expect(repair.reconcile, throwsA(isA<StaleLease>()));
    });
  }

  test(
      'a trusted retirement seals the old range, including for a maintenance repair',
      () {
    checkedClock(store, primary);
    store.applyHistoryBatch(primary, null,
        page('one', [charge('before'), charge('after', end: 300)]), at(310));
    expect(store.historyRecords().map((r) => r.disposition),
        everyElement(HistoryDisposition.missed));
    commit(SetupCommitKind.replacePack, minute: 180);
    final old = {
      for (final r in store.historyRecords()) r.charge.recordId: r.disposition
    };
    expect(old['before'], HistoryDisposition.missed);
    expect(old['after'], HistoryDisposition.unresolved);
    // A later planner repair still uses the archived binding's sessions.
    expect(store.maintenanceLease(primary).reconcile(), isFalse);
  });

  test('a retained device date outside this binding stays unresolved', () {
    commit(SetupCommitKind.replacePack, minute: 180);
    final next = active();
    checkedClock(store, next);
    observed(store);
    store.applyHistoryBatch(next, null,
        page('head', [], coverage: HistoryCoverage.baseline), at(181));
    store.applyHistoryBatch(next, 'head',
        page('next', [charge('before'), charge('inside', end: 300)]), at(310));
    final rows = {for (final r in store.historyRecords()) r.charge.recordId: r};
    expect(rows['before']!.disposition, HistoryDisposition.unresolved);
    expect(rows['before']!.sessionId, isNull);
    expect(rows['inside']!.disposition, HistoryDisposition.missed);
  });

  test('after calibration and restart the prior session still owns its replay',
      () {
    final old = observed(store);
    commit(SetupCommitKind.edit, effect: const SetupEffect(recalibrates: true));
    store.close();
    store = SqliteLogStore.open(path);
    final replay = observed(store);
    expect(replay.endReason, EndReasons.stopped);
    expect(store.epochOfSession(old.id!).owner, store.currentPack().owner);
    expect(store.historySessions(primary).map((s) => s.id),
        containsAll([old.id, replay.id]));
  });

  test(
      'a new binding waits for a still-current stable baseline, including after restart',
      () async {
    commit(SetupCommitKind.replacePack);
    final s = _BufferedSource();
    final sync = HistorySync(LeasedLogStore(store), [s]);
    final next = active();
    final baseline = page('through-14', [], coverage: HistoryCoverage.baseline);
    s.baselines.addAll([
      () => (batch: baseline, stillCurrent: () => false),
      () => (batch: page('bad', [charge('old')]), stillCurrent: () => true),
      () => (batch: baseline, stillCurrent: () => true),
    ]);
    await sync.tick(at(10));
    expect(store.historyCursor(next), isNull);
    await sync.tick(at(11));
    expect(store.historyCursor(next), isNull);
    await sync.tick(at(12));
    expect(store.historyCursor(next), 'through-14');
    expect(s.cursors, isEmpty);
    expect(store.historyRecords(), isEmpty);
    await sync.dispose();
    store.close();
    store = SqliteLogStore.open(path);
    final resumed = HistorySync(LeasedLogStore(store), [s]);
    addTearDown(resumed.dispose);
    s.reply(page('through-15', [charge('cycle15')]));
    await resumed.tick(at(13));
    expect(s.cursors, ['through-14']);
    expect(store.historyRecords(scope: next).single.charge.recordId, 'cycle15');
    expect(store.historyCursor(primary), isNull);
  });

  test(
      'without the baseline capability, a replacement stays recorded and its history unread',
      () async {
    commit(SetupCommitKind.replacePack);
    final src = FakeHistory()..reply(page('stale', [charge('stale')]));
    final sync = HistorySync(LeasedLogStore(store), [src]);
    addTearDown(sync.dispose);
    await sync.tick(at(5));
    expect(src.cursors, isEmpty);
    expect(store.historyCursor(active()), isNull);
    expect(store.currentPack().install, 2);
    expect(sync.status(active())?.failed, isTrue);
  });

  test(
      'an in-flight reader retires after a cutover and cannot add clock evidence or a cursor',
      () async {
    final lease = LeasedLogStore(store);
    final src = FakeHistory();
    final sync = HistorySync(lease, [src]);
    addTearDown(sync.dispose);
    final done = Completer<HistoryBatch>();
    src.responses.add(() => done.future);
    final pending = sync.tick(at(60));
    expect(src.cursors, [null]);
    commit(SetupCommitKind.replacePack);
    done.complete(HistoryBatch(
        records: [charge('stale')],
        nextCursor: 'late',
        coverage: HistoryCoverage.contiguous,
        clockCheck: rightClock.first));
    await pending;
    expect(sync.retired, isTrue);
    expect(store.historyRecords(), isEmpty);
    expect(store.clockChecks(primary), isEmpty);
    expect(store.historyCursor(primary), isNull);
    final idle = HistorySync(LeasedLogStore(store), [src]);
    addTearDown(idle.dispose);
    store.lease();
    await idle.tick(at(61));
    expect(idle.retired, isTrue);
    expect(src.cursors, [null]);
  });
}
