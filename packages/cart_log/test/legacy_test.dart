import 'dart:convert';
import 'dart:io';

import 'package:cart_log/cart_log.dart';
import 'package:test/test.dart';
import 'package:vehicle_bus/vehicle_bus.dart';

import 'fixtures/legacy_v1.dart';

/// Sessions recorded before `battery.*` still sum up to what v1 made of
/// them (the numbers in the fixture were captured with the v1 analyzers).
void main() {
  final v1 = jsonDecode(
          File('test/fixtures/legacy_v1_metrics.json').readAsStringSync())
      as Map<String, dynamic>;

  void matchesV1(Map<String, double> got, String name) {
    final want = (v1[name] as Map<String, dynamic>)
        .map((k, v) => MapEntry(k, (v as num).toDouble()));
    expect(got.keys.toSet(), want.keys.toSet(), reason: name);
    for (final e in want.entries) {
      expect(got[e.key], closeTo(e.value, 1e-9), reason: '$name ${e.key}');
    }
  }

  /// What the store would hand the analyzer: only the keys it asks for.
  Map<String, List<SamplePoint>> load(
          Map<String, List<SamplePoint>> all, List<String> keys) =>
      {for (final k in keys) k: all[k] ?? const <SamplePoint>[]};

  test('a v1 charge (charger keys) recomputes to the v1 numbers', () {
    final c = legacyCharge();
    const a = ChargeAnalyzer();
    matchesV1(a.summarize(c.session, load(c.samples, a.inputs)), 'charge');
  });

  test('a v1 trip (pack.*) recomputes to the v1 numbers', () {
    final t = legacyTrip();
    const a = TripAnalyzer();
    matchesV1(a.summarize(t.session, load(t.samples, a.inputs)), 'trip');
  });

  test("with the profile's invertPackCurrent, as v1 applied it", () {
    final t = legacyTrip();
    const a = TripAnalyzer(legacy: LegacyPackMap(invertPackCurrent: true));
    matchesV1(
        a.summarize(t.session, load(t.samples, a.inputs)), 'trip_inverted');
  });

  test('a session that recorded battery.* is read as it is', () {
    final t = legacyTrip();
    // The same trip recorded the v2 way: draw is negative pack current.
    final v2 = {
      for (final e in t.samples.entries)
        if (e.key == Keys.packVoltage)
          Keys.batteryVoltage: e.value
        else if (e.key == Keys.packCurrent)
          Keys.batteryCurrent: [
            for (final p in e.value) SamplePoint(p.at, value: -p.value!)
          ]
        else if (!e.key.startsWith('pack.'))
          e.key: e.value,
      // A stray device key never overrides the pack's own.
      Keys.packCurrent: [SamplePoint(t0, value: 999)],
    };
    const a = TripAnalyzer();
    matchesV1(a.summarize(t.session, load(v2, a.inputs)), 'trip');
  });

  test('charts load the v1 keys too, and resolve them to battery.*', () {
    expect(ChartSpec.charge.storedKeys,
        containsAll([Keys.batteryVoltage, Keys.chargerVolts]));
    expect(ChartSpec.tripVolts.storedKeys, contains(Keys.packCurrent));
    final c = legacyCharge();
    final r = const LegacyPackMap().resolve(
        SessionTypes.charge, load(c.samples, ChartSpec.charge.storedKeys));
    expect(r[Keys.batteryVoltage], same(c.samples[Keys.chargerVolts]));
    expect(r[Keys.batteryStage]!.first.text, 'bulk');
  });
}
