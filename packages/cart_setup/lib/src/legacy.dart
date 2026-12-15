// The setup an existing install already has, read from the bundled cart
// profile and the saved settings it ran with before setups existed. The
// result must describe exactly what that build composed, so the owner's cart
// does not change on the first launch of a build with Cart setup.
import 'setup.dart';

/// What the legacy app had saved, besides the profile.
class LegacySettings {
  const LegacySettings({
    this.relayMode,
    this.relayBound = false,
    this.chargerId,
    this.chargerName,
  });

  /// The relay mode the app ran with (`off`, `sim`, `live`): the saved one,
  /// else the define or head-unit default.
  final String? relayMode;

  /// A relay box identity was remembered (relay store).
  final bool relayBound;

  /// The Lester chosen in Settings (`settings.charger`).
  final String? chargerId;
  final String? chargerName;
}

/// A legacy setup plus anything the migration could not carry over as is.
class LegacySetup {
  const LegacySetup(this.setup, this.notes);
  final CartSetup setup;

  /// Plain-language notes, one per value that was not understood. Empty
  /// for the owner's profile.
  final List<String> notes;
}

/// The setup the legacy build composed from [profile] (the decoded
/// `cart_profile.json`) and [settings]. The legacy build always had the
/// EXCAR and Lester drivers (whatever their source mode), so both are
/// installed; the relay box is installed when it was used or remembered.
LegacySetup setupFromLegacy(Map<String, Object?> profile,
    [LegacySettings settings = const LegacySettings()]) {
  final notes = <String>[];
  final battery = (profile['battery'] as Map<String, Object?>?) ?? const {};
  double d(String k, double or) => (battery[k] as num?)?.toDouble() ?? or;

  final rawChem = battery['chemistry'];
  final chemistry = switch (rawChem) {
    // Missing: the legacy build assumed flooded; keep what it ran with.
    null => Chemistry.flooded,
    final String s => switch (s.toLowerCase()) {
        'flooded' => Chemistry.flooded,
        'agm' => Chemistry.agm,
        'gel' => Chemistry.gel,
        'lithium' || 'lifepo4' || 'li' => Chemistry.lithium,
        _ => Chemistry.unknown,
      },
    _ => Chemistry.unknown,
  };
  if (rawChem != null && chemistry == Chemistry.unknown) {
    notes.add('Pack chemistry "$rawChem" is not one Cart Dash knows; set to '
        'Unknown.');
  }

  const pack = 'main';
  final legacyMonitor =
      (battery['monitor'] as Map<String, Object?>?) ?? const {};
  final monitorKind = legacyMonitor['kind'] as String? ?? 'none';
  final monitor = switch (monitorKind) {
    'none' => const MonitorSetup.none(),
    'bms' || 'shunt' => MonitorSetup(
        kind: MonitorKind.values.byName(monitorKind),
        pack: pack,
        driver: legacyMonitor['driver'] as String?,
        device: legacyMonitor['id'] as String?),
    _ => const MonitorSetup.none(),
  };
  if (!const {'none', 'bms', 'shunt'}.contains(monitorKind)) {
    notes.add('Battery monitor "$monitorKind" is not one Cart Dash knows; '
        'set to None (the legacy build ignored it too).');
  }

  final limits = (profile['limits'] as Map<String, Object?>?) ?? const {};
  final driver = <String, Object?>{
    if (profile['controller'] != null) 'controller': profile['controller'],
    if (profile['inputs'] != null) 'inputs': profile['inputs'],
  };

  final relayUsed = settings.relayMode != null && settings.relayMode != 'off';

  return LegacySetup(
    CartSetup(
      pack: PackSetup(
        id: pack,
        chemistry: chemistry,
        nominalV: d('nominalV', 48),
        ratedAh: d('ratedAh', 220),
        usableFraction: d('usableFraction', .5),
        defaultWhPerMile: d('defaultWhPerMile', 150),
      ),
      controller: ControllerSetup.excar(
        pack: pack,
        // Legacy `invertPackCurrent: true` said the controller reads
        // charge as positive.
        currentSign: limits['invertPackCurrent'] == true
            ? CurrentSign.chargePositive
            : CurrentSign.dischargePositive,
        driver: driver,
      ),
      charger: ChargerSetup(
        kind: ChargerKind.lester,
        pack: pack,
        bleId: settings.chargerId,
        bleName: settings.chargerId == null ? null : settings.chargerName,
      ),
      monitor: monitor,
      relayBox: relayUsed || settings.relayBound
          ? RelayBoxKind.battlemesh
          : RelayBoxKind.none,
      // The head unit model names the signal, not the wiring.
      accWiring: AccWiring.unknown,
    ),
    notes,
  );
}
