// Lighting automations: daytime running lights and auto headlights over the
// accessory port, with the clock and darkness injected (no real time).
import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/apps/lighting_app.dart';
import 'package:cart_dash/src/dash_controller.dart';
import 'package:cart_dash/src/lighting/darkness.dart';
import 'package:cart_dash/src/lighting/lighting_auto_settings.dart';
import 'package:cart_dash/src/lighting/lighting_automation.dart';
import 'package:cart_dash/src/sky/sky_context.dart' show SkyFix;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

/// Darkness the test flips by hand.
class FakeDark implements DarknessSource {
  bool? value = false;
  DateTime? next;
  @override
  bool? isDark(DateTime now) => value;
  @override
  DateTime? nextChange(DateTime now) => next;
}

class Rig {
  Rig({AccessoryMap? map, LightingAutoSettings? settings, bool dark = false})
      : b = relayBack(),
        settings = settings ?? LightingAutoSettings.memory() {
    if (map != null) b.accessories.map = map;
    this.dark.value = dark;
    auto = LightingAutomation(
        port: () => b.accessories,
        bus: () => b.bus,
        darkness: this.dark,
        settings: this.settings,
        clock: () => now);
  }

  static FakeBackend relayBack() => FakeBackend(
      config: const SourceConfig(relay: RelayMode.sim),
      values: {...parked(), ...relayReady()});

  final FakeBackend b;
  final LightingAutoSettings settings;
  final dark = FakeDark();
  late final LightingAutomation auto;
  DateTime now = DateTime(2026, 10, 27, 17);

  bool? on(String id) => b.bus.latest(Keys.accessory(id))?.asBool;
  List<String> get calls => b.accessories.calls;

  Future<void> tick([Duration step = const Duration(seconds: 10)]) async {
    now = now.add(step);
    await auto.tick();
  }

  /// The box away (key off) for [away], then back with every relay off.
  Future<void> keyCycle([Duration away = const Duration(minutes: 5)]) async {
    b.put({Keys.relayLink: 'offline'});
    await tick();
    now = now.add(away);
    b.put({...relayReady()});
    await tick();
  }
}

