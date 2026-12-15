import 'package:cart_setup/cart_setup.dart';

/// The current factory can rebuild the pack model on the parked cart. The
/// hardware selector in slice 3c will supply its own compatibility check
/// when it can compose the requested cable, device bindings and ACC input.
String? packSetupCompatibility(CartSetup current, CartSetup candidate) {
  const needsComposition = {
    SetupChange.controller,
    SetupChange.controllerDriver,
    SetupChange.charger,
    SetupChange.monitor,
    SetupChange.relayBox,
    SetupChange.accWiring,
  };
  final unsupported =
      classifySetupChange(current, candidate).intersection(needsComposition);
  if (current.charger.kind == ChargerKind.lester &&
      candidate.charger.kind == ChargerKind.lester &&
      current.charger.pack == candidate.charger.pack) {
    unsupported.remove(SetupChange.charger);
  }
  return unsupported.isEmpty
      ? null
      : 'This build cannot activate changes to ${unsupported.map((c) => c.name).join(', ')}.';
}
