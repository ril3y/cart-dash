import 'dart:convert';

import 'package:cart_setup/cart_setup.dart';
import 'package:test/test.dart';

const _pack = PackSetup(
    chemistry: Chemistry.lithium,
    nominalV: 51.2,
    seriesCells: 16,
    ratedAh: 105,
    usableFraction: .9,
    defaultWhPerMile: 120);

/// Another cart: lithium with a BMS, an external charger, no controller.
const _bmsOnly = CartSetup(
  pack: _pack,
  charger: ChargerSetup(kind: ChargerKind.external, pack: 'main'),
  monitor: MonitorSetup(
      kind: MonitorKind.bms, pack: 'main', driver: 'jbd', device: 'A4:C1'),
  accWiring: AccWiring.followsKey,
);

Map<String, dynamic> at(Map<String, dynamic> j, String k) =>
    j[k] as Map<String, dynamic>;

Map<String, Object?> _json(CartSetup s) =>
    jsonDecode(jsonEncode(s.toJson())) as Map<String, Object?>;

void main() {
  test('round-trips through JSON text', () {
    final pinned = _bmsOnly.copyWith(
        controller: ControllerSetup.excar(
            pack: 'main',
            currentSign: CurrentSign.chargePositive,
            cable: const UsbCable(vid: 0x0403, pid: 0x6015, product: 'FT230X'),
            driver: {
          'inputs': {'park_brake': null}
        }));
    for (final s in [_bmsOnly, pinned]) {
      final back = CartSetup.fromJson(_json(s));
      expect(back.toJson(), s.toJson());
    }
  });

  test('a newer version is refused, not guessed at', () {
    final j = _json(_bmsOnly)..['version'] = 2;
    expect(() => CartSetup.fromJson(j), throwsA(isA<SetupTooNewException>()));
  });

  group('refused', () {
    void bad(
        String why, void Function(Map<String, dynamic> j) edit, String path) {
      test(why, () {
        final j =
            jsonDecode(jsonEncode(_bmsOnly.toJson())) as Map<String, dynamic>;
        edit(j);
        expect(
            () => CartSetup.fromJson(j),
            throwsA(isA<SetupFormatException>()
                .having((e) => e.path, 'path', path)));
      });
    }

    bad('another schema', (j) => j['schema'] = 'x', r'$.schema');
    bad('an unknown field', (j) => j['extra'] = 1, r'$.extra');
    bad('an unknown pack field', (j) => at(j, 'pack')['soc'] = 50,
        r'$.pack.soc');
    bad('an unknown chemistry', (j) => at(j, 'pack')['chemistry'] = 'nife',
        r'$.pack.chemistry');
    bad('a number as text', (j) => at(j, 'pack')['ratedAh'] = '105',
        r'$.pack.ratedAh');
    bad('fractional series cells', (j) => at(j, 'pack')['seriesCells'] = 15.5,
        r'$.pack.seriesCells');
    bad('a bad pack id', (j) => at(j, 'pack')['id'] = 'Main Pack',
        r'$.pack.id');
    bad(
        '"none" with fields',
        (j) => j['controller'] = {'kind': 'none', 'pack': 'main'},
        r'$.controller');
    bad('Bluetooth on a non-Lester charger',
        (j) => at(j, 'charger')['ble'] = {'id': 'x'}, r'$.charger.ble');
    bad(
        'a missing current sign',
        (j) => j['controller'] = {
              'kind': 'excar',
              'pack': 'main',
              'cable': {'match': 'auto'}
            },
        r'$.controller.currentSign');
    bad(
        'an unknown cable match',
        (j) => j['controller'] = {
              'kind': 'excar',
              'pack': 'main',
              'currentSign': 'dischargePositive',
              'cable': {'match': 'serial'}
            },
        r'$.controller.cable.match');
  });

  test('a non-finite number is refused', () {
    final j = _json(_bmsOnly);
    (j['pack'] as Map<String, Object?>)['ratedAh'] = double.nan;
    expect(() => CartSetup.fromJson(j), throwsA(isA<SetupFormatException>()));
  });
}
