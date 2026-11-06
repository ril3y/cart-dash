import 'package:vehicle_bus/vehicle_bus.dart';

import 'model.dart';

/// Sessions recorded before the pack data model (v1, up to db6af96) hold
/// the devices' own keys: a charge the charger's (`charger.volts`, ...), a
/// trip the controller's (`pack.*`). The analyzers and charts read
/// `battery.*`; this fills each `battery.*` series a session did not
/// record from the key v1 used in its place, converted to the pack's
/// convention (docs/specs/2026-10-27-pack-data-model.md, "Stored data").
/// A session that recorded `battery.*` is read as it is.
///
/// With [ChargerExtras], the only place in cart_log that names a device
/// key.
class LegacyPackMap {
  const LegacyPackMap({this.invertPackCurrent = false});

  /// The cart profile's `invertPackCurrent`, for `pack.current` recorded
  /// before it was applied at the source (v1 applied it when summing up,
  /// from the profile as it is now; so does this).
  final bool invertPackCurrent;

  /// Per session type: `battery.*` key → the v1 key in its place.
  static const Map<String, Map<String, String>> sources = {
    SessionTypes.charge: {
      Keys.batteryVoltage: Keys.chargerVolts,
      Keys.batteryCurrent: Keys.chargerAmps,
      Keys.batteryChargeAh: Keys.chargerAmpHours,
      Keys.batteryTempC: Keys.chargerBatteryTempC,
      Keys.batterySocPct: Keys.chargerSocPct,
      Keys.batteryStage: Keys.chargerStage,
    },
    SessionTypes.trip: {
      Keys.batteryVoltage: Keys.packVoltage,
      Keys.batteryCurrent: Keys.packCurrent,
      Keys.batterySocPct: Keys.packSocPct,
    },
  };

  /// [keys] and the v1 keys that stand in for them in a [type] session:
  /// what to load from the store.
  static List<String> withSources(String type, Iterable<String> keys) {
    final map = sources[type] ?? const {};
    return {
      for (final k in keys) ...[k, if (map[k] != null) map[k]!],
    }.toList();
  }

  /// [samples] of a [type] session with each `battery.*` series filled
  /// from its v1 key where it has none (all of a v1 session; the start of
  /// one that was open when the dash was updated). The v1 keys themselves
  /// are left in.
  Map<String, List<SamplePoint>> resolve(
      String type, Map<String, List<SamplePoint>> samples) {
    final map = sources[type];
    if (map == null) return samples;
    final out = Map.of(samples);
    for (final MapEntry(key: k, value: from) in map.entries) {
      final old = samples[from];
      if (old == null || old.isEmpty) continue;
      final v1 =
          from == Keys.packCurrent ? [for (final p in old) _into(p)] : old;
      final own = samples[k] ?? const <SamplePoint>[];
      if (own.isEmpty) {
        out[k] = v1;
        continue;
      }
      // v1 trips already recorded the dash's SOC beside the BDI.
      if (k == Keys.batterySocPct) continue;
      // A session open across the update: v1 up to the first `battery.*`.
      final first = own.first.at;
      final before = [
        for (final p in v1)
          if (p.at.isBefore(first)) p
      ];
      if (before.isNotEmpty) out[k] = [...before, ...own];
    }
    return out;
  }

  /// v1 `pack.current` was draw positive (before the profile's flip);
  /// `battery.current` is positive into the pack.
  SamplePoint _into(SamplePoint p) {
    final v = p.value;
    if (v == null) return p;
    final draw = invertPackCurrent ? -v : v;
    return SamplePoint(p.at, value: -draw, text: p.text);
  }
}
