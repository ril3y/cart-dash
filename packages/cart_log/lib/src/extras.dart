import 'package:vehicle_bus/vehicle_bus.dart';

/// The few device keys the session math may read: extras about a device
/// itself, not the pack (docs/specs/2026-10-27-pack-data-model.md). The
/// pack is `battery.*`; these only enrich a summary when present, and
/// nothing is missing when they are not. With [LegacyPackMap], the only
/// place in cart_log that names a device key.
abstract final class ChargerExtras {
  /// The charger's AC line (it is about the charger, not the pack) and
  /// its time-left estimate, recorded beside a charge.
  static const keys = [Keys.chargerAcVolts, Keys.chargerMinutesLeft];

  static const acVolts = Keys.chargerAcVolts;
}
