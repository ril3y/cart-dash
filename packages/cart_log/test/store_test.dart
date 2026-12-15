import 'dart:io';

import 'package:cart_log/cart_log.dart';
import 'package:cart_log/sqlite.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';
import 'package:vehicle_bus/vehicle_bus.dart';

import 'fixtures/schema_v4.dart';

final t0 = DateTime(2026, 10, 26, 20);
DateTime at(int s) => t0.add(Duration(seconds: s));

void contract(String name, LogStore Function() make) {
  group(name, () {
    late LogStore store;
    setUp(() => store = make());
    tearDown(() => store.close());

    test('samples round-trip by key and time range, oldest first', () {
      store.registerSignal(Keys.chargerVolts, unit: 'V');
      store.addSamples([
        SampleRow(Keys.chargerVolts, at(10), value: 51.5),
        SampleRow(Keys.chargerVolts, at(0), value: 50.0),
        SampleRow(Keys.chargerStage, at(0), text: 'bulk'),
        SampleRow(Keys.chargerAmps, at(5), value: 18),
        SampleRow(Keys.chargerVolts, at(100), value: 58),
      ]);
      final s = store.samples(
          [Keys.chargerVolts, Keys.chargerStage, Keys.packVoltage],
          at(0),
          at(50));
      expect([for (final p in s[Keys.chargerVolts]!) (p.at, p.value)],
          [(at(0), 50.0), (at(10), 51.5)]);
      expect(s[Keys.chargerStage]!.single.text, 'bulk');
      expect(s[Keys.packVoltage], isEmpty);
      expect(s.containsKey(Keys.chargerAmps), isFalse);
    });

    test(
        'a terminal observation belongs to exactly one session per source mode',
        () {
      SessionRecord close(bool sim) {
        final session = store.insertSession(SessionRecord(
            type: SessionTypes.charge,
            sim: sim,
            startedAt: at(0),
            lastSeenAt: at(20)));
        return store.closeWithOutcome(
            session.copyWith(endedAt: at(20), endReason: EndReasons.complete),
            at(20));
      }

      expect(close(false).endReason, EndReasons.complete);
      final duplicate = close(false);
      expect(store.session(duplicate.id!)!.endReason, EndReasons.stopped);
      expect(close(true).endReason, EndReasons.complete);
    });

    test('sessions: insert, update, open/latest/list, metrics', () {
      final a = store.insertSession(SessionRecord(
          type: SessionTypes.charge,
          sim: false,
          source: 'charger.live',
          startedAt: at(0),
          lastSeenAt: at(0),
          startKnown: true,
          startSoc: 35));
      expect(a.id, isNotNull);
      final b = store.insertSession(SessionRecord(
          type: SessionTypes.charge,
          sim: true,
          startedAt: at(10),
          lastSeenAt: at(10)));
      expect(store.openSession(SessionTypes.charge, sim: false)!.id, a.id);
      expect(store.openSession(SessionTypes.charge, sim: true)!.id, b.id);

      final closed = a.copyWith(
          lastSeenAt: at(3600), endedAt: at(3600), endReason: 'complete');
      store.updateSession(closed);
      expect(store.openSession(SessionTypes.charge, sim: false), isNull);
      final back = store.session(a.id!)!;
      expect(back.startedAt, at(0));
      expect(back.endedAt, at(3600));
      expect(back.endReason, 'complete');
      expect(back.startKnown, isTrue);
      expect(back.startSoc, 35);
      expect(back.source, 'charger.live');
      expect(back.sim, isFalse);

      final c = store.insertSession(SessionRecord(
          type: SessionTypes.charge,
          sim: false,
          startedAt: at(7200),
          lastSeenAt: at(7200)));
      expect(store.latestSession(SessionTypes.charge, sim: false)!.id, c.id);
      expect([
        for (final s in store.sessions(SessionTypes.charge, sim: false)) s.id
      ], [
        c.id,
        a.id
      ]);

      store.putMetrics(a.id!, {'ah_charger': 81.5, 'wh_in': 4300}, version: 1);
      store.putMetrics(a.id!, {'ah_charger': 82}, version: 1);
      expect(store.metrics(a.id!), {'ah_charger': 82});
      expect(store.counts().sessions, 3);
    });
  });
}

void main() {
  contract('MemoryLogStore', MemoryLogStore.new);
  contract('SqliteLogStore (memory)', SqliteLogStore.memory);

  test(
      'a v1 database preserves charge history and remembers outcome claims after restart',
      () {
    final dir = Directory.systemTemp.createTempSync('cart_log_upgrade');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/log.db';
    var store = SqliteLogStore.open(path);
    final original = store.insertSession(SessionRecord(
        type: SessionTypes.charge,
        sim: false,
        startedAt: at(0),
        lastSeenAt: at(20)));
    store.close();
    final v1 = sqlite3.open(path);
    downgradeToV4(v1);
    v1.execute('DROP TRIGGER unlink_charge_history');
    for (final table in [
      'history_gaps',
      'history_records',
      'history_cursors'
    ]) {
      v1.execute('DROP TABLE $table');
    }
    v1.execute('DROP TABLE charge_outcomes');
    // A v1 sessions table had neither column.
    v1.execute('ALTER TABLE sessions DROP COLUMN outcome_us');
    v1.execute('ALTER TABLE sessions DROP COLUMN end_soc');
    v1.userVersion = 1;
    v1.dispose();
    store = SqliteLogStore.open(path);
    final open = store.openSession(SessionTypes.charge, sim: false)!;
    expect(open.id, original.id);
    store.closeWithOutcome(
        open.copyWith(endedAt: at(20), endReason: EndReasons.complete),
        at(20).add(const Duration(microseconds: 417)),
        endSoc: 93);
    store.close();
    store = SqliteLogStore.open(path);
    final next = store.insertSession(SessionRecord(
        type: SessionTypes.charge,
        sim: false,
        startedAt: at(20),
        lastSeenAt: at(25)));
    final result = store.closeWithOutcome(
        next.copyWith(endedAt: at(25), endReason: EndReasons.complete),
        at(20).add(const Duration(microseconds: 417)));
    expect(result.endReason, EndReasons.stopped);
    expect(result.endSoc, isNull, reason: 'a replay owns no outcome');
    final owner = store.session(original.id!)!;
    expect(owner.endReason, EndReasons.complete);
    expect(owner.outcomeAt, at(20).add(const Duration(microseconds: 417)));
    expect(owner.endSoc, 93, reason: 'kept with the outcome, across reopen');
    store.close();
  });

  test('SqliteLogStore keeps data across reopen (file)', () {
    final dir = Directory.systemTemp.createTempSync('cart_log');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/log.db';
    var s = SqliteLogStore.open(path);
    final r = s.insertSession(SessionRecord(
        type: SessionTypes.charge,
        sim: false,
        startedAt: at(0),
        lastSeenAt: at(5)));
    s.addSamples([SampleRow(Keys.chargerAmps, at(5), value: 17.5)]);
    s.close();
    s = SqliteLogStore.open(path);
    expect(s.openSession(SessionTypes.charge, sim: false)!.id, r.id);
    expect(
        s
            .samples([Keys.chargerAmps], at(0), at(10))[Keys.chargerAmps]!
            .single
            .value,
        17.5);
    expect(s.counts(), (samples: 1, sessions: 1, signals: 1));
    s.close();
  });
}
