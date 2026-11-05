// The cart off (key off, head unit on ACC): the controller cable is there
// but the controller is silent. Its figures go blank instead of showing
// the last numbers; the estimate's SOC with them unless the charger feeds
// it (docs/still-to-do.md, "Controller link states").
import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/apps/controller_app.dart' show linkWord;
import 'package:cart_dash/src/bus_model.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

Future<void> tick(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  group('BusModel', () {
    late VehicleBus bus;
    late BusWriter w;
    final at = DateTime(2026, 10, 28, 9);
    void put(Map<String, Object?> m, {bool stale = false}) {
      for (final e in m.entries) {
        w.put(e.key, e.value,
            quality: stale ? SignalQuality.stale : SignalQuality.live,
            source: 'excar.live',
            at: at);
      }
    }

    // Past the BusModel's 5 Hz cap for pack.* / ctrl.*.
    Future<void> flush() =>
        Future<void>.delayed(const Duration(milliseconds: 300));

    setUp(() {
      bus = VehicleBus();
      w = bus.claimWriter();
    });

    Map<String, Object?> driving() => {
          Keys.ctrlLink: 'connected',
          Keys.speedMph: 12.0,
          Keys.packVoltage: 49.8,
          Keys.packSocPct: 80.0,
          Keys.ctrlOdometerKm: 232.8,
          Keys.faultCodes: [17],
          Keys.batterySocPct: 99.0,
          Keys.batterySocSource: 'estimate',
        };

    test('fresh -> stale -> cart off -> reconnect', () async {
      put(driving());
      final m = BusModel(bus);
      expect(m.controller, ControllerState.live);
      expect(m.number(Keys.speedMph), 12.0);
      expect(m.displaySoc.value, 99.0);
      expect(m.displaySoc.stale, isFalse);

      // The reads fail: last values, dimmed (stale), still shown.
      put({
        Keys.speedMph: 12.0,
        Keys.packVoltage: 49.8,
        Keys.packSocPct: 80.0,
      }, stale: true);
      put({Keys.ctrlLink: 'lost'});
      await flush();
      expect(m.controller, ControllerState.stale);
      expect(m.number(Keys.packVoltage), 49.8);
      expect(m.stale(Keys.packVoltage), isTrue);
      expect(m.cartOff, isFalse);
      // Nothing feeds the estimate: it steps back to the controller's
      // (stale) SOC.
      expect(m.displaySoc.value, 80.0);
      expect(m.displaySoc.stale, isTrue);

      // No GETINFO reply: the cart is off. Blank, not the last numbers.
      put({Keys.ctrlLink: 'off'});
      await flush();
      expect(m.controller, ControllerState.cartOff);
      expect(m.cartOff, isTrue);
      expect(m.number(Keys.speedMph), isNull);
      expect(m.number(Keys.packVoltage), isNull);
      expect(m.list(Keys.faultCodes), isEmpty);
      expect(m.displaySoc.value, isNull);
      expect(m.text(Keys.ctrlLink), 'off', reason: 'the link itself shows');
      expect(m.number(Keys.ctrlOdometerKm), 232.8,
          reason: 'the odometer cannot move with the key off');
      expect(m[Keys.packVoltage]!.value, 49.8, reason: 'raw signal kept');

      // Key on: connected and fresh again.
      put(driving());
      await flush();
      expect(m.controller, ControllerState.live);
      expect(m.number(Keys.speedMph), 12.0);
      expect(m.displaySoc.value, 99.0);
      m.dispose();
    });

    test('no cable blanks too', () async {
      put({...driving(), Keys.ctrlLink: 'none'});
      final m = BusModel(bus);
      expect(m.controller, ControllerState.none);
      expect(m.number(Keys.speedMph), isNull);
      expect(m.displaySoc.value, isNull);
      m.dispose();
    });

    test('cart off: a fresh charger keeps the estimate', () {
      put({
        ...driving(),
        Keys.ctrlLink: 'off',
        Keys.chargerAcPresent: true,
        Keys.chargerCharging: true,
      });
      final m = BusModel(bus);
      expect(m.socBacked, isTrue);
      expect(m.displaySoc.value, 99.0);
      expect(m.displaySoc.stale, isFalse);
      m.dispose();
    });

    // On the cart (2026-11-05): key on ACC, charger unplugged, and the
    // stage showed 33 % from the charger's last charge session.
    test("cart off: an unplugged charger's old SOC is not shown", () {
      put({...driving(), Keys.ctrlLink: 'off', Keys.chargerSocPct: 33.0});
      put({Keys.chargerAcPresent: false, Keys.chargerCharging: false},
          stale: true);
      final m = BusModel(bus);
      expect(m.displaySoc.value, isNull);
      m.dispose();
    });

    test('cart off: a BMS or shunt stands on its own', () {
      put({
        ...driving(),
        Keys.ctrlLink: 'off',
        Keys.batterySocSource: 'bms',
      });
      final m = BusModel(bus);
      expect(m.displaySoc.value, 99.0);
      m.dispose();
    });
  });

  test('the Info tab says the link in a word', () {
    expect(linkWord('connected'), 'Connected');
    expect(linkWord('off'), 'Cart off');
    expect(linkWord('none'), 'No cable');
    expect(linkWord(null), isNull);
  });

  for (final night in [false, true]) {
    testWidgets(
        'stage and status bar: cart off, then key on '
        '(${night ? 'night' : 'day'})', (tester) async {
      final b = FakeBackend(values: {
        ...parked(lights: night),
        Keys.ctrlLink: 'off',
        Keys.batterySocPct: 99.0,
        Keys.batterySocSource: 'estimate',
      });
      final c = await pumpDash(tester, controllerFor(b));
      String? soc() =>
          tester.widget<ValueText>(find.byKey(const Key('stage.soc'))).value;

      expect(find.byKey(const Key('stage.cartOff')), findsOneWidget);
      expect(find.byKey(const Key('status.controller')), findsOneWidget);
      expect(find.bySemanticsLabel('Cart off'), findsWidgets);
      expect(soc(), isNull, reason: 'blank, not 99 %');
      expect(find.byKey(const Key('stage.range')), findsNothing);
      // Telltales and the night theme are untouched.
      expect(find.byKey(const Key('status.gear')), findsOneWidget);
      expect(c.bus.lights.value, night);

      b.put({Keys.ctrlLink: 'connected'});
      await tick(tester);
      expect(find.byKey(const Key('stage.cartOff')), findsNothing);
      expect(find.byKey(const Key('status.controller')), findsNothing);
      expect(soc(), '99');
      c.dispose();
    });
  }
}
