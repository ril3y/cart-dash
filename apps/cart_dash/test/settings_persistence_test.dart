// settings.v1 on disk: what survives a restart, what an old or damaged file
// loads as, and how out-of-range saved values are capped.
import 'dart:convert';

import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/info_side.dart';
import 'package:cart_dash/src/log/legacy_state.dart';
import 'package:cart_dash/src/settings.dart';
import 'package:cart_dash/src/trip/trip_tracker.dart';
import 'package:cart_log/cart_log.dart'
    show LeasedLogStore, MemoryLogStore, kTripKeepMeters;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

const _white = Color(0xFFFFFFFF);

void main() {
  late SharedPreferencesAsync prefs;

  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    prefs = SharedPreferencesAsync();
  });

  Future<DashSettings> load() => DashSettings.load(prefs, defaultColor: _white);

  Future<DashSettings> loadRaw(Object json) async {
    await prefs.setString(DashSettings.key, jsonEncode(json));
    return load();
  }

  Future<void> adoptWatering(DashSettings settings) async {
    final legacy = await readLegacyState(
        prefs, const TripConfig(usableWh: 5000, defaultWhPerMile: 100));
    final writer = LeasedLogStore(MemoryLogStore())..putPackState(legacy.pack);
    settings.attachWatering(writer);
  }

  test('the zone choice and brightness by the sun survive a restart', () async {
    final s = await load();
    expect(s.autoTimeZone, isTrue);
    expect(s.brightnessBySun, isTrue);
    expect(s.nightBrightness, kNightBrightnessDefault);
    s.gpsTimeZone = 'America/New_York';
    s.pickTimeZone('America/Denver');
    s.brightnessBySun = false;
    s.nightBrightness = .6;
    await pumpEventQueue();

    final again = await load();
    expect(again.autoTimeZone, isFalse);
    expect(again.gpsTimeZone, 'America/New_York');
    expect(again.timeZone, 'America/Denver');
    expect(again.effectiveTimeZone, 'America/Denver');
    expect(again.brightnessBySun, isFalse);
    expect(again.nightBrightness, .6);
  });

  test('volume limits survive a restart, one per head unit model', () async {
    final s = await load();
    s.setVolumeLimit('qf:K706', 21);
    s.setVolumeLimit('qf:Other', 28);
    await pumpEventQueue();
    final again = await load();
    expect(again.volumeLimitFor('qf:K706'), 21);
    expect(again.volumeLimitFor('qf:Other'), 28);
    expect(again.volumeLimitFor('generic-android:X'), isNull);
  });

  test('a saved night brightness out of range is capped', () async {
    final s = await loadRaw({
      'brightness': {'bySun': true, 'night': 0.0}
    });
    expect(s.nightBrightness, kNightBrightnessMin);
  });

  test('the paired charger and the notice acceptance survive a restart',
      () async {
    final s = await load();
    expect(s.chargerId, isNull);
    expect(s.chargerNoticeAccepted, isFalse);
    s.setCharger('AA:BB:CC:DD', 'Lester 48V');
    s.acceptChargerNotice(
        remember: true, at: DateTime.utc(2026, 10, 20, 9, 30));
    await pumpEventQueue();

    final again = await load();
    expect(again.chargerId, 'AA:BB:CC:DD');
    expect(again.chargerName, 'Lester 48V');
    expect(again.chargerNoticeAccepted, isTrue);
    expect(again.chargerNoticeAcceptedAt, DateTime.utc(2026, 10, 20, 9, 30));

    again.setCharger(null, null);
    again.resetChargerNotice();
    await pumpEventQueue();
    final third = await load();
    expect(third.chargerId, isNull);
    expect(third.chargerNoticeAccepted, isFalse);
  });

  test('accepting the notice for this run only is not saved', () async {
    final s = await load();
    s.acceptChargerNotice(remember: false);
    expect(s.chargerNoticeAccepted, isTrue);
    expect(s.chargerNoticeAcceptedAt, isNull);
    await pumpEventQueue();
    expect((await load()).chargerNoticeAccepted, isFalse);
  });

  test('an empty file is all defaults', () async {
    final s = await loadRaw(<String, Object?>{});
    expect(s.theme, ThemeChoice.auto);
    expect(s.topBar, kTopBarDefault);
    expect(s.sources, isNull);
    expect(s.dimWhenIdle, isTrue);
    expect(s.dimDelayMinutes, kDimDelayDefault);
    expect(s.tripKeepMeters, kTripKeepMeters);
    expect(s.infoSide, InfoSide.left);
    expect(s.watering, isEmpty);
  });

  test('a file that is not JSON (or not an object) loads as defaults',
      () async {
    await prefs.setString(DashSettings.key, '{"theme": "night"');
    expect((await load()).theme, ThemeChoice.auto);
    final s = await loadRaw([1, 2, 3]);
    expect(s.theme, ThemeChoice.auto);
  });

  test('unknown names fall back: theme, info side, theme pack', () async {
    final s = await loadRaw({
      'theme': 'sepia',
      'infoSide': 'middle',
      'themePack': 'neon',
    });
    expect(s.theme, ThemeChoice.auto);
    expect(s.infoSide, InfoSide.left);
    expect(s.themePack.id, 'classic');
  });

  test('saved values out of range are capped on load', () async {
    final s = await loadRaw({
      'dim': {'on': false, 'delayMin': 500, 'level': 3.0},
      'tripKeepM': 1e9,
      'topBar': ['a', 'b', 'a', 'c', 'd'],
    });
    expect(s.dimWhenIdle, isFalse);
    expect(s.dimDelayMinutes, 60);
    expect(s.dimLevel, .5);
    expect(s.tripKeepMeters, kTripKeepMax);
    expect(s.topBar, ['a', 'b', 'c']);
    final low = await loadRaw({
      'dim': {'delayMin': 0, 'level': 0.0},
      'tripKeepM': 1,
    });
    expect(low.dimDelayMinutes, 1);
    expect(low.dimLevel, .05);
    expect(low.tripKeepMeters, kTripKeepMin);
    expect(low.dimWhenIdle, isTrue, reason: 'only an explicit false is off');
  });

  test('watering log and sources round trip', () async {
    final s = await load();
    s.sources = const SourceConfig(
        charger: SourceMode.live,
        excar: SourceMode.bridge,
        scenario: SimScenario.charging);
    s.cartName = '  Island Runner  ';
    await pumpEventQueue();
    final again = await load();
    expect(again.sources!.charger, SourceMode.live);
    expect(again.sources!.excar, SourceMode.bridge);
    expect(again.sources!.scenario, SimScenario.charging);
    expect(again.cartName, 'Island Runner');

    final w = await loadRaw({
      'watering': [
        {'at': '2026-10-01T10:00:00.000Z', 'chargeCount': 12},
        {'at': '2026-10-15T10:00:00.000Z'},
      ],
    });
    expect(w.watering, isEmpty);
    await adoptWatering(w);
    expect(w.watering, hasLength(2));
    expect(w.watering.first.chargeCount, 12);
    expect(w.watering.last.chargeCount, isNull);
  });

  test('a blank cart name is no name', () async {
    final s = await load();
    s.cartName = '   ';
    expect(s.cartName, isNull);
  });

  test("sources saved before the relay box keep the unit's relay default",
      () async {
    // The K706 saved charger/excar before the relay box existed.
    const wired = SourceConfig(
        excar: SourceMode.live,
        charger: SourceMode.live,
        relay: RelayMode.live);
    final old = await loadRaw({
      'sources': {'charger': 'live', 'excar': 'live', 'scenario': 'drive'},
    });
    expect(old.sourcesOver(wired)!.relay, RelayMode.live);
    expect(old.sourcesOver(wired)!.excar, SourceMode.live);
    // A relay choice the owner saved wins, off included.
    final off = await loadRaw({
      'sources': {
        'charger': 'live',
        'excar': 'live',
        'scenario': 'drive',
        'relay': 'off'
      },
    });
    expect(off.sourcesOver(wired)!.relay, RelayMode.off);
    // Choosing again in Settings saves the relay too.
    old.sources = old.sourcesOver(wired);
    expect(old.sourcesOver(const SourceConfig())!.relay, RelayMode.live);
  });

  test('a source mode this build does not know drops only the source choice',
      () async {
    // E.g. written by a newer build, then the owner side-loads an older one.
    final s = await loadRaw({
      'theme': 'night',
      'sources': {'charger': 'usb', 'excar': 'sim', 'scenario': 'drive'},
      'topBar': ['pack.soc'],
      'charger': {'id': 'AA:BB', 'name': 'Lester'},
      'watering': [
        {'at': '2026-10-01T10:00:00.000Z'},
      ],
    });
    expect(s.sources, isNull, reason: 'falls back to the build defaults');
    expect(s.theme, ThemeChoice.night);
    expect(s.topBar, ['pack.soc']);
    expect(s.chargerId, 'AA:BB');
    await adoptWatering(s);
    expect(s.watering, hasLength(1));
  });
}
