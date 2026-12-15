import 'dart:async';

import 'package:cart_log/cart_log.dart';
import 'package:test/test.dart';
import 'package:vehicle_bus/vehicle_bus.dart';

import 'history_sync_test.dart' show FakeHistory, at, charge, page, primary;

void main() {
  late MemoryLogStore store;
  late LeasedLogStore lease;
  late FakeHistory device;
  late HistorySync sync;

  final now = at(120);
  setUp(() {
    store = MemoryLogStore();
    lease = LeasedLogStore(store);
    device = FakeHistory();
    sync = HistorySync(lease, [device], maxPagesPerTick: 1);
  });
  tearDown(() async {
    await sync.dispose();
    store.close();
  });

  test(
      'manual pull forces a fresh read, reaches the last page and shares an in-flight read',
      () async {
    device.reply(page('before', []));
    await sync.tick(now);
    final first = Completer<HistoryBatch>();
    device.responses.add(() => first.future);
    final a = sync.syncNow(() => now);
    final b = sync.syncNow(() => now);
    await sync.tick(now);
    expect(device.cursors, [null, 'before']);
    device.reply(page('end', [charge('last')]));
    first.complete(page('middle', [charge('first')], more: true));
    expect(await a, HistoryPullResult.synced);
    expect(await b, HistoryPullResult.synced);
    expect(device.cursors, [null, 'before', 'middle']);
    expect(store.historyCursor(primary), 'end');
    expect(store.historyRecords(), hasLength(2));
  });

  test(
      'a gap on a middle page is reported after the rest of the cursor is drained',
      () async {
    device.reply(page('gap', [charge('after-gap')],
        coverage: HistoryCoverage.gap, more: true));
    device.reply(page('head', []));
    expect(await sync.syncNow(() => now), HistoryPullResult.syncedWithGap);
    expect(store.historyCursor(primary), 'head');
    expect(sync.gaps(), hasLength(1));
  });

  test('a cached success never hides a failed fresh read', () async {
    device.reply(page('before', []));
    await sync.tick(now);
    device.responses.add(() => throw StateError('device read failed'));
    expect(await sync.syncNow(() => now), HistoryPullResult.failed);
    expect(device.cursors, [null, 'before']);
    expect(store.historyCursor(primary), 'before');
  });

  test(
      'a missing connection times out, and a hung manual page cannot advance the cursor after its deadline',
      () async {
    const timeout = Duration(milliseconds: 15);
    device.ready = false;
    expect(await sync.syncNow(() => now, timeout: timeout),
        HistoryPullResult.timedOut);
    expect(device.cursors, isEmpty);
    device.ready = true;
    final latePage = Completer<HistoryBatch>();
    device.responses.add(() => latePage.future);
    expect(await sync.syncNow(() => now, timeout: timeout),
        HistoryPullResult.timedOut);
    latePage.complete(page('late', [charge('late')], more: true));
    await Future<void>.delayed(Duration.zero);
    expect(store.historyCursor(primary), isNull);
    expect(device.cursors, [null]);
  });

  test('a revision change while joining a timer read requires another page',
      () async {
    final head = Completer<HistoryBatch>();
    device.responses.add(() => head.future);
    final tick = sync.tick(now);
    final pull = sync.syncNow(() => now);
    device.revision++;
    device.reply(page('new', [charge('other')]));
    head.complete(page('old', []));
    await tick;
    expect(await pull, HistoryPullResult.synced);
    expect(device.cursors, [null, 'old']);
    expect(store.historyCursor(primary), 'new');
  });

  test(
      'cutover retires an outstanding pull, and an already stale reader never touches the source',
      () async {
    final latePage = Completer<HistoryBatch>();
    device.responses.add(() => latePage.future);
    final pull = sync.syncNow(() => now);
    store.lease();
    latePage.complete(page('late', [charge('late')]));
    expect(await pull, HistoryPullResult.retired);
    expect(store.historyCursor(primary), isNull);
    expect(await sync.syncNow(() => now), HistoryPullResult.retired);
    expect(device.cursors, [null]);
  });

  test(
      'replacing the device mid-read does not report a completed pull from its successor',
      () async {
    final latePage = Completer<HistoryBatch>();
    device.responses.add(() => latePage.future);
    final pull = sync.syncNow(() => now);
    device.device = 'other';
    latePage.complete(page('late', []));
    expect(await pull, HistoryPullResult.failed);
    expect(store.historyCursor(primary), isNull);
  });
}
