import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cart_log/cart_log.dart';
import 'package:cart_log/sqlite.dart';
import 'package:test/test.dart';
import 'package:vehicle_bus/vehicle_bus.dart';

DateTime at(int minutes) =>
    DateTime.utc(2026, 12, 14).add(Duration(minutes: minutes));

class FakeHistory implements ChargeHistorySource {
  FakeHistory(
      {this.device = 'charger', this.pack = mainPack, this.simulated = false});

  @override
  String? device;
  @override
  final String pack;
  @override
  final bool simulated;
  @override
  bool ready = true;
  @override
  int revision = 0;

  final cursors = <String?>[];
  final responses = <FutureOr<HistoryBatch> Function()>[];

  void reply(HistoryBatch batch) => responses.add(() => batch);

  @override
  Future<HistoryBatch> read(String? cursor, {int max = 50}) async {
    cursors.add(cursor);
    if (responses.isEmpty) throw StateError('unexpected read of $cursor');
    return responses.removeAt(0)();
  }
}

HistoryBatch page(
  String next,
  List<PastCharge> records, {
  HistoryCoverage coverage = HistoryCoverage.contiguous,
  bool more = false,
  int ignored = 0,
}) =>
    HistoryBatch(
        records: records,
        nextCursor: next,
        coverage: coverage,
        more: more,
        ignored: ignored);

PastCharge charge(String id,
        {String device = 'charger',
        int? end = 60,
        int order = 1,
        String outcome = 'complete'}) =>
    PastCharge(
      recordId: id,
      device: device,
      order: order,
      outcome: outcome,
      endedAt: end == null ? null : at(end),
      time: end == null ? HistoryTime.unknown : HistoryTime.device,
      duration: const Duration(minutes: 60),
      ampHours: 12,
      ah: HistoryAh.derived,
      startVolts: 49,
      endVolts: 57.6,
      reason: 'device termination',
      raw: const {
        'flags': 16,
        'words': [2, 7]
      },
    );

SessionRecord observed(LogStore store,
    {int start = 0,
    int? end = 60,
    String reason = EndReasons.complete,
    bool sim = false}) {
  final s = store.insertSession(SessionRecord(
    type: SessionTypes.charge,
    sim: sim,
    startedAt: at(start),
    startKnown: true,
    lastSeenAt: at(end ?? start + 30),
    endedAt: end == null ? null : at(end),
    endReason: end == null ? null : reason,
  ));
  store.putMetrics(s.id!, {ChargeMetrics.ahCharger: 11.9}, version: 2);
  return end != null && reason == EndReasons.complete
      ? store.closeWithOutcome(s, at(end), endSoc: 90)
      : s;
}

Future<void> reconnect(HistorySync sync, FakeHistory source, int minute) async {
  source.ready = false;
  await sync.tick(at(minute));
  source.ready = true;
  await sync.tick(at(minute + 1));
}

const primary = (device: 'charger', pack: mainPack, simulated: false);

