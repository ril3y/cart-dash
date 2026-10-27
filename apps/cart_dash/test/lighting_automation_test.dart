// Lighting's automation: daytime running lights over the accessory port,
// with the clock injected (no real time). No auto headlights: the cart's own
// hand control switches them (owner, 2026-10-27).
import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/apps/lighting_app.dart';
import 'package:cart_dash/src/dash_controller.dart';
import 'package:cart_dash/src/lighting/lighting_auto_settings.dart';
import 'package:cart_dash/src/lighting/lighting_automation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

/// Running lights on CH1, wired straight (active-high) so the fake's
/// readback is plain.
final kMap = AccessoryMap([
  AccessoryCatalog.config(kRunningLights, const RelayChannel('RELAY_1'))
      .copyWith(activeLow: false),
  AccessoryCatalog.config('light.rope', const RelayChannel('RELAY_2')),
]);

class Rig {
  Rig({AccessoryMap? map, LightingAutoSettings? settings})
      : b = relayBack(),
        settings = settings ?? LightingAutoSettings.memory() {
    b.accessories.map = map ?? kMap;
    auto = LightingAutomation(
        port: () => b.accessories,
        bus: () => b.bus,
        settings: this.settings,
        clock: () => now);
  }

  static FakeBackend relayBack() =>
      FakeBackend(config: const SourceConfig(relay: RelayMode.sim), values: {
        ...parked(),
        Keys.relayLink: 'ready',
        Keys.accessory(kRunningLights): false,
        Keys.accessory('light.rope'): false,
      });

  final FakeBackend b;
  final LightingAutoSettings settings;
  late final LightingAutomation auto;
  DateTime now = DateTime(2026, 10, 27, 17);

  bool? get running => b.bus.latest(Keys.accessory(kRunningLights))?.asBool;
  List<String> get calls => b.accessories.calls;

  Future<void> tick([Duration step = const Duration(seconds: 10)]) async {
    now = now.add(step);
    await auto.tick();
  }

  /// The box away for [away] (key off when 30 s or more), then back with
  /// every relay off.
  Future<void> drop(Duration away) async {
    b.put({Keys.relayLink: 'offline'});
    await tick(const Duration(seconds: 1));
    now = now.add(away);
    b.put({Keys.relayLink: 'ready', Keys.accessory(kRunningLights): false});
    await tick(const Duration(seconds: 1));
  }
}

void main() {
  test('daytime running lights on at key-on (the first ready)', () async {
    final r = Rig();
    await r.tick();
    expect(r.calls, ['set light.running true']);
    expect(r.running, isTrue);
  });

  test('nothing when running lights are not mapped', () async {
    final r = Rig(
        map: AccessoryMap([
      AccessoryCatalog.config('light.rope', const RelayChannel('RELAY_2')),
    ]));
    await r.tick();
    expect(r.calls, isEmpty);
    expect(r.auto.runningLightsOn, isFalse);
  });

  test('switched off by the owner: nothing happens', () async {
    final r = Rig(settings: LightingAutoSettings.memory(runningLights: false));
    await r.tick();
    expect(r.calls, isEmpty);
  });

  test('a manual change holds until the next key-on', () async {
    final r = Rig();
    await r.tick();
    await r.b.accessories.set(kRunningLights, on: false);
    await r.tick();
    expect(r.auto.paused, isTrue);
    await r.tick(const Duration(hours: 2));
    expect(r.running, isFalse, reason: 'not relit');
    await r.drop(const Duration(minutes: 5));
    expect(r.auto.paused, isFalse);
    expect(r.running, isTrue);
  });

  test('All lights off is never undone before the next key-on', () async {
    final r = Rig();
    await r.tick();
    await r.b.accessories.allLightsOff();
    r.auto.manualAllOff();
    for (var i = 0; i < 12; i++) {
      await r.tick(const Duration(minutes: 5));
    }
    expect(r.running, isFalse);
    // A short box drop (a USB glitch, not key-off) changes nothing.
    await r.drop(const Duration(seconds: 5));
    expect(r.running, isFalse);
    expect(r.auto.paused, isTrue);
  });

  test('a short drop with the relays reset is not a manual change', () async {
    final r = Rig();
    await r.tick();
    await r.drop(const Duration(seconds: 3));
    expect(r.auto.paused, isFalse);
    expect(r.running, isTrue, reason: 'still wanted: back on');
  });

  group('in the app', () {
    testWidgets('status line, the paused state and the Automatic dialog',
        (tester) async {
      final b = Rig.relayBack();
      b.accessories.map = kMap;
      b.admin.setStatus(readyRelay());
      final c = await pumpDash(
          tester,
          controllerFor(b,
              app: kLightingAppId,
              lightingAuto: LightingAutoSettings.memory()));
      await tester.pump();
      expect(b.accessories.calls, contains('set light.running true'),
          reason: 'DRL at key-on');
      expect(
          tester
              .widget<Text>(find.byKey(const Key('lighting.auto.status')))
              .data,
          'Auto: running lights on with the key');
      await tester.pump(const Duration(milliseconds: 600));
      await tester.tap(find.byKey(const Key('lighting.tile.light.running')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(
          tester
              .widget<Text>(find.byKey(const Key('lighting.auto.status')))
              .data,
          'Running lights paused until the next key-on');
      await tester.tap(find.byKey(const Key('lighting.auto.settings')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('lighting.auto.drl')));
      await tester.pump();
      expect(c.lightingAutoSettings.runningLights, isFalse);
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

    test('All lights off pauses the running lights', () async {
      final r = Rig();
      await r.tick();
      r.auto.manualAllOff();
      expect(automationLines(r.auto).single,
          'Running lights paused until the next key-on');
    });
  });
}
