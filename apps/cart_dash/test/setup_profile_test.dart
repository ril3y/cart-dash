import 'dart:io';

import 'package:cart_core/cart_core.dart' show PackChemistry;
import 'package:cart_dash/src/cart_profile.dart';
import 'package:cart_dash/src/setup/setup_profile.dart';
import 'package:cart_setup/cart_setup.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the committed pack supplies range, chemistry, series count and sign',
      () {
    final asset =
        CartProfile.parse(File(CartProfile.assetPath).readAsStringSync());
    final setup = CartSetup(
      pack: const PackSetup(
          chemistry: Chemistry.lithium,
          nominalV: 51.2,
          ratedAh: 90,
          usableFraction: .85,
          defaultWhPerMile: 132,
          seriesCells: 15),
      controller: ControllerSetup.excar(
          pack: 'main', currentSign: CurrentSign.chargePositive),
      monitor: const MonitorSetup(
          kind: MonitorKind.bms, pack: 'main', driver: 'test', device: 'b'),
    );
    final profile = cartProfileForSetup(asset, setup);
    final pack =
        profile.battery.model(invertCurrent: profile.invertPackCurrent);
    expect(pack.chemistry, PackChemistry.lithium);
    expect(pack.cells, 15);
    expect(pack.ratedAh, 90);
    expect(pack.nominalV, 51.2);
    expect(pack.usableFraction, .85);
    expect(pack.invertCurrent, isTrue);
    expect(profile.battery.defaultWhPerMile, 132);
    expect(profile.battery.usableWh, closeTo(51.2 * 90 * .85, .001));
    expect(profile.battery.monitor.kind, 'bms');
    expect(profile.battery.monitor.driver, 'test');
    expect(profile.battery.monitor.id, 'b');
    expect(profile.stage, same(asset.stage));
    expect(profile.inputs, same(asset.inputs));
    expect(profile.map, same(asset.map));
    final unknown = cartProfileForSetup(
        asset,
        setup.copyWith(
            controller: const ControllerSetup.none(),
            pack: setup.pack.copyWith(
                chemistry: Chemistry.unknown, seriesCells: () => null)));
    expect(unknown.invertPackCurrent, isFalse);
    expect(unknown.battery.chemistry, PackChemistry.unknown);
    expect(unknown.battery.model().cells, isNull);
  });
}
