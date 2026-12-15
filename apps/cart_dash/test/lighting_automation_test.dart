// Lighting's per-light rules over the accessory port, with the clock and the
// darkness injected (no real time). No headlight rules: the cart's own hand
// control switches them (owner, 2026-10-27).
import 'dart:async';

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

/// Running lights on CH1, wired straight (active-high) so the fake's
/// readback is plain; rope lights on CH2.
final kMap = AccessoryMap([
  AccessoryCatalog.config(kRunningLights, const RelayChannel('RELAY_1'))
      .copyWith(activeLow: false),
  AccessoryCatalog.config(kRope, const RelayChannel('RELAY_2')),
]);

const kRope = 'light.rope';

class FakeDarkness implements DarknessSource {
  bool? dark = false;
  @override
  bool? isDark(DateTime now) => dark;
  @override
  DateTime? nextChange(DateTime now) => null;
}

class Rig {
  Rig(
      {AccessoryMap? map,
      Map<String, LightRules> rules = const {},
      DarknessSource? darkness})
      : b = relayBack(),
        settings = LightingAutoSettings.memory(rules: rules),
        darkness = FakeDarkness() {
    b.accessories.map = map ?? kMap;
    auto = LightingAutomation(
        port: () => b.accessories,
        bus: () => b.bus,
        settings: settings,
        darkness: darkness ?? this.darkness,
        clock: () => now);
  }

  static FakeBackend relayBack() =>
      FakeBackend(config: const SourceConfig(relay: RelayMode.sim), values: {
        ...parked(),
        Keys.relayLink: 'ready',
        Keys.accessory(kRunningLights): false,
        Keys.accessory(kRope): false,
      });

  final FakeBackend b;
  final LightingAutoSettings settings;
  final FakeDarkness darkness;
  late final LightingAutomation auto;
  DateTime now = DateTime(2026, 10, 27, 17);

  bool? get running => b.bus.latest(Keys.accessory(kRunningLights))?.asBool;
  bool? get rope => b.bus.latest(Keys.accessory(kRope))?.asBool;
  List<String> get calls => b.accessories.calls;

  Future<void> tick([Duration step = const Duration(seconds: 10)]) async {
    now = now.add(step);
    await auto.tick();
  }

  Future<void> put(Map<String, Object?> values) async {
    b.put(values);
    await tick();
  }

  /// The box away for [away] (key off when 30 s or more), then back with
  /// every relay off.
  Future<void> drop(Duration away) async {
    b.put({Keys.relayLink: 'offline'});
    await tick(const Duration(seconds: 1));
    now = now.add(away);
    b.put({
      Keys.relayLink: 'ready',
      Keys.accessory(kRunningLights): false,
      Keys.accessory(kRope): false,
    });
    await tick(const Duration(seconds: 1));
  }
}

const _ropeDark = {
  kRope: LightRules(on: {LightOn.dark})
};

