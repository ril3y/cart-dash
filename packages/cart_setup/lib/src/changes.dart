// What an edit to the setup changes, so Apply knows what to restart and
// what earlier conclusions no longer hold. A physical pack replacement is
// never inferred from a diff: it is its own explicit action, because the
// same numbers can describe a new pack.
import 'setup.dart';

/// One kind of difference between two setups.
enum SetupChange {
  /// The pack's name. Nothing resets.
  packLabel(restartsLinks: false, invalidatesPackAnchors: false),

  /// Usable share (the reserve). The usable range and the displayed
  /// percentage are reprojected from the physical charge.
  packReserve(restartsLinks: false, invalidatesPackAnchors: false),

  /// The Wh/mi range basis. A projection only.
  packWhPerMile(restartsLinks: false, invalidatesPackAnchors: false),

  /// Rated Ah, nominal volts or series cells: a calibration fix on the same
  /// pack. Physical history stays; capacity-derived conclusions do not.
  packCapacity(restartsLinks: true, invalidatesPackAnchors: true),

  /// A chemistry correction on the same pack (a replacement is separate).
  /// Rest and full anchors, learned capacity and pending charge state built
  /// on the old chemistry are dropped.
  packChemistry(restartsLinks: true, invalidatesPackAnchors: true),

  /// The controller's current sign: earlier signed readings meant the
  /// opposite, so charge anchors from them are dropped.
  currentSign(restartsLinks: true, invalidatesPackAnchors: true),

  /// Controller kind or cable. A new target for the controller link.
  controller(restartsLinks: true, invalidatesPackAnchors: false),

  /// The controller driver's own settings (EXCAR inputs).
  controllerDriver(restartsLinks: true, invalidatesPackAnchors: false),

  /// Charger kind or its Bluetooth device.
  charger(restartsLinks: true, invalidatesPackAnchors: false),

  /// Only the charger's shown Bluetooth name. Cosmetic.
  chargerName(restartsLinks: false, invalidatesPackAnchors: false),

  /// Battery monitor kind or device.
  monitor(restartsLinks: true, invalidatesPackAnchors: false),

  /// Relay box installed or not.
  relayBox(restartsLinks: true, invalidatesPackAnchors: false),

  /// Whether ACC follows the key.
  accWiring(restartsLinks: false, invalidatesPackAnchors: false);

  const SetupChange(
      {required this.restartsLinks, required this.invalidatesPackAnchors});

  /// Applying it restarts device links (so only while parked).
  final bool restartsLinks;

  /// Saved charge anchors and conclusions about the pack no longer hold.
  final bool invalidatesPackAnchors;

  /// Changes a hardware target: Apply asks before switching.
  bool get changesTarget =>
      this == controller ||
      this == charger ||
      this == monitor ||
      this == relayBox;
}

/// Every kind of change from [before] to [after]; empty when equal.
Set<SetupChange> classifySetupChange(CartSetup before, CartSetup after) {
  final out = <SetupChange>{};
  final a = before.pack, b = after.pack;
  if (a.label != b.label) out.add(SetupChange.packLabel);
  if (a.usableFraction != b.usableFraction) out.add(SetupChange.packReserve);
  if (a.defaultWhPerMile != b.defaultWhPerMile) {
    out.add(SetupChange.packWhPerMile);
  }
  if (a.ratedAh != b.ratedAh ||
      a.nominalV != b.nominalV ||
      a.seriesCells != b.seriesCells) {
    out.add(SetupChange.packCapacity);
  }
  if (a.chemistry != b.chemistry) out.add(SetupChange.packChemistry);

  final c = before.controller, d = after.controller;
  if (c.kind != d.kind || c.cable != d.cable || c.pack != d.pack) {
    out.add(SetupChange.controller);
  }
  if (c.kind == d.kind &&
      d.kind != ControllerKind.none &&
      c.currentSign != d.currentSign) {
    out.add(SetupChange.currentSign);
  }
  // A new controller kind replaces its driver settings wholesale; that is
  // the controller change, not a second one.
  if (c.kind == d.kind && !_jsonEqual(c.driver, d.driver)) {
    out.add(SetupChange.controllerDriver);
  }

  final e = before.charger, f = after.charger;
  if (e.kind != f.kind || e.pack != f.pack || e.bleId != f.bleId) {
    out.add(SetupChange.charger);
  } else if (e.bleName != f.bleName) {
    out.add(SetupChange.chargerName);
  }
  final g = before.monitor, h = after.monitor;
  if (g.kind != h.kind ||
      g.pack != h.pack ||
      g.driver != h.driver ||
      g.device != h.device) {
    out.add(SetupChange.monitor);
  }
  if (before.relayBox != after.relayBox) out.add(SetupChange.relayBox);
  if (before.accWiring != after.accWiring) out.add(SetupChange.accWiring);
  return out;
}

bool _jsonEqual(Object? a, Object? b) {
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final k in a.keys) {
      if (!b.containsKey(k) || !_jsonEqual(a[k], b[k])) return false;
    }
    return true;
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_jsonEqual(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}
