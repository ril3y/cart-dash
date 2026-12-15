import 'package:cart_dash/src/bus_model.dart';
import 'package:cart_dash/src/miniapps/vehicle_read_api.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vehicle_bus/vehicle_bus.dart';

/// Builds a [BusModel] with the given values already on the bus (captured by
/// the model's initial snapshot). [stale] marks a key stale.
BusModel busWith(Map<String, Object?> values, {Set<String> stale = const {}}) {
  final bus = VehicleBus();
  final w = bus.claimWriter();
  values.forEach((key, value) {
    w.publish(Signal(
      key: key,
      value: value,
      unit: Keys.spec(key)?.unit,
      quality: stale.contains(key) ? SignalQuality.stale : SignalQuality.sim,
      timestamp: DateTime(2026, 10, 17),
      source: 'test',
    ));
  });
  return BusModel(bus);
}

final _values = {
  Keys.packVoltage: 50.41,
  Keys.packCurrent: 0.0,
  Keys.packSocPct: 96.2,
  Keys.speedMph: 12.0,
  Keys.chargerVolts: 62.4,
};

void main() {
  group('ReadScope grammar', () {
    test('bus.read matches every key', () {
      final s = ReadScope.parse('bus.read');
      expect(s.matches(Keys.packVoltage), isTrue);
      expect(s.matches(Keys.chargerVolts), isTrue);
      expect(s.matches(Keys.speedMph), isTrue);
    });

    test('bus.read.<namespace> matches only that namespace', () {
      final s = ReadScope.parse('bus.read.pack');
      expect(s.matches(Keys.packVoltage), isTrue);
      expect(s.matches(Keys.packSocPct), isTrue);
      expect(s.matches(Keys.speedMph), isFalse);
      expect(s.matches(Keys.chargerVolts), isFalse);
    });

    test('bus.read.<namespace>.<key> matches only the one key', () {
      final s = ReadScope.parse('bus.read.pack.voltage');
      expect(s.matches(Keys.packVoltage), isTrue);
      expect(s.matches(Keys.packCurrent), isFalse);
    });

    test('rejects a write-shaped or unknown scope', () {
      expect(() => ReadScope.parse('bus.write.pack'), throwsFormatException);
      expect(() => ReadScope.parse('bus.read.rocket'), throwsFormatException);
      expect(
          () => ReadScope.parse('bus.read.pack.nope'), throwsFormatException);
    });
  });

  group('VehicleReadApi scoping — an app only sees declared keys', () {
    test('namespace scope: pack keys readable, everything else invisible', () {
      final bus = busWith(_values);
      addTearDown(bus.dispose);
      final api = VehicleReadApi(bus, [ReadScope.parse('bus.read.pack')]);

      // Permitted and present.
      expect(api.permits(Keys.packVoltage), isTrue);
      expect(api.read(Keys.packVoltage)!.text, '50.4 V');
      expect(api.read(Keys.packSocPct)!.text, '96 %');

      // Present on the bus, but NOT declared -> not permitted, not readable.
      expect(api.permits(Keys.speedMph), isFalse);
      expect(api.read(Keys.speedMph), isNull);
      expect(api.permits(Keys.chargerVolts), isFalse);
      expect(api.read(Keys.chargerVolts), isNull);

      // permittedKeys only ever lists declared keys.
      expect(api.permittedKeys, everyElement(startsWith('pack.')));
    });

    test('exact-key scope exposes exactly one key', () {
      final bus = busWith(_values);
      addTearDown(bus.dispose);
      final api =
          VehicleReadApi(bus, [ReadScope.parse('bus.read.pack.voltage')]);
      expect(api.permittedKeys, [Keys.packVoltage]);
      expect(api.read(Keys.packVoltage), isNotNull);
      expect(api.read(Keys.packCurrent), isNull);
    });

    test('no declared scope => nothing is readable', () {
      final bus = busWith(_values);
      addTearDown(bus.dispose);
      final api = VehicleReadApi(bus, const []);
      expect(api.permittedKeys, isEmpty);
      expect(api.read(Keys.packVoltage), isNull);
    });

    test('stale state is carried through, value kept', () {
      final bus = busWith(_values, stale: {Keys.packVoltage});
      addTearDown(bus.dispose);
      final api = VehicleReadApi(bus, [ReadScope.parse('bus.read.pack')]);
      final v = api.read(Keys.packVoltage)!;
      expect(v.stale, isTrue);
      expect(v.present, isTrue);
      expect(v.text, '50.4 V');
    });

    test('an absent-but-permitted key reads as not present with an em dash',
        () {
      final bus = busWith(const {}); // nothing on the bus
      addTearDown(bus.dispose);
      final api = VehicleReadApi(bus, [ReadScope.parse('bus.read')]);
      final v = api.read(Keys.packVoltage)!;
      expect(v.present, isFalse);
      expect(v.value, isNull);
      expect(v.text, '—');
    });
  });

  // The read-only boundary is also structural: VehicleReadApi is the ENTIRE
  // surface a mini-app's data comes from, and it has no write/setter method
  // and no handle to CartCore/ChargerClient/transport. That is enforced at
  // compile time (there is nothing to call); these tests cover the data-level
  // half — a value the app did not declare is never exposed.
}
