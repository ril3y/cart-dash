import 'dart:convert';
import 'dart:io';

import 'package:cart_dash/src/log/pack_state_carry.dart';
import 'package:cart_dash/src/trip/trip_meter.dart';
import 'package:cart_log/cart_log.dart';
import 'package:cart_log/sqlite.dart';
import 'package:cart_setup/cart_setup.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  final setup = CartSetup(
      pack: const PackSetup(
          chemistry: Chemistry.flooded,
          nominalV: 48,
          ratedAh: 160,
          usableFraction: 0.6,
          defaultWhPerMile: 90),
      controller: ControllerSetup.excar(pack: 'main'));
  final rebind = setup.copyWith(
      charger: const ChargerSetup(kind: ChargerKind.external, pack: 'main'));
  final sign = setup.copyWith(
      controller: ControllerSetup.excar(
          pack: 'main', currentSign: CurrentSign.chargePositive));
  final reserve =
      setup.copyWith(pack: setup.pack.copyWith(usableFraction: 0.8));
  final calibrateAndRebind =
      rebind.copyWith(pack: setup.pack.copyWith(ratedAh: 180));
  const old = {
    'estimate': '{"soc":72}',
    'chargeBaseline': '{"chargerAh":12,"chargeAhSource":"test"}',
    'sinceCharge': '{"base":{"km":17}}',
    'chargeSeen': 'true',
    'chargeInferred': 'false',
    'completionTaken': '"2026-12-15"',
    'lastSoc': '72',
    'whPerMile': '81',
    'learnedMiles': '9',
    'watering': '["2026-12-15"]',
  };
  const learned = {'whPerMile', 'learnedMiles'};
  const charge = {
    'sinceCharge',
    'chargeSeen',
    'chargeInferred',
    'completionTaken'
  };
  for (final c in [
    ('replace pack', SetupCommitKind.replacePack, setup, learned),
    (
      'replace pack and change sign',
      SetupCommitKind.replacePack,
      sign,
      <String>{}
    ),
    ('sign fix', SetupCommitKind.edit, sign, {'watering'}),
    (
      'charger rebind',
      SetupCommitKind.edit,
      rebind,
      {'estimate', 'lastSoc', ...learned, ...charge, 'watering'}
    ),
    (
      'calibrate and rebind',
      SetupCommitKind.edit,
      calibrateAndRebind,
      {...learned, ...charge, 'watering'}
    ),
    (
      'reserve',
      SetupCommitKind.edit,
      reserve,
      {...learned, ...charge, 'watering'}
    ),
    (
      'reserve and sign',
      SetupCommitKind.edit,
      sign.copyWith(pack: reserve.pack),
      {'watering'}
    ),
    (
      'reserve and charger rebind',
      SetupCommitKind.edit,
      rebind.copyWith(pack: reserve.pack),
      {...learned, ...charge, 'watering'}
    ),
  ]) {
    test('${c.$1} carries only valid state into its generation', () {
      final store = SqliteLogStore.memory();
      addTearDown(store.close);
      final first = store.commitSetup(
          SetupRequest(
              opId: 'start',
              kind: SetupCommitKind.initialize,
              baseRev: 0,
              setup: setup.toJson()),
          classifyPackSetup);
      final writer = LeasedLogStore(store);
      writer.putPackState(old);
      writer.putCartState({'total': '{"km":30}'});
      final next = store.commitSetup(
          SetupRequest(
              opId: 'change',
              kind: c.$2,
              baseRev: first.rev,
              setup: c.$3.toJson()),
          classifyPackSetup);
      expect(next.projection, isNot(first.projection));
      expect(store.packState(), {for (final key in c.$4) key: old[key]});
      expect(() => writer.putPackState({'estimate': 'late'}),
          throwsA(isA<StaleLease>()));
      expect((jsonDecode(store.cartState()['total']!) as Map)['km'], 30);
    });
  }
  test(
      'a sign change archives the old energy totals and keeps cart and drive distance',
      () {
    final dir = Directory.systemTemp.createTempSync('cart_sign_segment');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = '${dir.path}/log.db';
    final store = SqliteLogStore.open(file);
    addTearDown(store.close);
    final first = store.commitSetup(
        SetupRequest(
            opId: 'start',
            kind: SetupCommitKind.initialize,
            baseRev: 0,
            setup: setup.toJson()),
        classifyPackSetup);
    final totals = TripTotals(
        km: 120,
        movingSeconds: 1800,
        whOut: 65,
        whIn: 10,
        ahOut: 5,
        ahIn: 2,
        meteredKm: 16,
        meteredWh: 55);
    final base = TripTotals(
        km: 100,
        movingSeconds: 600,
        whOut: 50,
        whIn: 4,
        ahOut: 4,
        ahIn: 1,
        meteredKm: 10,
        meteredWh: 46);
    final drive =
        Trip(startedAt: DateTime.utc(2026), now: totals, base: base).toJson();
    final old = {
      'total': jsonEncode(totals.toJson()),
      'drive': jsonEncode(drive)
    };
    store.putCartState(old);
    store.putPackState({'sinceCharge': jsonEncode(drive)});
    final request = SetupRequest(
        opId: 'sign',
        kind: SetupCommitKind.edit,
        baseRev: first.rev,
        setup: sign.toJson());
    store.commitSetup(request, classifyPackSetup);
    expect(store.commitSetup(request, classifyPackSetup).replayed, isTrue);
    final current = store.cartState();
    expect(current.keys, unorderedEquals(['total', 'drive']));
    final newTotals = jsonDecode(current['total']!) as Map<String, Object?>;
    final newDrive = jsonDecode(current['drive']!) as Map<String, Object?>;
    expect(newTotals,
        TripTotals(km: 120, movingSeconds: 1800, unknownKm: 120).toJson());
    expect(newDrive, {
      ...drive,
      'base': TripTotals(km: 100, movingSeconds: 600, unknownKm: 100).toJson()
    });
    expect(store.packState().containsKey('sinceCharge'), isFalse);
    final restored = TripMeter.fromJson(
        const TripConfig(usableWh: 5000, defaultWhPerMile: 90), {
      'total': newTotals,
      'drive': newDrive,
      'sinceCharge': {'base': newTotals, 'startedAt': '2026-12-15'}
    });
    expect(restored.drive.whOut, 0);
    expect(restored.drive.miles, closeTo(20 / 1.609344, 0.001));
    expect(restored.drive.movingTime, const Duration(minutes: 20));
    expect(restored.drive.energyCoverage, isNull);
    expect(restored.sinceCharge.miles, 0);
    expect(restored.sinceCharge.whNet, 0);
    final db = sqlite3.open(file);
    try {
      final rows = db.select('SELECT gen,name,value FROM cart_state_archive');
      expect({for (final r in rows) r['name']: r['value']}, old);
      expect(rows.map((r) => r['gen']).toSet(), {first.projection});
    } finally {
      db.dispose();
    }
  });
}