void historyContract(String name, LogStore Function() make) {
  group(name, () {
    late LogStore store;
    late FakeHistory src;
    late HistorySync sync;
    setUp(() {
      store = make();
      src = FakeHistory();
      sync = HistorySync(store, [src]);
    });
    tearDown(() async {
      await sync.dispose();
      store.close();
    });

    test('empty baseline survives reconnect, and blips advance the cursor',
        () async {
      src.reply(page('empty', [], coverage: HistoryCoverage.baseline));
      await sync.tick(at(1));
      expect(store.historyCursor(primary), 'empty');
      src.reply(page('blips', [], ignored: 3));
      await reconnect(sync, src, 5);
      expect(store.historyCursor(primary), 'blips');
      expect(store.historyIgnored(primary), 3);
      expect(store.historyRecords(), isEmpty);

      src.reply(page('first', [charge('first')]));
      await reconnect(sync, src, 100);
      await sync.tick(at(200));
      expect(src.cursors, [null, 'empty', 'blips']);
      expect(
          store.historyRecords().single.disposition, HistoryDisposition.missed);
    });

    test('a changed revision reads the held record without reconnecting',
        () async {
      src.reply(page('held', [], coverage: HistoryCoverage.baseline));
      await sync.tick(at(1));
      await sync.tick(at(2));
      expect(src.cursors, [null]);

      src.revision = -1;
      src.reply(page('finished', [charge('finished')]));
      await sync.tick(at(65));
      await sync.tick(at(66));
      expect(src.cursors, [null, 'held']);
      expect(sync.records().single.charge.recordId, 'finished');
    });

    test('a revision observed during a read is still due after it finishes',
        () async {
      final first = Completer<HistoryBatch>();
      src.responses.add(() => first.future);
      final running = sync.tick(at(1));
      src.revision = 10;
      await sync.tick(at(2));
      src.revision = 0;
      await sync.tick(at(3));
      expect(src.cursors, [null], reason: 'only one read at a time');

      first.complete(page('held', [], coverage: HistoryCoverage.baseline));
      await running;
      src.reply(page('ended', [charge('ended')]));
      await sync.tick(at(65));
      await sync.tick(at(66));
      expect(src.cursors, [null, 'held']);
      expect(sync.records().single.charge.recordId, 'ended');
    });

    test('undated opaque IDs retain provider order across pages', () async {
      PastCharge opaque(String id) =>
          PastCharge(device: primary.device, recordId: id, outcome: 'unknown');
      src.reply(page('one', [opaque('z-last-name'), opaque('x')], more: true));
      src.reply(page('two', [opaque('a-first-name')]));
      await sync.tick(at(90));
      expect(sync.records().map((r) => r.charge.recordId),
          ['a-first-name', 'x', 'z-last-name']);
    });

    test('gap and duplicate page preserve raw evidence and count the gap once',
        () async {
      final initial = page('epoch1:last', [charge('old')]);
      src.reply(initial);
      await sync.tick(at(70));
      final reset = page('epoch2:1', [charge('new', end: 120)],
          coverage: HistoryCoverage.gap, ignored: 1);
      src.reply(reset);
      await reconnect(sync, src, 200);
      expect(store.applyHistoryBatch(primary, 'epoch1:last', reset, at(300)),
          isFalse);
      expect(store.historyCursor(primary), 'epoch2:1');
      expect(store.historyIgnored(primary), 1);
      final gap = store.historyGaps(scope: primary).single;
      expect(gap.afterCursor, 'epoch1:last');
      expect(gap.afterRecordId, 'old');
      expect(gap.detectedAt.isAtSameMomentAs(at(201)), isTrue);
      final records = store.historyRecords(scope: primary);
      expect(records.map((r) => r.charge.recordId), ['new', 'old']);
      final latest = records.first;
      expect(latest.coverage, HistoryCoverage.gap);
      expect(latest.importedAt.isAtSameMomentAs(at(201)), isTrue);
      expect(latest.charge.raw, charge('new').raw);
      expect(latest.charge.reason, 'device termination');
      expect(latest.charge.startVolts, 49);
      expect(latest.charge.endVolts, 57.6);
      expect(latest.charge.duration, const Duration(minutes: 60));
      expect(latest.charge.endedAt!.isAtSameMomentAs(at(120)), isTrue);
      expect(latest.charge.time, HistoryTime.device);
      expect(latest.charge.ah, HistoryAh.derived);
      expect(latest.charge.ampHours, 12);
      expect(latest.charge.outcome, 'complete');
      expect(latest.charge.order, 1);
    });

    test(
        'undated interleaving is unresolved; dated record links with independent evidence',
        () async {
      final live = observed(store);
      src.reply(page('three', [
        charge('undated1', end: null),
        charge('dated'),
        charge('undated2', end: null, order: 3),
      ]));
      await sync.tick(at(90));
      final rows = {
        for (final r in store.historyRecords()) r.charge.recordId: r
      };
      expect(rows['undated1']!.disposition, HistoryDisposition.unresolved);
      expect(rows['undated2']!.disposition, HistoryDisposition.unresolved);
      expect(rows['undated1']!.sessionId, isNull);
      expect(rows['undated2']!.sessionId, isNull);
      expect(rows['dated']!.sessionId, live.id);
      expect(rows['dated']!.disposition, HistoryDisposition.linked);
      expect(store.sessions(SessionTypes.charge, sim: false), hasLength(1));
    });

    test(
        'an open session waits for its close and its recorded metrics stay intact',
        () async {
      final open = observed(store, end: null);
      src.reply(page('one', [charge('one')]));
      await sync.tick(at(70));
      expect(store.historyRecords().single.disposition,
          HistoryDisposition.pending);
      store.updateSession(open.copyWith(
          endedAt: at(60), lastSeenAt: at(60), endReason: EndReasons.lost));
      src.ready = false;
      await sync.tick(at(90));
      final linked = store.historyRecords().single;
      expect(linked.disposition, HistoryDisposition.partial);
      expect(linked.sessionId, open.id);
      expect(linked.charge.ampHours, 12);
      expect(store.metrics(open.id!), {ChargeMetrics.ahCharger: 11.9});
      expect(store.session(open.id!)!.endReason, EndReasons.lost);
      store.deleteSession(open.id!);
      expect(store.historyRecords().single.sessionId, isNull);
    });

    test('a later page exposes a competing link within one device', () async {
      observed(store);
      src.reply(page('one', [charge('a')]));
      await sync.tick(at(90));
      expect(
          store.historyRecords().single.disposition, HistoryDisposition.linked);
      src.reply(page('two', [charge('b', end: 61, order: 2)]));
      await reconnect(sync, src, 100);
      expect(store.historyRecords(), hasLength(2));
      for (final r in store.historyRecords()) {
        expect(r.disposition, HistoryDisposition.unresolved);
        expect(r.sessionId, isNull);
      }
    });

    test('two equally supported live sessions are left unresolved', () async {
      observed(store);
      observed(store, start: 1, end: 61);
      src.reply(page('one', [charge('a')]));
      await sync.tick(at(90));
      final row = store.historyRecords().single;
      expect(row.disposition, HistoryDisposition.unresolved);
      expect(row.sessionId, isNull);
    });

    test(
        'delayed sync during driving preserves both outcomes, trip, SOC and live samples',
        () async {
      final trip = store.insertSession(SessionRecord(
          type: SessionTypes.trip,
          sim: false,
          startedAt: at(190),
          lastSeenAt: at(199)));
      store.putMetrics(trip.id!, {'distance_mi': 2.5}, version: 1);
      store.addSamples([
        SampleRow(Keys.ctrlOdometerKm, at(199), value: 302),
        SampleRow(Keys.batterySocPct, at(199), value: 82),
      ]);
      final before = store.counts();
      src.reply(page('1', [charge('first')], more: true));
      src.reply(page(
          '2', [charge('second', end: 180, order: 2, outcome: 'interrupted')]));
      await sync.tick(at(200));
      expect(src.cursors, [null, '1']);
      expect(store.historyRecords().map((r) => r.charge.outcome),
          ['interrupted', 'complete']);
      expect(store.counts(), before);
      final sampled = store.samples(
          [Keys.batterySocPct, Keys.ctrlOdometerKm, Keys.batteryChargeOutcome],
          at(0),
          at(201));
      expect(sampled[Keys.batterySocPct]!.single.value, 82);
      expect(sampled[Keys.ctrlOdometerKm]!.single.value, 302);
      expect(sampled[Keys.batteryChargeOutcome] ?? [], isEmpty);
      expect(store.metrics(trip.id!), {'distance_mi': 2.5});
      expect(store.session(trip.id!)!.isOpen, isTrue);
    });

    test(
        'records from two sources link independently without adding reported Ah to live totals',
        () async {
      await sync.dispose();
      final bms = FakeHistory(device: 'bms');
      sync = HistorySync(store, [src, bms]);
      final live = observed(store);
      src.reply(page('charger:1', [charge('cycle')]));
      bms.reply(page('bms:1', [charge('cycle', device: 'bms')]));
      await sync.tick(at(90));
      expect(store.historyRecords(), hasLength(2));
      expect(store.historyRecords().map((r) => r.sessionId),
          everyElement(live.id));
      expect(store.sessions(SessionTypes.charge, sim: false), hasLength(1));
      expect(store.metrics(live.id!), {ChargeMetrics.ahCharger: 11.9});
    });

    test(
        'identical device IDs in different packs or modes keep independent cursors and links',
        () async {
      await sync.dispose();
      final demo = FakeHistory(simulated: true);
      final other = FakeHistory(pack: 'replacement');
      sync = HistorySync(store, [src, demo, other]);
      final live = observed(store);
      for (final s in [src, demo, other]) {
        s.reply(page('${s.pack}-${s.simulated}', [charge('same')]));
      }
      for (var i = 0; i < 3; i++) {
        await sync.tick(at(90 + i));
      }
      expect(store.historyRecords(), hasLength(3));
      expect(store.historyRecords(simulated: true).single.sessionId, isNull);
      expect(store.historyRecords(scope: primary).single.sessionId, live.id);
      const replacement =
          (device: 'charger', pack: 'replacement', simulated: false);
      expect(store.historyRecords(scope: replacement).single.sessionId, isNull);
      expect(store.historyCursor(replacement), 'replacement-false');
      expect(store.historyCursor(primary), 'main-false');
    });

    test('bounded pagination continues at the next tick and notifies observers',
        () async {
      await sync.dispose();
      sync = HistorySync(store, [src], maxPagesPerTick: 1);
      final changed = sync.changes.first;
      src.reply(page('one', [charge('first')], more: true));
      src.reply(page('two', [charge('second', end: 121, order: 2)]));
      await sync.tick(at(180));
      await changed.timeout(const Duration(seconds: 2));
      expect(src.cursors, [null]);
      expect(sync.records(), hasLength(1));
      await sync.tick(at(181));
      expect(src.cursors, [null, 'one']);
      expect(sync.records(), hasLength(2));
    });

    test('a page that completes after disconnect cannot move its cursor',
        () async {
      final wait = Completer<HistoryBatch>();
      src.responses.add(() => wait.future);
      final started = sync.tick(at(70));
      await Future<void>.delayed(Duration.zero);
      src.ready = false;
      await sync.tick(at(71));
      wait.complete(page('stale', [charge('stale')]));
      await started;
      expect(store.historyCursor(primary), isNull);
      expect(store.historyRecords(), isEmpty);
      src.ready = true;
      src.reply(page('current', [charge('current')]));
      await sync.tick(at(72));
      expect(src.cursors, [null, null]);
      expect(store.historyRecords().single.charge.recordId, 'current');
    });

    test('unknown identity, overlap and retry backoff do not duplicate reads',
        () async {
      src.device = null;
      await sync.tick(at(0));
      expect(src.cursors, isEmpty);
      src.device = primary.device;
      final waiting = Completer<HistoryBatch>();
      src.responses.add(() => waiting.future);
      final first = sync.tick(at(1));
      await Future<void>.delayed(Duration.zero);
      expect(src.cursors, [null]);
      final second = sync.tick(at(1));
      waiting.completeError(TimeoutException('radio'));
      await Future.wait([first, second]);
      expect(store.historyCursor(primary), isNull);
      src.reply(page('retry', [charge('one')]));
      await sync.tick(at(1));
      expect(src.cursors, [null]);
      await sync.tick(at(90));
      expect(src.cursors, [null, null]);
      expect(store.historyRecords().single.charge.recordId, 'one');
    });
  });
}

