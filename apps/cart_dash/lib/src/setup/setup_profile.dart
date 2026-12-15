import 'package:cart_core/cart_core.dart' show PackChemistry;
import 'package:cart_setup/cart_setup.dart';

import '../cart_profile.dart';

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
    inputs: base.inputs,
    infoSide: base.infoSide,
  );
}
