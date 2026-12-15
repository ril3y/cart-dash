import 'package:cart_setup/cart_setup.dart';
import 'package:test/test.dart';

const _pack = PackSetup(
    chemistry: Chemistry.flooded,
    nominalV: 48,
    ratedAh: 220,
    usableFraction: .5,
    defaultWhPerMile: 150);

final _base = CartSetup(
  pack: _pack,
  controller: ControllerSetup.excar(pack: 'main', driver: {
    'inputs': {
      'gear_forward': {'var': 'FwdDI'}
    }
  }),
  charger:
      const ChargerSetup(kind: ChargerKind.lester, pack: 'main', bleId: 'A'),
  relayBox: RelayBoxKind.battlemesh,
);

void main() {
  test(
      'an identical setup changes nothing, so a replacement is never '
      'inferred from a diff', () {
    expect(classifySetupChange(_base, _base), isEmpty);
    expect(classifySetupChange(_base, _base.copyWith(pack: _pack.copyWith())),
        isEmpty);
  });

  final cases = <String, (CartSetup, SetupChange)>{
    'rename the pack': (
      _base.copyWith(pack: _pack.copyWith(label: 'Trojans')),
      SetupChange.packLabel
    ),
    'change the reserve': (
      _base.copyWith(pack: _pack.copyWith(usableFraction: .6)),
      SetupChange.packReserve
    ),
    'change Wh/mi': (
      _base.copyWith(pack: _pack.copyWith(defaultWhPerMile: 140)),
      SetupChange.packWhPerMile
    ),
    'correct the capacity': (
      _base.copyWith(pack: _pack.copyWith(ratedAh: 225)),
      SetupChange.packCapacity
    ),
    'add series cells': (
      _base.copyWith(pack: _pack.copyWith(seriesCells: () => 24)),
      SetupChange.packCapacity
    ),
    'correct the chemistry': (
      _base.copyWith(pack: _pack.copyWith(chemistry: Chemistry.agm)),
      SetupChange.packChemistry
    ),
    'flip the current sign': (
      _base.copyWith(
          controller: ControllerSetup.excar(
              pack: 'main',
              currentSign: CurrentSign.chargePositive,
              driver: {
            'inputs': {
              'gear_forward': {'var': 'FwdDI'}
            }
          })),
      SetupChange.currentSign
    ),
    'pin a cable': (
      _base.copyWith(
          controller: ControllerSetup.excar(
              pack: 'main',
              cable: const UsbCable(vid: 0x0403, pid: 0x6001),
              driver: {
            'inputs': {
              'gear_forward': {'var': 'FwdDI'}
            }
          })),
      SetupChange.controller
    ),
    'remove the controller': (
      _base.copyWith(controller: const ControllerSetup.none()),
      SetupChange.controller
    ),
    'remap an input': (
      _base.copyWith(
          controller: ControllerSetup.excar(pack: 'main', driver: {
        'inputs': {
          'gear_forward': {'var': 'RevDI'}
        }
      })),
      SetupChange.controllerDriver
    ),
    'choose another Lester': (
      _base.copyWith(
          charger: const ChargerSetup(
              kind: ChargerKind.lester, pack: 'main', bleId: 'B')),
      SetupChange.charger
    ),
    'add a BMS': (
      _base.copyWith(
          monitor: const MonitorSetup(kind: MonitorKind.bms, pack: 'main')),
      SetupChange.monitor
    ),
    'remove the relay box': (
      _base.copyWith(relayBox: RelayBoxKind.none),
      SetupChange.relayBox
    ),
    'confirm the ACC wiring': (
      _base.copyWith(accWiring: AccWiring.followsKey),
      SetupChange.accWiring
    ),
  };
  for (final MapEntry(key: what, value: (after, change)) in cases.entries) {
    test(what, () {
      expect(classifySetupChange(_base, after), {change});
    });
  }

  test('a rename restarts nothing and keeps the pack anchors', () {
    expect(SetupChange.packLabel.restartsLinks, isFalse);
    expect(SetupChange.packLabel.invalidatesPackAnchors, isFalse);
  });

  test('chemistry, capacity and current sign drop the pack anchors', () {
    expect(SetupChange.values.where((c) => c.invalidatesPackAnchors).toSet(), {
      SetupChange.packCapacity,
      SetupChange.packChemistry,
      SetupChange.currentSign
    });
  });

  test('device changes are hardware targets that restart links', () {
    for (final c in SetupChange.values.where((c) => c.changesTarget)) {
      expect(c.restartsLinks, isTrue, reason: c.name);
    }
  });
}