void main() {
  historyContract('memory', MemoryLogStore.new);
  historyContract('SQLite', SqliteLogStore.memory);

  test('the memory fallback rejects a broken raw payload atomically', () {
    final store = MemoryLogStore();
    final raw = {'notJson': Object()};
    final bad = PastCharge(
        device: primary.device, recordId: 'bad', outcome: 'unknown', raw: raw);
    final batch = page('next', [charge('good'), bad],
        coverage: HistoryCoverage.gap, ignored: 5);
    expect(() => store.applyHistoryBatch(primary, null, batch, at(90)),
        throwsA(isA<JsonUnsupportedObjectError>()));
    expect(store.historyRecords(), isEmpty);
    expect(store.historyGaps(), isEmpty);
    expect(store.historyIgnored(primary), 0);
    expect(store.historyCursor(primary), isNull);
    final corrected = page('next', [charge('good'), charge('fixed')],
        coverage: HistoryCoverage.gap, ignored: 5);
    expect(store.applyHistoryBatch(primary, null, corrected, at(91)), isTrue);
    expect(store.historyRecords(), hasLength(2));
    expect(store.historyGaps(), hasLength(1));
    expect(store.historyCursor(primary), 'next');
  });

  test(
      'timeout after a committed page resumes at that page across process restart',
      () async {
    final dir = Directory.systemTemp.createTempSync('history-restart');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/log.sqlite';
    var store = SqliteLogStore.open(path);
    var source = FakeHistory();
    var sync = HistorySync(store, [source]);
    source.reply(page('page1', [charge('first')], more: true));
    source.responses.add(() => throw TimeoutException('disconnect'));
    await sync.tick(at(90));
    expect(store.historyCursor(primary), 'page1');
    expect(store.historyRecords(), hasLength(1));
    await sync.dispose();
    store.close();

    store = SqliteLogStore.open(path);
    source = FakeHistory();
    sync = HistorySync(store, [source]);
    addTearDown(() async {
      await sync.dispose();
      store.close();
    });
    source.reply(page('page2', [charge('second', end: 150, order: 2)]));
    await sync.tick(at(200));
    expect(source.cursors, ['page1']);
    expect(store.historyRecords().map((r) => r.charge.recordId),
        ['second', 'first']);
  });
}
