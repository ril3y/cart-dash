// The dash's one SOC from the battery source, and the profile's battery
// block (docs/specs/2026-10-27-battery-sources.md).
import 'dart:convert';

import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/apps/battery_app.dart';
import 'package:cart_dash/src/builtins.dart';
import 'package:cart_dash/src/bus_model.dart';
import 'package:cart_dash/src/cart_profile.dart';
import 'package:cart_dash/src/dash_controller.dart';
import 'package:cart_dash/src/registry.dart';
import 'package:cart_dash/src/settings.dart';
import 'package:cart_dash/src/trip/trip_tracker.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

void main() {
  group('displaySoc', () {
    late VehicleBus bus;
    late BusWriter w;
    final at = DateTime(2026, 10, 27, 9);
    void put(String k, Object v, {String source = 't'}) =>
        w.put(k, v, quality: SignalQuality.live, source: source, at: at);

    setUp(() {
      bus = VehicleBus();
      w = bus.claimWriter();
    });

    test('the battery source wins over the charger and the controller', () {
      put(Keys.packSocPct, 42);
      put(Keys.chargerCharging, true);
      put(Keys.chargerSocPct, 80);
      put(Keys.batterySocPct, 63.4);
      final m = BusModel(bus);
      expect(m.displaySoc.value, 63.4);
      m.dispose();
    });

    test("without one (or stale), the controller's; never the charger's", () {
      put(Keys.packSocPct, 42);
      put(Keys.chargerCharging, true);
      put(Keys.chargerAcPresent, true);
      put(Keys.chargerSocPct, 100);
      var m = BusModel(bus);
      expect(m.displaySoc.value, 42,
          reason: 'the Lester says 100 from plug-in (2026-12-14)');
      m.dispose();
      put(Keys.batterySocPct, 63.4);
      w.markStale(namespace: Namespace.battery);
      m = BusModel(bus);
      expect(m.displaySoc.value, 42);
      m.dispose();
    });
  });

  group('unknown chemistry: the controller percentage never stands in', () {
    final at = DateTime(2026, 10, 27, 9);

    CartProfile unknownProfile() {
      final j = jsonDecode(loadProfileJson()) as Map<String, dynamic>;
      (j['battery'] as Map<String, dynamic>)['chemistry'] = 'unknown';
      return CartProfile.fromJson(j);
    }

    test('nothing to show, and no SOC into the trip meter', () {
      final bus = VehicleBus();
      final w = bus.claimWriter();
      w.put(Keys.packSocPct, 80,
          quality: SignalQuality.live, source: 'excar', at: at);
      final known = BusModel(bus);
      expect(known.displaySoc.value, 80);
      known.dispose();
      final m = BusModel(bus, controllerSocFallback: false);
      expect(m.displaySoc.value, isNull);
      expect(m.number(Keys.packSocPct), 80,
          reason: 'the raw reading stays for the Controller app');
      expect(tripSampleFrom(m, unknownProfile(), at).socPct, isNull);
      // A measured SOC is still shown.
      w.put(Keys.batterySocPct, 55,
          quality: SignalQuality.live, source: 'battery.estimate', at: at);
      w.put(Keys.batterySocSource, 'bms',
          quality: SignalQuality.live, source: 'battery.estimate', at: at);
      final m2 = BusModel(bus, controllerSocFallback: false);
      expect(m2.displaySoc.value, 55);
      m.dispose();
      m2.dispose();
    });

    test('the dash sets it from the cart profile', () {
      expect(unknownProfile().battery.chemistry, PackChemistry.unknown);
      DashController make(CartProfile p) => DashController(
          backend: FakeBackend(),
          settings: DashSettings.memory(),
          registry: AppRegistry.memory(builtInApps()),
          profile: p,
          clock: () => at);
      final unknown = make(unknownProfile());
      expect(unknown.bus.controllerSocFallback, isFalse);
      unknown.dispose();
      final owner = make(loadProfile());
      expect(owner.bus.controllerSocFallback, isTrue);
      owner.dispose();
    });
  });

  group('socBacked', () {
    late VehicleBus bus;
    late BusWriter w;
    final at = DateTime(2026, 10, 27, 9);
    void put(String k, Object v) =>
        w.put(k, v, quality: SignalQuality.live, source: 't', at: at);

    setUp(() {
      bus = VehicleBus();
      w = bus.claimWriter();
      put(Keys.batterySocPct, 63.4);
      put(Keys.batterySocSource, 'estimate');
    });

    test('an estimate with nothing feeding it is not backed', () {
      final m = BusModel(bus);
      expect(m.socBacked, isFalse);
      m.dispose();
    });

    test('any device measuring the pack backs it (a BMS, a shunt, ...)', () {
      put(Keys.batteryCurrent, -3.2);
      var m = BusModel(bus);
      expect(m.socBacked, isTrue);
      m.dispose();
      w.markStale(namespace: Namespace.battery);
      put(Keys.batterySocPct, 63.4);
      put(Keys.batterySocSource, 'estimate');
      put(Keys.batteryState, 'charging');
      m = BusModel(bus);
      expect(m.socBacked, isTrue);
      m.dispose();
    });

    test('a measured SOC stands on its own', () {
      put(Keys.batterySocSource, 'bms');
      final m = BusModel(bus);
      expect(m.socBacked, isTrue);
      m.dispose();
    });
  });

  group('profile battery block', () {
    test("the bundled profile: the owner's flooded pack, no monitor", () {
      final b = loadProfile().battery;
      expect(b.chemistry, PackChemistry.flooded);
      expect(b.ratedAh, 220);
      expect(b.monitor.kind, 'none');
      expect(b.monitor.running, 'none');
      final m = b.model(invertCurrent: true);
      expect(m.ahPerPct, closeTo(1.1, 1e-9));
      expect(m.invertCurrent, isTrue);
    });

    test('a lithium pack with a BMS not built yet runs the estimate', () {
      final j = jsonDecode(loadProfileJson()) as Map<String, dynamic>;
      j['battery'] = {
        'chemistry': 'lithium',
        'nominalV': 51.2,
        'ratedAh': 105,
        'usableFraction': .9,
        'monitor': {'kind': 'bms', 'driver': 'jbd', 'id': 'AA:BB'},
      };
      final b = CartProfile.parse(jsonEncode(j)).battery;
      expect(b.chemistry, PackChemistry.lithium);
      expect(b.monitor.driver, 'jbd');
      expect(b.monitor.running, 'none');
    });

    test('a profile without the new fields keeps the old defaults', () {
      final j = jsonDecode(loadProfileJson()) as Map<String, dynamic>;
      j['battery'] = {'ratedAh': 220};
      final b = CartProfile.parse(jsonEncode(j)).battery;
      expect(b.chemistry, PackChemistry.flooded);
      expect(b.monitor.kind, 'none');
    });
  });

  test('the Battery line says where the SOC comes from', () {
    expect(
        SocBasisLine.text(
            soc: 88.4, source: 'estimate', anchor: 'full', ahOut: 18),
        '88 % · Estimate · 18.0 Ah out since the last full charge');
    expect(
        SocBasisLine.text(soc: 61, source: 'bms'), "61 % · The battery's BMS");
    expect(SocBasisLine.text(soc: 50, source: 'estimate', anchor: 'controller'),
        contains('exact after the next full charge'));
  });
}
