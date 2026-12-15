import 'dart:convert';
import 'dart:io';

import 'package:cart_dash/src/log/cart_setup_defaults.dart';
import 'package:cart_dash/src/log/pack_state_carry.dart';
import 'package:cart_log/cart_log.dart';
import 'package:cart_log/sqlite.dart';
import 'package:cart_setup/cart_setup.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory dir;
  late String path;
  late SqliteLogStore store;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('setup_defaults');
    path = '${dir.path}/cart.db';
    store = SqliteLogStore.open(path);
  });
  tearDown(() {
    store.close();
    dir.deleteSync(recursive: true);
  });

  const settings = LegacySettings(
      relayMode: 'off',
      relayBound: true,
      chargerId: 'AA:BB:CC:DD:EE:FF',
      chargerName: 'Lester Summit II');
  Map<String, Object?> fixture(String name) =>
      jsonDecode(File('../../packages/cart_setup/test/fixtures/$name.json')
          .readAsStringSync()) as Map<String, Object?>;

  test(
      'the bundled first setup records the actual legacy cart and fills epoch one without disturbing the writer',
      () {
    final profile = fixture('legacy_profile_2026-12-15');
    final writer = LeasedLogStore(store);
    final first = loadCartSetup(store, profile, settings);
    expect(first.toJson(), fixture('owner_setup_v1'));
    expect(store.committedSetup()!.rev, 1);
    expect(store.committedSetup()!.kind, SetupCommitKind.initialize);
    expect(store.currentPack().calibration, {
      'chemistry': first.pack.chemistry.name,
      'nominalV': first.pack.nominalV,
      'seriesCells': first.pack.seriesCells,
      'ratedAh': first.pack.ratedAh,
      'usableFraction': first.pack.usableFraction,
      'currentSign': first.controller.currentSign.name,
    });
    writer.putPackState({'estimate': 'still here'});
    expect(store.packState()['estimate'], 'still here');
  });

  test(
      'updated display defaults are visible until the first edit; physical bindings and calibration always require Apply',
      () {
    final first = loadCartSetup(store, const {}, settings);
    final update = {
      'battery': {'chemistry': 'agm', 'ratedAh': 120, 'defaultWhPerMile': 98}
    };
    final candidate = loadCartSetup(store, update, const LegacySettings());
    expect(candidate.pack.defaultWhPerMile, 98);
    expect(candidate.pack.ratedAh, first.pack.ratedAh);
    expect(candidate.pack.chemistry, first.pack.chemistry);
    expect(candidate.charger.bleId, settings.chargerId);
    expect(candidate.relayBox, RelayBoxKind.battlemesh);
    expect(store.committedSetup()!.rev, 1);
    final draft =
        candidate.copyWith(pack: candidate.pack.copyWith(label: 'Edited'));
    store.commitSetup(
        SetupRequest(
            opId: 'edit',
            kind: SetupCommitKind.edit,
            baseRev: 1,
            setup: draft.toJson(),
            calibration: setupCalibration(draft)),
        classifyPackSetup);
    store.close();
    store = SqliteLogStore.open(path);
    final saved = loadCartSetup(
        store,
        const {
          'battery': {'defaultWhPerMile': 123}
        },
        const LegacySettings());
    expect(saved.toJson(), draft.toJson());
    expect(store.committedSetup()!.rev, 2);
  });

  test('new QF setup seeds ACC once and keeps portable JSON clean', () {
    final profile = fixture('legacy_profile_2026-12-15');
    final setup = loadCartSetup(store, profile, settings,
        defaultAccWiring: AccWiring.followsKey);
    expect(setup.accWiring, AccWiring.followsKey);
    expect(store.committedSetup()!.setup, setup.toJson());
    expect(store.committedSetup()!.rev, 1);
    expect(store.setupEditHistory().edited, isFalse);
    expect(CartSetup.fromJson(setup.toJson()).accWiring, AccWiring.followsKey);
  });

  test('upgrading a legacy setup seeds only ACC and preserves asset refresh',
      () {
    final original = loadCartSetup(store, const {}, settings);
    final writer = LeasedLogStore(store);
    final epoch = store.currentPack().seq;
    final projection = store.committedSetup()!.projection;
    final upgraded = loadCartSetup(store, const {}, const LegacySettings(),
        defaultAccWiring: AccWiring.followsKey);
    expect(upgraded.toJson(),
        original.copyWith(accWiring: AccWiring.followsKey).toJson());
    expect(store.committedSetup()!.rev, 2);
    expect(store.committedSetup()!.projection, projection);
    expect(store.currentPack().seq, epoch);
    writer.putPackState({'estimate': 'kept'});
    store.close();
    store = SqliteLogStore.open(path);
    final repeated = loadCartSetup(
        store,
        const {
          'battery': {'defaultWhPerMile': 85}
        },
        settings,
        defaultAccWiring: AccWiring.followsKey);
    expect(repeated.accWiring, AccWiring.followsKey);
    expect(repeated.pack.defaultWhPerMile, 85);
    expect(store.committedSetup()!.rev, 2);
  });

  test(
      'an unrelated prior edit still permits ACC seeding; its values stay frozen',
      () {
    final original = loadCartSetup(store, const {}, settings);
    final edited =
        original.copyWith(pack: original.pack.copyWith(label: 'Edited'));
    store.commitSetup(
        SetupRequest(
            opId: 'old',
            kind: SetupCommitKind.edit,
            baseRev: 1,
            setup: edited.toJson()),
        classifyPackSetup);
    final seeded = loadCartSetup(
        store,
        const {
          'battery': {'defaultWhPerMile': 85}
        },
        settings,
        defaultAccWiring: AccWiring.followsKey);
    expect(seeded.toJson(),
        edited.copyWith(accWiring: AccWiring.followsKey).toJson());
    expect(store.committedSetup()!.rev, 3);
  });

  test('a legacy wiring edit followed by a return to unknown survives restart',
      () {
    final original = loadCartSetup(store, const {}, settings);
    final constant = original.copyWith(accWiring: AccWiring.constant);
    for (final (rev, candidate) in [(1, constant), (2, original)]) {
      store.commitSetup(
          SetupRequest(
              opId: 'edit$rev',
              kind: SetupCommitKind.edit,
              baseRev: rev,
              setup: candidate.toJson()),
          classifyPackSetup);
    }
    store.close();
    store = SqliteLogStore.open(path);
    final loaded = loadCartSetup(store, const {}, settings,
        defaultAccWiring: AccWiring.followsKey);
    expect(loaded.accWiring, AccWiring.unknown);
    expect(store.committedSetup()!.rev, 3);
  });

  test('invalid and newer stored setups remain in the file and block startup',
      () {
    loadCartSetup(store, const {}, settings);
    final db = sqlite3.open(path);
    addTearDown(db.dispose);
    final valid = store.committedSetup()!.setup;
    final pack = valid['pack'] as Map;
    for (final (invalid, error) in [
      ({...valid, 'version': 99}, isA<SetupTooNewException>()),
      (
        {
          ...valid,
          'pack': {...pack, 'ratedAh': 0}
        },
        isA<SetupBlocked>()
      ),
    ]) {
      final bytes = jsonEncode(invalid);
      db.execute('UPDATE setup_log SET setup=? WHERE rev=1', [bytes]);
      expect(() => loadCartSetup(store, const {}, settings), throwsA(error));
      expect(db.select('SELECT setup FROM setup_log').single['setup'], bytes);
    }
  });
}
