import 'dart:io';

import 'package:cart_log/cart_log.dart';
import 'package:cart_log/sqlite.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';
import 'package:vehicle_bus/vehicle_bus.dart';

import 'fixtures/schema_v4.dart';

void main() {
  const source = (device: 'bms-A', pack: mainPack, simulated: false);
  final end = DateTime.utc(2026, 12, 14, 10, 20, 3, 0, 217);
  final start = end.subtract(const Duration(minutes: 20));
  final readAt = end.add(const Duration(seconds: 2));

  test('v2 upgrade preserves charge history and persists device evidence', () {
    final dir = Directory.systemTemp.createTempSync('cart_log_v2');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/log.sqlite';
    var store = SqliteLogStore.open(path);
    final session = store.insertSession(SessionRecord(
        type: SessionTypes.charge,
        sim: false,
        startedAt: start,
        startKnown: true,
        lastSeenAt: end,
        clockConfirmed: true));
    store.closeWithOutcome(
        session.copyWith(endedAt: end, endReason: EndReasons.complete), end,
        endSoc: 93);
    store.putMetrics(session.id!, {ChargeMetrics.socEnd: 93}, version: 2);
    store.close();
    final v2 = sqlite3.open(path);
    downgradeToV4(v2);
    // Remove all v3 objects to recreate the installed v2 schema.
    v2.execute('DROP TRIGGER unlink_charge_history');
    v2.execute('DROP TABLE history_cursors');
    v2.execute('DROP TABLE history_records');
    v2.execute('DROP TABLE history_gaps');
    v2.execute('DROP TABLE history_clock_checks');
    v2.userVersion = 2;
    v2.dispose();

    store = SqliteLogStore.open(path);
    final record = PastCharge(
        device: source.device,
        recordId: 'cycle-5',
        order: 5,
        outcome: 'complete',
        endedAt: end,
        time: HistoryTime.device,
        duration: end.difference(start),
        ampHours: 3.2,
        ah: HistoryAh.derived,
        startVolts: 48,
        endVolts: 49.1,
        reason: 'target met',
        raw: const {
          'samples': [1, 2, 3]
        });
    final batch = HistoryBatch(
        records: [record],
        coverage: HistoryCoverage.contiguous,
        nextCursor: '5',
        ignored: 2);
    // A local (device) time and a UTC (real) one, both kept as they are.
    final check = DeviceClockCheck(
        deviceAt: end.toLocal(),
        realAt: end,
        uncertainty: const Duration(seconds: 90),
        basis: 'elapsed');
    expect(store.addClockCheck(source, check), isTrue);
    expect(store.addClockCheck(source, check), isFalse, reason: 'a repeat');
    expect(store.applyHistoryBatch(source, null, batch, readAt), isTrue);
    const next = HistoryBatch(
        records: [],
        coverage: HistoryCoverage.gap,
        nextCursor: 'epoch-2',
        ignored: 4);
    expect(store.applyHistoryBatch(source, '5', next, readAt), isTrue);
    store.close();

    store = SqliteLogStore.open(path);
    addTearDown(store.close);
    expect(store.applyHistoryBatch(source, null, batch, readAt), isFalse);
    expect(store.historyCursor(source), 'epoch-2');
    final kept = store.clockChecks(source).single;
    expect(kept.deviceAt, check.deviceAt);
    expect(kept.deviceAt.isUtc, isFalse);
    expect(kept.realAt, end);
    expect(kept.realAt.isUtc, isTrue);
    expect(kept.uncertainty, check.uncertainty);
    expect(kept.basis, 'elapsed');
    expect(store.historyIgnored(source), 6);
    final gap = store.historyGaps().single;
    expect(gap.afterCursor, '5');
    expect(gap.afterRecordId, record.recordId);
    expect(gap.detectedAt, readAt);
    final row = store.historyRecords().single;
    expect(row.importedAt, readAt);
    expect(row.scope, source);
    expect(row.sessionId, session.id);
    expect(store.session(session.id!)?.clockConfirmed, isTrue);
    expect(row.disposition, HistoryDisposition.linked);
    expect(row.coverage, HistoryCoverage.contiguous);
    final r = row.charge;
    expect([
      r.device,
      r.recordId,
      r.order,
      r.outcome,
      r.endedAt,
      r.time,
      r.duration,
      r.ampHours,
      r.ah,
      r.startVolts,
      r.endVolts,
      r.reason,
      r.raw
    ], [
      record.device,
      record.recordId,
      record.order,
      record.outcome,
      end,
      record.time,
      record.duration,
      record.ampHours,
      record.ah,
      record.startVolts,
      record.endVolts,
      record.reason,
      record.raw
    ]);
    expect(store.session(session.id!)!.endSoc, 93);
    expect(store.metrics(session.id!), {ChargeMetrics.socEnd: 93});
    store.deleteSession(session.id!);
    final unlinked = store.historyRecords().single;
    expect(unlinked.disposition, HistoryDisposition.unresolved);
    expect(unlinked.sessionId, isNull);
    expect(unlinked.charge.raw, record.raw);
  });

  test('a mid-batch SQLite failure rolls back records, gap and checkpoint', () {
    final dir = Directory.systemTemp.createTempSync('cart_log_batch');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/log.sqlite';
    final store = SqliteLogStore.open(path);
    addTearDown(store.close);
    const baseline = HistoryBatch(
        records: [], nextCursor: '0', coverage: HistoryCoverage.baseline);
    store.applyHistoryBatch(source, null, baseline, readAt);
    final db = sqlite3.open(path);
    addTearDown(db.dispose);
    db.execute("""
      CREATE TRIGGER reject_second BEFORE INSERT ON history_records
      WHEN NEW.record_id = 'second'
      BEGIN SELECT RAISE(ABORT, 'induced write failure'); END""");
    final batch = HistoryBatch(records: [
      for (final id in ['first', 'second'])
        PastCharge(device: source.device, recordId: id, outcome: 'unknown')
    ], nextCursor: '2', coverage: HistoryCoverage.gap, ignored: 1);
    expect(() => store.applyHistoryBatch(source, '0', batch, readAt),
        throwsA(isA<SqliteException>()));
    expect(store.historyCursor(source), '0');
    expect(store.historyGaps(), isEmpty);
    expect(store.historyRecords(), isEmpty);
    expect(store.historyIgnored(source), 0);
    db.execute('DROP TRIGGER reject_second');
    expect(store.applyHistoryBatch(source, '0', batch, readAt), isTrue);
    expect(store.historyRecords(), hasLength(2));
    expect(store.historyGaps(), hasLength(1));
    expect(store.historyIgnored(source), 1);
  });

  test('v3 upgrade voids verdicts made without clock evidence', () {
    final dir = Directory.systemTemp.createTempSync('cart_log_v3');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/log.sqlite';
    var store = SqliteLogStore.open(path);
    final record = PastCharge(
        device: source.device,
        recordId: 'cycle-9',
        outcome: 'complete',
        endedAt: end,
        time: HistoryTime.device,
        duration: const Duration(minutes: 20));
    store.applyHistoryBatch(
        source,
        null,
        HistoryBatch(
            records: [record],
            coverage: HistoryCoverage.contiguous,
            nextCursor: '9'),
        readAt);
    store.close();
    // As v3 left it: a "missed" verdict, no clock evidence tables.
    final v3 = sqlite3.open(path);
    downgradeToV4(v3);
    v3.execute("UPDATE history_records SET disposition = 'missed'");
    v3.execute('DROP TABLE history_clock_checks');
    v3.userVersion = 3;
    v3.dispose();

    store = SqliteLogStore.open(path);
    addTearDown(store.close);
    // Immediately, offline: nothing claims a verdict without evidence.
    final row = store.historyRecords().single;
    expect(row.disposition, HistoryDisposition.unresolved);
    expect(row.sessionId, isNull);
    expect(row.charge.recordId, 'cycle-9');
    expect(store.historyCursor(source), '9');
    expect(store.clockChecks(source), isEmpty);
  });
}
