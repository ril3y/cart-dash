import 'package:cart_log/cart_log.dart';
import 'package:cart_setup/cart_setup.dart';

import 'pack_state_carry.dart';

/// The calibration snapshot for this physical pack epoch.
Map<String, Object?> setupCalibration(CartSetup setup) => {
      'chemistry': setup.pack.chemistry.name,
      'nominalV': setup.pack.nominalV,
      'seriesCells': setup.pack.seriesCells,
      'ratedAh': setup.pack.ratedAh,
      'usableFraction': setup.pack.usableFraction,
      'currentSign': setup.controller.currentSign.name,
    };

/// Loads the app's active configuration from the authoritative log. The
/// first launch records the configuration the old build was running, with
/// its bindings and calibration, before anyone can submit an edit. The
/// editor then starts from exactly that revision even after process death.
///
/// Until the first edit, new range-display defaults can follow an asset
/// update. Physical and calibration changes still need an explicit Apply.
CartSetup loadCartSetup(LogStore store, Map<String, Object?> bundledProfile,
    LegacySettings settings,
    {AccWiring defaultAccWiring = AccWiring.unknown}) {
  // Older builds persisted a blank BLE nickname for an unnamed device.
  // Preserve the identity; empty text is an absent optional field.
  String? present(String? value) =>
      value == null || value.trim().isEmpty ? null : value;
  CartSetup bundled() => _validated(setupFromLegacy(
          bundledProfile,
          LegacySettings(
              relayMode: settings.relayMode,
              relayBound: settings.relayBound,
              chargerId: present(settings.chargerId),
              chargerName: present(settings.chargerName)))
      .setup);
  var saved = store.committedSetup();
  if (saved == null) {
    final first = bundled().copyWith(accWiring: defaultAccWiring);
    if (store is MemoryLogStore) return first;
    try {
      store.commitSetup(
          SetupRequest(
              opId: 'initialize-bundled',
              kind: SetupCommitKind.initialize,
              baseRev: 0,
              setup: first.toJson(),
              calibration: setupCalibration(first)),
          classifyPackSetup);
    } on SetupConflict {
      // A concurrent initializer committed a different first revision.
      if (store.committedSetup() == null) rethrow;
    } on OpIdReused {
      // Two builds may have different bundled data. The file won the race.
      if (store.committedSetup() == null) rethrow;
    }
    saved = store.committedSetup()!;
  }
  var current = _validated(CartSetup.fromJson(saved.setup));
  final history = store.setupEditHistory();
  if (current.accWiring == AccWiring.unknown &&
      defaultAccWiring != AccWiring.unknown &&
      !history.fields.contains(SetupChange.accWiring.name)) {
    current = current.copyWith(accWiring: defaultAccWiring);
    // Existing logs predate head-unit defaults. Keep their earlier receipts
    // intact and record the adoption without treating it as an owner edit.
    store.commitSetup(
        SetupRequest(
            opId: 'seed-acc-${saved.rev}',
            kind: SetupCommitKind.edit,
            baseRev: saved.rev,
            setup: current.toJson(),
            profileDefault: true),
        classifyPackSetup);
  }
  if (history.edited) return current;
  final defaults = bundled().pack;
  return current.copyWith(
      pack: current.pack.copyWith(
          label: defaults.label, defaultWhPerMile: defaults.defaultWhPerMile));
}

CartSetup _validated(CartSetup setup) {
  final issues = validateSetup(setup);
  if (issues.isNotEmpty) throw SetupBlocked(issues.join(', '));
  return setup;
}
