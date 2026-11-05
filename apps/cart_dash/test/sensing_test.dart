// Lighting settings › Sensing: the headlight input as an owner setting
// (never hard-coded), offered only where the head unit has one, migrated
// from maps that sensed the low beams from ILL, and shown only as the
// status-bar telltale.
import 'dart:async';
import 'dart:convert';

import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/dash_controller.dart';
import 'package:cart_dash/src/head_unit/head_unit.dart';
import 'package:cart_dash/src/head_unit/units/qf/qf_headlight.dart';
import 'package:cart_dash/src/lighting/lighting_auto_settings.dart';
import 'package:cart_dash/src/lighting/sensing.dart';
import 'package:cart_dash/src/relay/relay_store.dart';
import 'package:cart_dash/src/settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'helpers.dart';

/// A head unit with or without a headlight input.
class _Unit extends HeadUnit {
  const _Unit([this._ill])
      : super(const HeadUnitIdentity(host: HostPlatform.other));
  final LightsInput? _ill;
  @override
  String get id => 'test';
  @override
  String get displayName => 'Test unit';
  @override
  LightsInput? headlightInput() => _ill;
}

void main() {
  group('SensedLights', () {
    test('a unit without a headlight input offers Not sensed only', () {
      final s = SensingSettings.memory(headlights: HeadlightSource.headUnitIll);
      final l = SensedLights(
          settings: s, headUnitIll: const _Unit().headlightInput());
      expect(l.offered, [HeadlightSource.none]);
      expect(l.active, HeadlightSource.none, reason: 'saved ILL, no wire');
      expect(l.sensing, isFalse);
      expect(l.input.selected, isNull);
    });

    test('a unit with one: ILL follows the setting, Not sensed goes unknown',
        () {
      final ill = SimLightsToggle();
      final s = SensingSettings.memory();
      final l =
          SensedLights(settings: s, headUnitIll: _Unit(ill).headlightInput());
      final seen = <bool?>[];
      l.input.changes.listen(seen.add);
      expect(l.offered, [HeadlightSource.none, HeadlightSource.headUnitIll]);
      expect(l.input.selected, isNull, reason: 'new cart: Not sensed');
      s.headlights = HeadlightSource.headUnitIll;
      expect(l.input.selected, same(ill));
      ill.set(true);
      expect(l.input.current, isTrue);
      s.headlights = HeadlightSource.none;
      ill.set(false);
      expect(seen, [false, true, null]);
      l.dispose();
    });
  });

  test('QfHeadlightInput polls the ILL prop while listened to', () async {
    bool? prop; // unreported
    var reads = 0;
    final q = QfHeadlightInput(
        read: () async {
          reads++;
          return prop;
        },
        interval: const Duration(hours: 1));
    expect(reads, 0, reason: 'nobody listening: no polling');
    final seen = <bool?>[];
    final sub = q.changes.listen(seen.add);
    await pumpEventQueue();
    expect(reads, 1, reason: 'a first read on listen');
    expect(q.current, isNull, reason: 'unreported: no reading');
    for (final v in [false, false, true]) {
      prop = v;
      await q.poll();
    }
    await pumpEventQueue();
    expect(seen, [false, true]);
    expect(q.current, isTrue);
    expect(q.source, 'hu.ill');
    await sub.cancel();
  });

  testWidgets(
      'QfHeadlightInput: a read that never answers does not stop '
      'polling', (tester) async {
    var prop = false;
    var hang = true;
    final q = QfHeadlightInput(
        read: () => hang ? Completer<bool?>().future : Future.value(prop));
    final seen = <bool?>[];
    final sub = q.changes.listen(seen.add);
    await tester.pump(const Duration(seconds: 1));
    hang = false;
    prop = true;
    await tester.pump(const Duration(seconds: 2));
    expect(seen, [true], reason: 'given up after readTimeout, then read');
    unawaited(sub.cancel());
  });

  testWidgets(
      'the telltale follows the ILL prop on and off within 1 s (Theme '
      'Auto, so the day/night flip rides along)', (tester) async {
    var prop = false;
    var reads = 0;
    final ill = QfHeadlightInput(read: () async {
      reads++;
      return prop;
    });
    final sensed = SensedLights(
        settings:
            SensingSettings.memory(headlights: HeadlightSource.headUnitIll),
        headUnitIll: ill);
    final b = FakeBackend(
        config: const SourceConfig(relay: RelayMode.sim),
        values: {...parked(), ...relayReady()});
    b.admin.setStatus(readyRelay());
    // The backend's body.lights, as cart_core's BodyLightsSource feeds it.
    final feed =
        sensed.input.changes.listen((v) => b.put({Keys.bodyLights: v}));
    final c = await pumpDash(
        tester,
        controllerFor(b,
            app: kLightingAppId,
            theme: ThemeChoice.auto,
            sensedLights: sensed));
    final lamp = find.byKey(const Key('status.headlights'));
    Future<Duration> until(bool shown) async {
      var t = Duration.zero;
      while ((lamp.evaluate().isNotEmpty) != shown) {
        if (t > const Duration(seconds: 5)) break;
        await tester.pump(const Duration(milliseconds: 50));
        t += const Duration(milliseconds: 50);
      }
      return t;
    }

    expect(lamp, findsNothing);
    for (var i = 0; i < 2; i++) {
      prop = true;
      expect(await until(true), lessThanOrEqualTo(const Duration(seconds: 1)));
      await tester.pump(const Duration(seconds: 3));
      prop = false;
      expect(await until(false), lessThanOrEqualTo(const Duration(seconds: 1)));
      await tester.pump(const Duration(seconds: 3));
    }
    expect(reads, greaterThan(20), reason: 'kept polling throughout');
    // Not sensed: the poller stops (nothing listens to it any more).
    sensed.settings.headlights = HeadlightSource.none;
    await tester.pump(const Duration(seconds: 1));
    expect(lamp, findsNothing);
    final stopped = reads;
    await tester.pump(const Duration(seconds: 2));
    expect(reads, stopped, reason: 'no polling while not sensed');
    unawaited(feed.cancel());
    c.dispose();
  });

  group('persistence and migration', () {
    late SharedPreferencesAsync prefs;
    setUp(() {
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      prefs = SharedPreferencesAsync();
    });

    Future<void> saveRelay(Map<String, Object?> j) =>
        prefs.setString(PrefsRelayStore.key, jsonEncode(j));

    Future<SensingSettings> load() async =>
        SensingSettings.load(prefs, relay: await PrefsRelayStore.load(prefs));

    test('a new cart starts on Not sensed', () async {
      expect((await load()).headlights, HeadlightSource.none);
    });

    test('a saved map with the low beams sensed from ILL: ILL, entry dropped',
        () async {
      await saveRelay({
        'accessories': AccessoryMap([
          ...AccessoryMap.defaults.accessories,
          AccessoryCatalog.config('light.low_beam', const SensedInput('ill')),
        ]).toJson(),
      });
      final relay = await PrefsRelayStore.load(prefs);
      expect(relay.savedMap!['light.low_beam'], isNotNull, reason: 'reads');
      final s = await SensingSettings.load(prefs, relay: relay);
      expect(s.headlights, HeadlightSource.headUnitIll);
      expect(relay.accessoryMap['light.low_beam'], isNull);
      await Future<void>.delayed(Duration.zero);
      final again = await PrefsRelayStore.load(prefs);
      expect(again.savedMap!.accessories.map((a) => a.id),
          ['light.running', 'light.rope']);
      expect((await load()).headlights, HeadlightSource.headUnitIll);
    });

    test('a relay store never edited had the old defaults: ILL', () async {
      await saveRelay({'lastOn': <String>[]});
      expect((await load()).headlights, HeadlightSource.headUnitIll);
    });

    test('a saved map without a sensed low beam: Not sensed', () async {
      await saveRelay({'accessories': AccessoryMap.defaults.toJson()});
      expect((await load()).headlights, HeadlightSource.none);
    });

    test('the choice persists and wins over the migration', () async {
      await saveRelay({'lastOn': <String>[]});
      final s = await load();
      s.headlights = HeadlightSource.none;
      await Future<void>.delayed(Duration.zero);
      expect((await load()).headlights, HeadlightSource.none);
      s.headlights = HeadlightSource.headUnitIll;
      await Future<void>.delayed(Duration.zero);
      expect((await load()).headlights, HeadlightSource.headUnitIll);
    });
  });

  group('Lighting', () {
    FakeBackend box() {
      final b = FakeBackend(
          config: const SourceConfig(relay: RelayMode.sim),
          values: {...parked(), ...relayReady()});
      b.accessories.map = AccessoryMap.defaults;
      b.admin.setStatus(readyRelay());
      return b;
    }

    testWidgets('no Low beams tile, on the grid or Home', (tester) async {
      final b = box();
      final c = await pumpDash(tester, controllerFor(b, app: kLightingAppId));
      expect(
          find.byKey(const Key('lighting.tile.light.low_beam')), findsNothing);
      expect(
          find.byKey(const Key('lighting.tile.light.running')), findsOneWidget);
      expect(find.text('Not sensed yet'), findsNothing);
      c.dispose();
    });

    testWidgets('the telltale: on while sensed on, gone off or Not sensed',
        (tester) async {
      final b = box();
      final c = await pumpDash(tester, controllerFor(b, app: kLightingAppId));
      final lamp = find.byKey(const Key('status.headlights'));
      expect(lamp, findsNothing);
      b.put({Keys.bodyLights: true});
      await tester.pump(const Duration(milliseconds: 600));
      expect(lamp, findsOneWidget);
      b.put({Keys.bodyLights: false});
      await tester.pump(const Duration(milliseconds: 600));
      expect(lamp, findsNothing);
      b.put({Keys.bodyLights: null});
      await tester.pump(const Duration(milliseconds: 600));
      expect(lamp, findsNothing);
      c.dispose();
    });

    testWidgets(
        'settings: the ILL choice only with the capability; headlight '
        'rules say they need sensing', (tester) async {
      for (final ill in [null, SimLightsToggle()]) {
        final sensed = SensedLights(
            settings: SensingSettings.memory(),
            headUnitIll: _Unit(ill).headlightInput());
        final c = await pumpDash(
            tester,
            controllerFor(box(),
                app: kLightingAppId,
                sensedLights: sensed,
                lightingAuto: LightingAutoSettings.memory(rules: {
                  kRunningLights: const LightRules(on: {LightOn.headlights}),
                })));
        await tester.tap(find.byKey(const Key('lighting.auto.settings')));
        await tester.pumpAndSettle();
        final option = find.byKey(const Key('lighting.sensing.headlights.ill'));
        final needs =
            find.byKey(const Key('lighting.auto.$kRunningLights.needsSensing'));
        expect(find.text('Not sensed'), findsOneWidget);
        expect(needs, findsOneWidget);
        if (ill == null) {
          expect(option, findsNothing);
          expect(find.text('This head unit has no headlight input.'),
              findsOneWidget);
        } else {
          expect(find.text('Head unit headlight wire (ILL)'), findsOneWidget);
          await tester.tap(option);
          await tester.pumpAndSettle();
          expect(sensed.settings.headlights, HeadlightSource.headUnitIll);
          expect(sensed.input.selected, same(ill));
          expect(needs, findsNothing);
        }
        await tester.tap(find.byKey(const Key('lighting.auto.done')));
        await tester.pumpAndSettle();
        c.dispose();
        await tester.pumpWidget(const SizedBox());
      }
    });
  });
}
