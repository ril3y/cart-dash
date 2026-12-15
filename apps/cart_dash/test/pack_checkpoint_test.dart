import 'dart:convert';
import 'dart:io';

import 'package:cart_core/cart_core.dart'
    show CartAssets, SourceConfig, WateringLog;
import 'package:cart_dash/src/backend.dart';
import 'package:cart_dash/src/battery/battery_store.dart';
import 'package:cart_dash/src/log/legacy_state.dart';
import 'package:cart_dash/src/settings.dart';
import 'package:cart_dash/src/trip/trip_tracker.dart';
import 'package:cart_log/cart_log.dart';
import 'package:cart_log/sqlite.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

void main() {
  const config = TripConfig(usableWh: 5000, defaultWhPerMile: 100);
  final now = DateTime.utc(2026, 12, 15);

  test('the real backend checkpoints its estimate under the old writer',
      () async {
    final store = MemoryLogStore();
    final estimator = LogBatteryStore(LeasedLogStore(store));
    await estimator.write({
      'v': 2,
      'at': DateTime.now().subtract(const Duration(days: 1)).toIso8601String(),
      'soc': 80,
    });
    final assets = await CartAssets.fromReader(
        (p) => File('assets/excar/$p').readAsString());
    final backend = CoreBackend.create(const SourceConfig(), assets,
        batteryStore: estimator)
      ..start();
    addTearDown(backend.dispose);
    await Future<void>.delayed(Duration.zero); // restore the old estimate
    LeasedLogStore(store); // a different runtime took the lease
    expect(backend.checkpointBattery, throwsA(isA<StaleLease>()));
  });

  test('legacy v1 and v2 estimates keep charger evidence separate', () async {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    final prefs = SharedPreferencesAsync();
    for (final version in [1, 2, 3]) {
      await prefs.setString(
          'battery.estimate.v1',
          jsonEncode({
            'v': version,
            'at': now.toIso8601String(),
            'soc': 93,
            'chargerAh': 30,
            'chargeAhSource': 'device',
          }));
      final adopted = await readLegacyState(prefs, config);
      if (version == 3) {
        expect(adopted.pack, isEmpty);
      } else {
        final estimate = jsonDecode(adopted.pack['estimate']!) as Map;
        expect(estimate['v'], version);
        expect(estimate['soc'], 93);
        expect(estimate.containsKey('chargerAh'), isFalse);
        expect(jsonDecode(adopted.pack['chargeBaseline']!),
            {'chargerAh': 30, 'chargeAhSource': 'device'});
      }
    }
  });

  test(
      'a malformed legacy preference leaves the other checkpoint fields usable',
      () async {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    final prefs = SharedPreferencesAsync();
    await prefs.setInt('battery.estimate.v1', 42);
    final trip = TripMeter(config, startedAt: now);
    trip.total.km = 12;
    final snapshot = trip.toJson()..['lastDataAt'] = now.toIso8601String();
    await prefs.setString('trip.v2', jsonEncode(snapshot));
    await prefs.setString(
        DashSettings.key,
        jsonEncode({
          'watering': [
            {'at': now.toIso8601String()}
          ]
        }));
    final saved = await readLegacyState(prefs, config);
    expect(saved.odometerKm, 12);
    expect(saved.pack['estimate'], isNull);
    expect(
        (jsonDecode(saved.cart['total']!) as Map<String, Object?>)['km'], 12);
    expect(jsonDecode(saved.cart['lastDataAt']!), now.toIso8601String());
    expect(saved.pack.containsKey('sinceCharge'), isTrue);
    expect(saved.pack['watering'], isNotNull);
  });

  test(
      'the saved estimate belongs to its writer, including a late shutdown save',
      () async {
    final dir = Directory.systemTemp.createTempSync('pack_checkpoint');
    addTearDown(() => dir.deleteSync(recursive: true));
    final db = openCartLog(dir.path).store;
    addTearDown(db.close);
    final old = LogBatteryStore(LeasedLogStore(db));
    final saved = {
      'v': 2,
      'at': now.toIso8601String(),
      'soc': 40,
      'chargerAh': 9,
      'chargeAhSource': 'a'
    };
    await old.write(saved);
    expect(await old.read(), saved);
    for (final kind in [SetupCommitKind.initialize, SetupCommitKind.edit]) {
      db.commitSetup(
          SetupRequest(
              opId: kind.name,
              kind: kind,
              baseRev: db.committedSetup()?.rev ?? 0,
              setup: {'reserve': kind == SetupCommitKind.initialize ? 10 : 20}),
          (_, __, ___) => const SetupEffect(reprojects: true));
    }
    await expectLater(
        old.write({...saved, 'soc': 99}), throwsA(isA<StaleLease>()));
    final current = LogBatteryStore(LeasedLogStore(db));
    expect(await current.read(), isNull);
    await current.write({...saved, 'soc': 62});
    expect((await current.read())!['soc'], 62);
    expect(current.writer.packState()['chargeBaseline'], isNotNull);
  });

  test(
      'cart totals survive a missing pack checkpoint without appearing as miles since charge',
      () {
    final writer = LeasedLogStore(MemoryLogStore());
    writer.putCartState({
      'total': jsonEncode({'km': 150.0})
    });
    final trip = TripTracker.load(writer, config, clock: () => now);
    addTearDown(trip.dispose);
    expect(trip.meter.total.km, 150);
    expect(trip.meter.drive.miles, 0);
    expect(trip.meter.sinceCharge.miles, 0);
  });

  test(
      'watering is restored from the attached pack and a stale writer cannot add a row',
      () {
    final db = MemoryLogStore();
    final writer = LeasedLogStore(db);
    final old = DashSettings.memory()..attachWatering(writer);
    old.logWatering(WateringLog(now, chargeCount: 7));
    final current = DashSettings.memory()..attachWatering(LeasedLogStore(db));
    expect(current.watering.single.chargeCount, 7);
    expect(() => old.logWatering(WateringLog(now)), throwsA(isA<StaleLease>()));
    expect(old.watering, hasLength(1));
    expect(jsonDecode(db.packState()['watering']!), hasLength(1));
  });
  test('pending adoption keeps the original watering in shared settings',
      () async {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    final prefs = SharedPreferencesAsync();
    final original = [
      {'at': now.toIso8601String(), 'chargeCount': 20}
    ];
    await prefs.setString(DashSettings.key, jsonEncode({'watering': original}));
    final settings =
        await DashSettings.load(prefs, defaultColor: const Color(0xffffffff));
    settings.cartName = 'Changed before migration';
    await Future<void>.delayed(Duration.zero);
    expect(settings.watering, isEmpty);
    expect(jsonDecode((await readLegacyState(prefs, config)).pack['watering']!),
        original);
  });

  test(
      'an outstanding confirmation cannot record watering against a replacement pack',
      () {
    final store = MemoryLogStore();
    final settings = DashSettings.memory()
      ..attachWatering(LeasedLogStore(store));
    final confirm = settings.wateringForCurrentPack();
    settings.attachWatering(LeasedLogStore(store));
    confirm(WateringLog(now));
    expect(settings.watering, isEmpty);
    expect(store.packState()['watering'], isNull);
  });
}