void main() {
  test('daytime running lights on at key-on (the first ready)', () async {
    final r = Rig();
    await r.tick();
    expect(r.calls, ['set light.running true']);
    expect(r.on(kRunningLights), isTrue);
    expect(r.on(kLowBeams), isFalse, reason: 'daytime');
  });

  test('nothing when the function is not mapped', () async {
    final r = Rig(
        map: AccessoryMap([
      for (final a in AccessoryMap.defaults.accessories)
        if (!a.id.startsWith('light.running') && a.id != kLowBeams) a
    ]));
    r.dark.value = true;
    await r.tick();
    expect(r.calls, isEmpty);
    expect(r.auto.runningLightsOn, isFalse);
    expect(r.auto.autoHeadlightsOn, isFalse);
  });

  test('switched off by the owner: nothing happens', () async {
    final r = Rig(
        settings: LightingAutoSettings.memory(
            runningLights: false, autoHeadlights: false),
        dark: true);
    await r.tick();
    expect(r.calls, isEmpty);
  });

  test('dusk turns the low beams on; dawn turns them off', () async {
    final r = Rig();
    await r.tick();
    r.calls.clear();
    r.dark.value = true;
    await r.tick();
    expect(r.calls, ['set light.low_beam true']);
    r.dark.value = false;
    await r.tick();
    expect(r.calls.last, 'set light.low_beam false');
    expect(r.on(kLowBeams), isFalse);
  });

  test('at key-on after dark the low beams come on', () async {
    final r = Rig(dark: true);
    await r.tick();
    expect(r.calls,
        containsAll(['set light.running true', 'set light.low_beam true']));
  });

  test('dawn while moving waits until the cart stops', () async {
    final r = Rig(dark: true);
    await r.tick();
    r.b.accessories.moving = true;
    r.dark.value = false;
    await r.tick();
    expect(r.on(kLowBeams), isTrue, reason: 'never off while moving');
    expect(r.auto.dawnOffPending, isTrue);
    await r.tick();
    expect(r.on(kLowBeams), isTrue);
    r.b.accessories.moving = false;
    await r.tick();
    expect(r.on(kLowBeams), isFalse);
    expect(r.auto.dawnOffPending, isFalse);
  });

  test('"off at sunrise" off: dawn leaves them on', () async {
    final r = Rig(
        settings: LightingAutoSettings.memory(offAtSunrise: false), dark: true);
    await r.tick();
    r.dark.value = false;
    await r.tick();
    expect(r.on(kLowBeams), isTrue);
  });

  test('a manual change wins until the next transition', () async {
    final r = Rig(dark: true);
    await r.tick();
    // The owner taps the low beams off at night.
    await r.b.accessories.set(kLowBeams, on: false);
    await r.tick();
    expect(r.auto.paused(kLowBeams), isTrue);
    for (var i = 0; i < 6; i++) {
      await r.tick(const Duration(minutes: 10));
    }
    expect(r.on(kLowBeams), isFalse, reason: 'not relit while paused');
    // Dawn ends the pause (and finds them off); the next dusk relights.
    r.dark.value = false;
    await r.tick();
    expect(r.auto.paused(kLowBeams), isFalse);
    r.dark.value = true;
    await r.tick();
    expect(r.on(kLowBeams), isTrue);
  });

  test('a manual running-lights change holds until the next key-on', () async {
    final r = Rig();
    await r.tick();
    await r.b.accessories.set(kRunningLights, on: false);
    await r.tick();
    await r.tick(const Duration(hours: 2));
    expect(r.on(kRunningLights), isFalse);
    await r.keyCycle();
    expect(r.on(kRunningLights), isTrue);
  });

  test('All lights off is never undone before the next transition', () async {
    final r = Rig(dark: true);
    await r.tick();
    expect((r.on(kLowBeams), r.on(kRunningLights)), (true, true));
    await r.b.accessories.allLightsOff();
    r.auto.manualAllOff();
    for (var i = 0; i < 12; i++) {
      await r.tick(const Duration(minutes: 5));
    }
    expect((r.on(kLowBeams), r.on(kRunningLights)), (false, false));
    // A short box drop (a USB glitch, not key-off) changes nothing.
    r.b.put({Keys.relayLink: 'offline'});
    await r.tick(const Duration(seconds: 5));
    r.b.put({Keys.relayLink: 'ready'});
    await r.tick(const Duration(seconds: 5));
    expect((r.on(kLowBeams), r.on(kRunningLights)), (false, false));
  });

  test('a box restart is not a manual change', () async {
    final r = Rig();
    await r.tick();
    // The box drops for a few seconds and comes back with every relay off.
    r.b.put({Keys.relayLink: 'offline'});
    await r.tick(const Duration(seconds: 3));
    r.b.put({...relayReady()});
    await r.tick(const Duration(seconds: 3));
    expect(r.auto.paused(kRunningLights), isFalse);
    expect(r.on(kRunningLights), isTrue, reason: 'still wanted: back on');
  });

  test('SunDarkness: dark at night, light at noon, the next change ahead', () {
    // Fernandina Beach, FL.
    final d = SunDarkness(() => const SkyFix(30.67, -81.46));
    final noon = DateTime.utc(2026, 10, 27, 17);
    final midnight = DateTime.utc(2026, 10, 28, 5);
    expect(d.isDark(noon), isFalse);
    expect(d.isDark(midnight), isTrue);
    final next = d.nextChange(noon)!;
    expect(next.isAfter(noon), isTrue);
    expect(next.difference(noon), lessThan(const Duration(hours: 12)));
    expect(SunDarkness(() => null).isDark(noon), isNull);
  });

  group('in the app', () {
    testWidgets('status lines, the paused state and the Automatic dialog',
        (tester) async {
      final b = Rig.relayBack();
      b.admin.setStatus(readyRelay());
      final dark = FakeDark()
        ..value = false
        ..next = DateTime(2026, 10, 17, 18, 41);
      final c = await pumpDash(
          tester,
          controllerFor(b,
              app: kLightingAppId,
              lightingAuto: LightingAutoSettings.memory(),
              darkness: dark));
      await tester.pump();
      expect(b.accessories.calls, contains('set light.running true'),
          reason: 'DRL at key-on');
      expect(
          tester
              .widget<Text>(find.byKey(const Key('lighting.auto.status')))
              .data,
          'Auto: headlights on at 6:41 pm\nAuto: running lights on with the key');
      // The owner turns the running lights off: paused until key-on.
      await tester.pump(const Duration(milliseconds: 600));
      await tester.tap(find.byKey(const Key('lighting.tile.light.running')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(
          tester
              .widget<Text>(find.byKey(const Key('lighting.auto.status')))
              .data,
          contains('Running lights paused until the next key-on'));
      await tester.tap(find.byKey(const Key('lighting.auto.settings')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('lighting.auto.headlights')));
      await tester.pump();
      expect(c.lightingAutoSettings.autoHeadlights, isFalse);
      await tester.tap(find.byKey(const Key('lighting.auto.done')));
      await tester.pumpAndSettle();
      c.dispose();
    });

    testWidgets('Lighting is on the rail only once a box is bound',
        (tester) async {
      final bound = Rig.relayBack()..admin.setStatus(readyRelay());
      var c = await pumpDash(tester, controllerFor(bound));
      expect(find.byKey(const Key('rail.builtin.lighting')), findsOneWidget);
      c.dispose();
      c = await pumpDash(tester, controllerFor(FakeBackend(values: parked())));
      expect(find.byKey(const Key('rail.builtin.lighting')), findsNothing);
      c.dispose();
    });

    test('All lights off pauses the automations', () async {
      final r = Rig(dark: true);
      await r.tick();
      r.auto.manualAllOff();
      expect(automationLines(r.auto).first,
          'Headlights paused until sunrise: you turned them off');
    });
  });
}
