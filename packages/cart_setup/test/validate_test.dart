import 'package:cart_setup/cart_setup.dart';
import 'package:test/test.dart';

const _pack = PackSetup(
    chemistry: Chemistry.flooded,
    nominalV: 48,
    ratedAh: 220,
    usableFraction: .5,
    defaultWhPerMile: 150);

final _ok = CartSetup(
  pack: _pack,
  controller: ControllerSetup.excar(pack: 'main'),
  charger: const ChargerSetup(kind: ChargerKind.lester, pack: 'main'),
  relayBox: RelayBoxKind.battlemesh,
);

void main() {
  test('a full cart and a bare one are valid', () {
    expect(validateSetup(_ok), isEmpty);
    expect(validateSetup(const CartSetup(pack: _pack)), isEmpty);
  });

  test('a BMS monitor and an external charger coexist', () {
    expect(
        validateSetup(_ok.copyWith(
            charger:
                const ChargerSetup(kind: ChargerKind.external, pack: 'main'),
            monitor: const MonitorSetup(kind: MonitorKind.bms, pack: 'main'))),
        isEmpty);
  });

  final cases = <String, (CartSetup, String)>{
    'pack volts out of range': (
      _ok.copyWith(pack: _pack.copyWith(nominalV: 400)),
      r'$.pack.nominalV'
    ),
    'zero capacity': (
      _ok.copyWith(pack: _pack.copyWith(ratedAh: 0)),
      r'$.pack.ratedAh'
    ),
    'no usable share': (
      _ok.copyWith(pack: _pack.copyWith(usableFraction: 0)),
      r'$.pack.usableFraction'
    ),
    'zero series cells': (
      _ok.copyWith(pack: _pack.copyWith(seriesCells: () => 0)),
      r'$.pack.seriesCells'
    ),
    'blank pack name': (
      _ok.copyWith(pack: _pack.copyWith(label: '  ')),
      r'$.pack.label'
    ),
    'a device on a pack the cart lacks': (
      _ok.copyWith(
          charger: const ChargerSetup(kind: ChargerKind.lester, pack: 'aux')),
      r'$.charger.pack'
    ),
    'the relay box pinned as the controller cable': (
      _ok.copyWith(
          controller: ControllerSetup.excar(
              pack: 'main', cable: const UsbCable(vid: 0x303A, pid: 0x1001))),
      r'$.controller.cable'
    ),
    'the relay ROM loader pinned, even with no relay box': (
      CartSetup(
          pack: _pack,
          controller: ControllerSetup.excar(
              pack: 'main', cable: const UsbCable(vid: 0x303A, pid: 0x0002))),
      r'$.controller.cable'
    ),
    'a USB id past FFFF': (
      _ok.copyWith(
          controller: ControllerSetup.excar(
              pack: 'main', cable: const UsbCable(vid: 0x10000, pid: 1))),
      r'$.controller.cable'
    ),
    'BMS-managed charging without a BMS': (
      _ok.copyWith(
          charger:
              const ChargerSetup(kind: ChargerKind.bmsManaged, pack: 'main')),
      r'$.charger.kind'
    ),
    'BMS-managed charging with only a shunt': (
      _ok.copyWith(
          charger:
              const ChargerSetup(kind: ChargerKind.bmsManaged, pack: 'main'),
          monitor: const MonitorSetup(kind: MonitorKind.shunt, pack: 'main')),
      r'$.charger.kind'
    ),
  };
  for (final MapEntry(key: why, value: (setup, path)) in cases.entries) {
    test('invalid: $why', () {
      expect(validateSetup(setup).map((i) => i.path), contains(path));
    });
  }
}
