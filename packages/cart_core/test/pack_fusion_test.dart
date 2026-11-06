import 'package:cart_core/cart_core.dart';
import 'package:test/test.dart';

final t0 = DateTime(2026, 11, 6, 9);
DateTime at(num s) => t0.add(Duration(milliseconds: (s * 1000).round()));

void main() {
  late VehicleBus bus;
  late BusWriter w;
  late PushedPackAdapter bms;
  late PackFusion f;

  void put(Map<String, Object?> v, num s,
      {String source = 'excar.live',
      SignalQuality quality = SignalQuality.live}) {
    for (final e in v.entries) {
      w.put(e.key, e.value, quality: quality, source: source, at: at(s));
    }
  }

  void charger(Map<String, Object?> v, num s) =>
      put(v, s, source: 'charger.live');

  Signal? b(String k) => bus.latest(k);
  double? n(String k) => bus.latest(k)?.asDouble;

  setUp(() {
    bus = VehicleBus();
    w = bus.claimWriter();
    bms = PushedPackAdapter(PackRole.bms);
    f = PackFusion(
        bus: bus,
        writer: w,
        adapters: [bms, const ChargerPackAdapter(), ControllerPackAdapter()]);
  });

  group('one sign, once, in the adapter', () {
    test('controller draw (positive on the bus) is negative pack current', () {
      put({Keys.packVoltage: 48.2, Keys.packCurrent: 120.0}, 0);
      f.update(at(0));
      expect(n(Keys.batteryCurrent), -120);
      expect(n(Keys.batteryVoltage), 48.2);
      put({Keys.packCurrent: -30.0}, 1); // regen
      f.update(at(1));
      expect(n(Keys.batteryCurrent), 30);
    });

    test("a charger's output is positive pack current", () {
      charger({
        Keys.chargerCharging: true,
        Keys.chargerAmps: 21.5,
        Keys.chargerVolts: 55.0
      }, 0);
      f.update(at(0));
      expect(n(Keys.batteryCurrent), 21.5);
    });
  });

  group('rank and freshness', () {
    test('controller while not charging; the charger while it charges', () {
      put({Keys.packVoltage: 50.1, Keys.packCurrent: 1.0}, 0);
      charger({
        Keys.chargerCharging: false,
        Keys.chargerAcPresent: true,
        Keys.chargerVolts: 50.4,
        Keys.chargerAmps: 0.0,
      }, 0);
      f.update(at(0));
      expect(b(Keys.batteryVoltage)!.source, 'excar.live');
      expect(n(Keys.batteryCurrent), -1);
      charger({Keys.chargerCharging: true, Keys.chargerAmps: 18.0}, 1);
      f.update(at(1));
      expect(b(Keys.batteryCurrent)!.source, 'charger.live');
      expect(n(Keys.batteryCurrent), 18);
      expect(n(Keys.batteryVoltage), 50.4);
    });

    test('an idle charger is the last resort (controller asleep)', () {
      charger({
        Keys.chargerCharging: false,
        Keys.chargerVolts: 50.6,
        Keys.chargerAmps: 0.0
      }, 0);
      f.update(at(0));
      expect(n(Keys.batteryVoltage), 50.6);
      expect(b(Keys.batteryVoltage)!.source, 'charger.live');
    });

    test('a BMS beats both; once it goes quiet the next one takes over', () {
      put({Keys.packVoltage: 50.1, Keys.packCurrent: 40.0}, 0);
      bms.push(PackReading(
          at: at(0),
          source: 'bms.jbd',
          voltage: 51.9,
          current: -41.2,
          soc: 77,
          socKind: SocKind.measured,
          tempsC: [24, 26.5],
          cellsV: [3.24, 3.25]));
      f.update(at(0));
      expect(n(Keys.batteryVoltage), 51.9);
      expect(n(Keys.batteryCurrent), -41.2);
      expect(b(Keys.batteryCurrent)!.source, 'bms.jbd');
      expect(n(Keys.batteryTempC), 26.5);
      expect(n(Keys.batteryDeviceSocPct), 77);
      expect(b(Keys.batteryDeviceSocKind)!.value, 'measured');
      expect(b(Keys.batteryDeviceSocRole)!.value, 'bms');
      put({Keys.packCurrent: 40.0}, 11);
      f.update(at(11));
      expect(b(Keys.batteryCurrent)!.source, 'excar.live');
      expect(b(Keys.batteryTempC)!.isStale, isTrue,
          reason: 'nobody else has a temperature');
    });

    test('quality is carried; a field nobody has goes stale', () {
      put({Keys.packVoltage: 50.0, Keys.packCurrent: 0.0}, 0,
          quality: SignalQuality.sim, source: 'excar.sim');
      f.update(at(0));
      expect(b(Keys.batteryVoltage)!.quality, SignalQuality.sim);
      w.markStale(source: 'excar.sim');
      f.update(at(1));
      expect(b(Keys.batteryVoltage)!.isStale, isTrue);
      expect(b(Keys.batteryVoltage)!.asDouble, 50, reason: 'last value kept');
      expect(b(Keys.batteryState)!.isStale, isTrue);
    });
  });

  group('battery.state', () {
    test('charging after 10 s above 1 A; resting 10 s after it stops', () {
      for (var s = 0; s <= 9; s++) {
        put({Keys.packCurrent: -15.0}, s);
        f.update(at(s));
      }
      expect(b(Keys.batteryState)!.value, PackStates.resting);
      put({Keys.packCurrent: -15.0}, 10);
      f.update(at(10));
      expect(b(Keys.batteryState)!.value, PackStates.charging);
      for (var s = 11; s <= 20; s++) {
        put({Keys.packCurrent: -.2}, s);
        f.update(at(s));
      }
      expect(b(Keys.batteryState)!.value, PackStates.charging,
          reason: 'a short dip is still the charge');
      put({Keys.packCurrent: -.2}, 21);
      f.update(at(21));
      expect(b(Keys.batteryState)!.value, PackStates.resting);
    });

    test('a charger that still says it charges holds a quiet spell', () {
      for (var s = 0; s <= 10; s++) {
        charger({Keys.chargerCharging: true, Keys.chargerAmps: 12.0}, s);
        f.update(at(s));
      }
      expect(b(Keys.batteryState)!.value, PackStates.charging);
      for (var s = 11; s <= 60; s++) {
        charger({Keys.chargerCharging: true, Keys.chargerAmps: 0.1}, s);
        f.update(at(s));
      }
      expect(b(Keys.batteryState)!.value, PackStates.charging);
      for (var s = 61; s <= 72; s++) {
        charger({Keys.chargerCharging: false, Keys.chargerAmps: 0.0}, s);
        f.update(at(s));
      }
      expect(b(Keys.batteryState)!.value, PackStates.resting);
    });

    test('draw is discharging at once', () {
      put({Keys.packCurrent: 30.0}, 0);
      f.update(at(0));
      expect(b(Keys.batteryState)!.value, PackStates.discharging);
    });

    test('regen while moving is never a charge', () {
      for (var s = 0; s <= 30; s++) {
        put({Keys.packCurrent: -25.0, Keys.speedMph: 12.0}, s);
        f.update(at(s));
      }
      expect(b(Keys.batteryState)!.value, PackStates.resting);
    });

    test("with no current, a device's own charging decides", () {
      charger({Keys.chargerCharging: true, Keys.chargerAcPresent: true}, 0);
      f.update(at(0));
      expect(b(Keys.batteryState)!.value, PackStates.charging);
      expect(b(Keys.batteryState)!.source, 'charger.live');
      expect(b(Keys.batteryPlugged)!.asBool, isTrue);
    });
  });

  group('battery.charge_ah', () {
    test("the device's counter when it has one", () {
      charger({
        Keys.chargerCharging: true,
        Keys.chargerAmps: 20.0,
        Keys.chargerAmpHours: 33.4
      }, 0);
      f.update(at(0));
      expect(n(Keys.batteryChargeAh), 33.4);
      expect(b(Keys.batteryChargeAh)!.source, 'charger.live');
    });

    test('else counted from where the current rose (20 A for 30 min)', () {
      for (var s = 0; s <= 1800; s++) {
        put({Keys.packCurrent: -20.0}, s);
        f.update(at(s));
      }
      expect(n(Keys.batteryChargeAh), closeTo(10, .01));
      expect(b(Keys.batteryChargeAh)!.source, PackFusion.countSource);
    });
  });

  test('device SOC: measured beats estimated; a charger only plugged in', () {
    put({Keys.packSocPct: 87.5, Keys.packCurrent: 0.0}, 0);
    charger({Keys.chargerSocPct: 33.0, Keys.chargerAcPresent: false}, 0);
    f.update(at(0));
    expect(n(Keys.batteryDeviceSocPct), 87.5);
    expect(b(Keys.batteryDeviceSocRole)!.value, 'controller');
    charger({Keys.chargerAcPresent: true}, 1);
    f.update(at(1));
    expect(n(Keys.batteryDeviceSocPct), 33);
    expect(b(Keys.batteryDeviceSocRole)!.value, 'charger');
  });

  group('a lone voltage spike from the controller', () {
    void drive(List<(double, double)> va) {
      for (var i = 0; i < va.length; i++) {
        put({Keys.packVoltage: va[i].$1, Keys.packCurrent: va[i].$2}, i);
        f.update(at(i));
      }
    }

    test('one 40.98 V between 49.97 and 50.07 at 0 A is held back', () {
      final seen = <double>[];
      for (final (i, v) in [49.97, 40.98, 50.07].indexed) {
        put({Keys.packVoltage: v, Keys.packCurrent: 0.0}, i);
        f.update(at(i));
        seen.add(n(Keys.batteryVoltage)!);
      }
      expect(seen, [49.97, 49.97, 50.07]);
    });

    test('a step that repeats is real', () {
      drive([(50.0, 0), (45.0, 0), (45.1, 0)]);
      expect(n(Keys.batteryVoltage), 45.1);
    });

    test('a sag with the load is real at once', () {
      drive([(50.0, 2), (45.5, 150)]);
      expect(n(Keys.batteryVoltage), 45.5);
    });
  });
}
