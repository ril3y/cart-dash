import 'package:cart_core/cart_core.dart' show CartInputs, PackChemistry;
import 'package:cart_setup/cart_setup.dart';

import '../cart_profile.dart';

/// Parse the input map owned by the selected EXCAR. With no override its
/// driver can choose a vendor default after identifying the controller.
CartInputs? setupControllerInputs(ControllerSetup controller, String name) {
  final driver = controller.driver;
  if (controller.kind == ControllerKind.none || driver.isEmpty) return null;
  for (final key in driver.keys) {
    if (key != 'controller' && key != 'inputs') {
      throw FormatException('Unknown EXCAR driver field "$key".');
    }
  }
  if (!driver.containsKey('controller') || !driver.containsKey('inputs')) {
    throw const FormatException(
        'EXCAR driver settings need both controller and inputs.');
  }
  return CartInputs.fromProfile(
      name: name, controller: driver['controller'], inputs: driver['inputs']);
}

/// Use committed pack calibration everywhere that consumes the runtime
/// profile. Appearance and head-unit settings still come from the asset.
CartProfile cartProfileForSetup(CartProfile base, CartSetup setup) {
  final pack = setup.pack, monitor = setup.monitor;
  return CartProfile(
    name: base.name,
    defaultColor: base.defaultColor,
    stage: base.stage,
    side: base.side,
    wordmark: base.wordmark,
    maxDrawKw: base.maxDrawKw,
    maxRegenKw: base.maxRegenKw,
    invertPackCurrent:
        setup.controller.currentSign == CurrentSign.chargePositive,
    battery: PackSpec(
      chemistry: PackChemistry.values.byName(pack.chemistry.name),
      nominalV: pack.nominalV,
      seriesCells: pack.seriesCells,
      ratedAh: pack.ratedAh,
      usableFraction: pack.usableFraction,
      defaultWhPerMile: pack.defaultWhPerMile,
      monitor: BatteryMonitor(
          kind: monitor.kind.name, driver: monitor.driver, id: monitor.device),
    ),
    map: base.map,
    inputs: setupControllerInputs(setup.controller, base.name),
    infoSide: base.infoSide,
  );
}
