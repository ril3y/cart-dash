import 'package:cart_core/cart_core.dart';

import '../bus_model.dart';

/// Why an active controller alarm is expected in the cart's current state,
/// or null when it is not. An expected alarm stays listed in Faults (with
/// this reason) but does not raise the status-bar alert, so the alert keeps
/// meaning "something needs a look".
///
/// Matched on the fault table's name, not the code, because codes differ
/// between firmware tables. No catalog, no match: unknown alarms always alert.
String? alarmExpectedReason(FaultInfo? info, BusModel bus) {
  if (info == null) return null;
  final charging = (bus.flag(Keys.chargerCharging) ?? false) ||
      (bus.flag(Keys.chargerAcPresent) ?? false);
  // Over-voltage cutback only limits regen braking, and regen only happens
  // while moving. The charger lifts a lead-acid pack past the controller's
  // threshold (BatOVVDegradeVolt0/1 on the owner's cart: 56.6 / 59.04 V)
  // near the end of every charge, and the pack stays there for a while
  // after; parked, the alarm costs nothing. (Charger state alone is not
  // enough: after an app restart it is unknown until the charger
  // reconnects.)
  if (!RegExp(r'over\s*voltage\s*cut', caseSensitive: false)
      .hasMatch(info.name)) {
    return null;
  }
  if (charging) {
    return 'Expected while charging: the charger raises the pack voltage '
        'above the level where the controller limits regen braking. It '
        'clears when the charge ends.';
  }
  if (!bus.moving) {
    return 'Not a concern while stopped: it only limits regen braking, '
        'which happens while driving. A freshly charged pack sits above the '
        'limit until it settles or the cart is driven.';
  }
  return null;
}

/// Active alarm codes that are not expected right now.
List<int> unexpectedAlarms(BusModel bus, FaultCatalog? catalog) => [
      for (final c in bus.list(Keys.alarmCodes))
        if (alarmExpectedReason(catalog?[c as int], bus) == null) c as int,
    ];