void main() {
  group('rules', () {
    test(
        'review 2026-12-14 (Codex probe) old lighting tick stops after source shutdown',
        () async {
      final r = Rig(rules: const {
        kRunningLights: LightRules(on: {LightOn.key}),
        kRope: LightRules(on: {LightOn.key}),
      });
      final hold = r.b.accessories.pending = Completer<void>();
      final pending = r.tick();
      expect(r.calls, hasLength(1));
      r.auto.cancelPendingTick();
      hold.complete();
      await pending;
      expect(r.calls, hasLength(1));
    });

    test('default: running lights on at key-on (the first ready)', () async {
      final r = Rig();
      await r.tick();
      expect(r.calls, ['set light.running true']);
      expect(r.running, isTrue);
      expect(automationLines(r.auto), ['Running lights · on with the key']);
    });

    test('default: everything else is manual only', () async {
      final r = Rig();
      r.darkness.dark = true;
      await r.put({Keys.bodyLights: true});
      expect(r.calls, isNot(contains(startsWith('set light.rope'))));
    });

    test('nothing when the light is not on a relay', () async {
      final r = Rig(
          map: AccessoryMap([
        AccessoryCatalog.config(kRope, const RelayChannel('RELAY_2')),
      ]));
      await r.tick();
      expect(r.calls, isEmpty);
    });

    test('never the headlights, even on a relay', () async {
      final r = Rig(map: kSix, rules: {
        'light.low_beam': const LightRules(on: {LightOn.key}),
      });
      await r.tick();
      expect(
          r.auto.switched.map((a) => a.id),
          isNot(
              anyOf(contains('light.low_beam'), contains('light.high_beam'))));
      expect(r.calls, isNot(contains(startsWith('set light.low_beam'))));
    });

    test('no rules: nothing happens', () async {
      final r = Rig(rules: {kRunningLights: LightRules.none});
      await r.tick();
      expect(r.calls, isEmpty);
      expect(automationLines(r.auto), isEmpty);
    });

    test('charging turns the running lights off, unplugging back on', () async {
      final r = Rig();
      await r.tick();
      expect(r.running, isTrue);
      await r.put({Keys.chargerAcPresent: true, Keys.chargerCharging: true});
      expect(r.running, isFalse);
      expect(automationLines(r.auto), ['Running lights · off while charging']);
      // Charge done, still plugged in: still off.
      await r.put({Keys.chargerCharging: false});
      expect(r.running, isFalse);
      await r.put({Keys.chargerAcPresent: false});
      expect(r.running, isTrue);
      expect(r.calls, [
        'set light.running true',
        'set light.running false',
        'set light.running true',
      ]);
    });

    test(
        'review 2026-12-14 (Codex probe) charging pack overrides absent charger readings',
        () async {
      final r = Rig();
      r.b.put({
        Keys.chargerAcPresent: null,
        Keys.chargerCharging: null,
        Keys.batteryPlugged: null,
        Keys.batteryState: 'charging'
      }, updatePack: false);
      await r.tick();
      expect(r.auto.inputs!.charging, isTrue);
      expect(r.calls, isEmpty);
      expect(automationLines(r.auto), ['Running lights · off while charging']);
    });

    test(
        'review 2026-12-14 (Codex probe) unknown plug status defers on rules until confirmed unplugged',
        () async {
      final r = Rig();
      r.b.put({Keys.batteryPlugged: false, Keys.batteryState: 'resting'},
          stale: {Keys.batteryPlugged}, updatePack: false);
      await r.tick();
      expect(r.auto.inputs!.charging, isNull);
      expect(automationLines(r.auto),
          ['Running lights · charge status unavailable']);
      expect(r.calls, isEmpty);
      await r.put({Keys.batteryPlugged: false});
      expect(r.auto.inputs!.charging, isFalse);
      expect(r.running, isTrue);
    });

    test('on with the headlights (ILL)', () async {
      final r = Rig(rules: {
        kRope: const LightRules(on: {LightOn.headlights})
      });
      await r.put({Keys.bodyLights: true});
      expect(r.rope, isTrue);
      expect(automationLines(r.auto),
          contains('Rope lights · on with the headlights'));
      await r.put({Keys.bodyLights: false});
      expect(r.rope, isFalse);
    });

    test('on after dark (dusk to dawn)', () async {
      final r = Rig(rules: _ropeDark);
      await r.tick();
      expect(r.rope, isFalse);
      expect(r.calls, isNot(contains('set light.rope true')));
      r.darkness.dark = true;
      await r.tick();
      expect(r.rope, isTrue);
      expect(automationLines(r.auto), contains('Rope lights · on after dark'));
      r.darkness.dark = false;
      await r.tick();
      expect(r.rope, isFalse);
    });

    test('dusk and dawn from the sun where the cart is', () async {
      // Charleston, SC; civil dusk about 22:55 UTC, dawn about 11:05 UTC.
      final r = Rig(
          rules: _ropeDark,
          darkness: SunDarkness(() => const SkyFix(32.78, -79.93)));
      r.now = DateTime.utc(2026, 10, 27, 20);
      await r.tick(Duration.zero);
      expect(r.rope, isFalse, reason: 'afternoon');
      r.now = DateTime.utc(2026, 10, 27, 23, 30);
      await r.tick(Duration.zero);
      expect(r.rope, isTrue, reason: 'after civil dusk');
      expect(automationLines(r.auto), contains('Rope lights · on after dark'));
      r.now = DateTime.utc(2026, 10, 28, 12);
      await r.tick(Duration.zero);
      expect(r.rope, isFalse, reason: 'after civil dawn');
    });

    test('inverted running lights (NC) go off while charging', () async {
      // The shipped map: CH1 inverted, so "off" energises the coil.
      final r = Rig(map: AccessoryMap.defaults);
      await r.tick();
      expect(r.running, isTrue);
      await r.put({Keys.chargerAcPresent: true});
      expect(r.running, isFalse, reason: 'the lamp, not the coil');
      expect(r.b.accessories.calls.last, 'set light.running false');
      await r.put({Keys.chargerAcPresent: false});
      expect(r.running, isTrue);
    });

    test('no position yet: not dark', () async {
      final r = Rig(rules: _ropeDark);
      r.darkness.dark = null;
      await r.tick();
      expect(r.rope, isFalse);
    });

    test('Off wins over On', () async {
      final r = Rig(rules: {
        kRunningLights:
            const LightRules(on: {LightOn.key}, off: {LightOff.headlightsOff}),
        kRope: const LightRules(on: {LightOn.dark}, off: {LightOff.charging}),
      });
      r.darkness.dark = true;
      r.b.put({Keys.bodyLights: false, Keys.chargerAcPresent: true});
      await r.tick();
      expect(r.running, isFalse, reason: 'headlights off wins over key on');
      expect(r.rope, isFalse, reason: 'charging wins over dark');
      expect(automationLines(r.auto), [
        'Running lights · off while the headlights are off',
        'Rope lights · off while charging',
      ]);
      await r.put({Keys.bodyLights: true, Keys.chargerAcPresent: false});
      expect(r.running, isTrue);
      expect(r.rope, isTrue);
    });

    test('headlights not sensed: Headlights off does not hold', () async {
      final r = Rig(rules: {
        kRunningLights:
            const LightRules(on: {LightOn.key}, off: {LightOff.headlightsOff}),
      });
      r.b.put({Keys.bodyLights: false}, stale: {Keys.bodyLights});
      await r.tick();
      expect(r.running, isTrue);
    });
  });

  group('overrides', () {
    test('a manual change wins until one of its inputs changes', () async {
      final r = Rig(rules: _ropeDark);
      await r.tick();
      // On by hand in daylight: left on.
      await r.b.accessories.set(kRope, on: true);
      await r.tick();
      expect(r.auto.isManual(kRope), isTrue);
      expect(automationLines(r.auto), contains('Rope lights · manual for now'));
      await r.tick(const Duration(hours: 1));
      expect(r.rope, isTrue);
      // An input it does not read changes: still the owner's.
      await r.put({Keys.bodyLights: true, Keys.chargerAcPresent: true});
      expect(r.rope, isTrue);
      // Dusk: the rules again (on); dawn: off.
      r.darkness.dark = true;
      await r.tick();
      expect(r.auto.isManual(kRope), isFalse);
      expect(r.rope, isTrue);
      r.darkness.dark = false;
      await r.tick();
      expect(r.rope, isFalse);
    });

    test('running lights off by hand stay off until plugged in or key-on',
        () async {
      final r = Rig();
      await r.tick();
      await r.b.accessories.set(kRunningLights, on: false);
      await r.tick();
      await r.tick(const Duration(hours: 2));
      expect(r.running, isFalse, reason: 'not relit');
      await r.drop(const Duration(minutes: 5));
      expect(r.auto.isManual(kRunningLights), isFalse);
      expect(r.running, isTrue);
    });

    test('All lights off holds every light off until the next key-on',
        () async {
      final r = Rig(rules: {..._ropeDark});
      r.darkness.dark = true;
      await r.tick();
      expect(r.running, isTrue);
      expect(r.rope, isTrue);
      await r.b.accessories.allLightsOff();
      r.auto.manualAllOff();
      expect(automationLines(r.auto), ['All lights off until the next key-on']);
      // Every input changes; nothing relights.
      for (var i = 0; i < 6; i++) {
        r.darkness.dark = i.isOdd;
        await r.put({Keys.chargerAcPresent: i.isEven});
      }
      await r.put({Keys.chargerAcPresent: false});
      expect(r.running, isFalse);
      expect(r.rope, isFalse);
      // A short box drop (a USB glitch, not key-off) changes nothing.
      await r.drop(const Duration(seconds: 5));
      expect(r.running, isFalse);
      expect(r.auto.held, isTrue);
      // Key off and on: the rules again.
      await r.drop(const Duration(minutes: 5));
      expect(r.auto.held, isFalse);
      expect(r.running, isTrue);
      expect(r.rope, isTrue);
    });

    test('a short drop with the relays reset is not a manual change', () async {
      final r = Rig();
      await r.tick();
      await r.drop(const Duration(seconds: 3));
      expect(r.auto.isManual(kRunningLights), isFalse);
      expect(r.running, isTrue, reason: 'still wanted: back on');
    });
  });

  test('rules round-trip through JSON', () {
    const rules =
        LightRules(on: {LightOn.dark, LightOn.key}, off: {LightOff.charging});
    expect(LightRules.fromJson(rules.toJson()), rules);
    expect(
        LightRules.fromJson({
          'on': ['nope'],
          'off': 3
        }),
        LightRules.none);
    expect(LightingAutoSettings.memory().rulesFor(kRunningLights),
        const LightRules(on: {LightOn.key}, off: {LightOff.charging}));
    expect(LightingAutoSettings.memory().rulesFor(kRope), LightRules.none);
  });

  group('in the app', () {
    testWidgets('status line, a manual change and the Automatic dialog',
        (tester) async {
      final b = Rig.relayBack();
      b.accessories.map = kMap;
      b.admin.setStatus(readyRelay());
      final c = await pumpDash(
          tester,
          controllerFor(b,
              app: kLightingAppId,
              lightingAuto: LightingAutoSettings.memory(),
              darkness: FakeDarkness()));
      await tester.pump();
      expect(b.accessories.calls, contains('set light.running true'),
          reason: 'on with the key');
      String status() => tester
          .widget<Text>(find.byKey(const Key('lighting.auto.status')))
          .data!;
      expect(status(), 'Running lights · on with the key');
      await tester.pump(const Duration(milliseconds: 600));
      await tester.tap(find.byKey(const Key('lighting.tile.light.running')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(status(), 'Running lights · manual for now');
      await tester.tap(find.byKey(const Key('lighting.auto.settings')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('lighting.auto.light.rope.dark')));
      await tester.pump();
      expect(c.lightingAutoSettings.rulesFor(kRope),
          const LightRules(on: {LightOn.dark}));
      await tester
          .tap(find.byKey(const Key('lighting.auto.light.running.charging')));
      await tester.pump();
      expect(c.lightingAutoSettings.rulesFor(kRunningLights),
          const LightRules(on: {LightOn.key}));
      await tester.tap(find.byKey(const Key('lighting.auto.done')));
      await tester.pumpAndSettle();
      c.dispose();
    });

    testWidgets('Lighting is on the rail only once a box is in use',
        (tester) async {
      final bound = Rig.relayBack()..admin.setStatus(readyRelay());
      var c = await pumpDash(tester, controllerFor(bound));
      expect(find.byKey(const Key('rail.builtin.lighting')), findsOneWidget);
      c.dispose();
      c = await pumpDash(tester, controllerFor(FakeBackend(values: parked())));
      expect(find.byKey(const Key('rail.builtin.lighting')), findsNothing);
      c.dispose();
    });
  });
}
