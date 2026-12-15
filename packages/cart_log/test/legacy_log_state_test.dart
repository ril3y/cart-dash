import 'dart:convert';
import 'dart:io';

import 'package:cart_log/cart_log.dart';
import 'package:cart_log/sqlite.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import 'fixtures/schema_v4.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('state-adoption'));
  tearDown(() => dir.deleteSync(recursive: true));

  const snapshot = LegacyLogState(
    pack: {
      'estimate': '{"v":2,"at":"2026-12-15","soc":70}',
      'chargeBaseline': '{"chargerAh":23,"chargeAhSource":"test"}',
      'sinceCharge': '{"base":{"km":32},"startedAt":"2026-12-15"}',
      'whPerMile': '81',
      'learnedMiles': '23',
      'watering': '[{"at":"2026-12-15"}]',
    },
    cart: {
      'total': '{"km":220,"movingSeconds":30,"whOut":10}',
      'drive': '{"base":{"km":19},"startedAt":"2026-12-15"}',
    },
    odometerKm: 220,
  );

  void makeV4() {
    final file = '${dir.path}/$legacyLogFile';
    SqliteLogStore.open(file).close();
    final db = sqlite3.open(file);
    try {
      downgradeToV4(db);
    } finally {
      db.dispose();
    }
  }

  String? adoptionDecision() {
    final db = sqlite3.open('${dir.path}/$cartLogFile');
    try {
      return db
          .select("SELECT value FROM meta WHERE key='legacy_adoption'")
          .firstOrNull?['value'] as String?;
    } finally {
      db.dispose();
    }
  }

  test(
      'v4 preferences belong to the first generation, even before setup is initialized',
      () {
    makeV4();
    var reads = 0;
    final opened = openCartLog(dir.path, readLegacy: () {
      reads++;
      return snapshot;
    });
    final store = opened.store;
    expect(opened.origin, LogOrigin.migrated);
    expect(adoptionDecision(), 'migrated');
    expect(store.packState(), snapshot.pack);
    expect(store.cartState(), snapshot.cart);
    final writer = LeasedLogStore(store);
    writer.putPackState({'whPerMile': '93'});
    final receipt = store.commitSetup(
        const SetupRequest(
            opId: 'init',
            kind: SetupCommitKind.initialize,
            baseRev: 0,
            setup: {}),
        (_, __, ___) => const SetupEffect());
    expect(receipt.projection, writer.held.projection);
    expect(store.packState(), {...snapshot.pack, 'whPerMile': '93'});
    store.close();
    final again = openCartLog(dir.path, readLegacy: () {
      reads++;
      return const LegacyLogState();
    }).store;
    addTearDown(again.close);
    expect(again.packState(), {...snapshot.pack, 'whPerMile': '93'});
    expect(again.cartState(), snapshot.cart);
    expect(reads, 1);
  });

  test('an orphaned preference snapshot adopts only its odometer', () {
    final opened = openCartLog(dir.path, readLegacy: () => snapshot);
    addTearDown(opened.store.close);
    expect(opened.origin, LogOrigin.fresh);
    expect(adoptionDecision(), 'odometer-only');
    expect(opened.store.cartState().keys, ['total']);
    expect(jsonDecode(opened.store.cartState()['total']!), {'km': 220});
    expect(opened.store.packState(), isEmpty);
  });

  test(
      'a failed adoption never publishes; a retry can adopt the whole snapshot',
      () {
    makeV4();
    expect(
        () => openCartLog(dir.path,
            readLegacy: () => throw StateError('prefs unavailable')),
        throwsStateError);
    expect(File('${dir.path}/$cartLogFile').existsSync(), isFalse);
    final published = openCartLog(dir.path, readLegacy: () => snapshot);
    addTearDown(published.store.close);
    expect(published.store.packState(), snapshot.pack);
    expect(published.store.cartState(), snapshot.cart);
  });
}
