import 'dart:io';

import 'package:cart_log/cart_log.dart';
import 'package:cart_log/sqlite.dart';
import 'package:test/test.dart';
import 'package:vehicle_bus/vehicle_bus.dart';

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
