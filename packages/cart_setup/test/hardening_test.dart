// Regressions from the step (a) review: a setup is a value that edits
// elsewhere cannot reach, and every model validation accepts can be saved
// and read back.
import 'dart:convert';
import 'dart:io';

import 'package:cart_setup/cart_setup.dart';
import 'package:test/test.dart';

const _pack = PackSetup(
    chemistry: Chemistry.flooded,
    nominalV: 48,
    ratedAh: 220,
    usableFraction: .5,
    defaultWhPerMile: 150);

CartSetup _owner() => CartSetup.fromJson(
    jsonDecode(File('test/fixtures/owner_setup_v1.json').readAsStringSync()));

void main() {
  group('the driver settings are detached', () {
    test('from the map passed to the constructor, nested list included', () {
      final inputs = <String, Object?>{
        'park_brake': {'var': 'DISignal', 'bit': 14},
        'seen': [1, 2],
      };
      final driver = <String, Object?>{'inputs': inputs};
      final s = ControllerSetup.excar(pack: 'main', driver: driver);
      final before = jsonEncode(s.toJson());
      (inputs['park_brake'] as Map)['bit'] = 3;
      (inputs['seen'] as List).add(3);
      driver['controller'] = {'table': 'x'};
      expect(jsonEncode(s.toJson()), before);
    });

    test('from the JSON it was parsed from', () {
      final j = jsonDecode(
              File('test/fixtures/owner_setup_v1.json').readAsStringSync())
          as Map<String, Object?>;
      final s = CartSetup.fromJson(j);
      final before = jsonEncode(s.toJson());
      ((j['controller'] as Map)['driver'] as Map)['inputs'] = null;
      expect(jsonEncode(s.toJson()), before);
    });

    test('from an exported draft, so the edit shows up as a change', () {
      final active = _owner();
      final draft = active.toJson();
      final inputs =
          ((draft['controller'] as Map)['driver'] as Map)['inputs'] as Map;
      inputs['horn_test'] = {'var': 'HornDI'};
      expect(active.controller.driver['inputs'], isNot(contains('horn_test')));
      expect(classifySetupChange(active, CartSetup.fromJson(draft)),
          {SetupChange.controllerDriver});
    });

    test('and cannot be edited in place', () {
      final s = _owner();
      expect(() => s.controller.driver['x'] = 1, throwsUnsupportedError);
      final inputs = s.controller.driver['inputs'] as Map;
      expect(() => inputs['x'] = 1, throwsUnsupportedError);
    });

    test('non-JSON driver data is refused when the setup is built', () {
      expect(
          () => ControllerSetup.excar(pack: 'main', driver: {
                'x': [double.infinity]
              }),
          throwsA(isA<SetupFormatException>()
              .having((e) => e.path, 'path', r'$.controller.driver.x[0]')));
      expect(() => ControllerSetup.excar(pack: 'main', driver: {'x': Object()}),
          throwsA(isA<SetupFormatException>()));
    });
  });

  test('v1 refuses a pack other than "main", even when every binding agrees',
      () {
    final j = _owner().toJson();
    (j['pack'] as Map)['id'] = 'other';
    (j['controller'] as Map)['pack'] = 'other';
    (j['charger'] as Map)['pack'] = 'other';
    expect(validateSetup(CartSetup.fromJson(j)).map((i) => i.path),
        [r'$.pack.id']);
  });

  test('USB serial round-trips and changing only the serial changes the target',
      () {
    CartSetup setup(String? serial) => CartSetup(
        pack: _pack,
        controller: ControllerSetup.excar(
            pack: 'main',
            cable: UsbCable(
                vid: 0x0403, pid: 0x6001, product: 'Bridge', serial: serial)));
    final a = setup('A');
    final pin = CartSetup.fromJson(a.toJson()).controller.cable as UsbCable;
    expect(pin.serial, 'A');
    expect(pin, a.controller.cable);
    expect(pin.hashCode, a.controller.cable.hashCode);
    expect(classifySetupChange(a, setup('B')), {SetupChange.controller});
    final legacy = setup(null).controller.cable;
    expect(legacy.toJson(),
        {'match': 'usb', 'vid': 0x0403, 'pid': 0x6001, 'product': 'Bridge'});
    expect(CableChoice.fromJson(legacy.toJson(), 'cable'), legacy);
  });

  group('typed models that could not be saved are invalid', () {
    for (final v in [double.nan, double.infinity, double.negativeInfinity]) {
      test('rated Ah $v', () {
        final s = CartSetup(pack: _pack.copyWith(ratedAh: v));
        expect(validateSetup(s).map((i) => i.path), [r'$.pack.ratedAh']);
      });
    }
    test('a Bluetooth device on an external charger', () {
      const s = CartSetup(
          pack: _pack,
          charger: ChargerSetup(
              kind: ChargerKind.external, pack: 'main', bleId: 'A'));
      expect(validateSetup(s).map((i) => i.path), [r'$.charger.ble']);
    });
    test('a Bluetooth name with no device', () {
      const s = CartSetup(
          pack: _pack,
          charger: ChargerSetup(
              kind: ChargerKind.lester, pack: 'main', bleName: 'Lester'));
      expect(validateSetup(s).map((i) => i.path), [r'$.charger.ble']);
    });
  });

  group('blank optional text is invalid, as it is on reload', () {
    final cases = <String, (CartSetup, String)>{
      'USB serial': (
        CartSetup(
            pack: _pack,
            controller: ControllerSetup.excar(
                pack: 'main',
                cable: const UsbCable(vid: 0x0403, pid: 0x6001, serial: ' '))),
        r'$.controller.cable.serial'
      ),
      'USB product': (
        CartSetup(
            pack: _pack,
            controller: ControllerSetup.excar(
                pack: 'main',
                cable: const UsbCable(vid: 0x0403, pid: 0x6001, product: ''))),
        r'$.controller.cable.product'
      ),
      'Lester device id': (
        const CartSetup(
            pack: _pack,
            charger: ChargerSetup(
                kind: ChargerKind.lester, pack: 'main', bleId: ' ')),
        r'$.charger.ble.id'
      ),
      'Lester name with a valid id': (
        const CartSetup(
            pack: _pack,
            charger: ChargerSetup(
                kind: ChargerKind.lester,
                pack: 'main',
                bleId: 'A',
                bleName: '')),
        r'$.charger.ble.name'
      ),
      'monitor driver': (
        const CartSetup(
            pack: _pack,
            monitor:
                MonitorSetup(kind: MonitorKind.bms, pack: 'main', driver: '')),
        r'$.monitor.driver'
      ),
      'monitor device': (
        const CartSetup(
            pack: _pack,
            monitor:
                MonitorSetup(kind: MonitorKind.bms, pack: 'main', device: '')),
        r'$.monitor.device'
      ),
    };
    for (final MapEntry(key: what, value: (s, path)) in cases.entries) {
      test(what, () {
        expect(validateSetup(s).map((i) => i.path), contains(path));
        expect(() => CartSetup.fromJson(jsonDecode(jsonEncode(s.toJson()))),
            throwsA(isA<SetupFormatException>()));
      });
    }
  });

  group('"none" built with fields is invalid (no assertion needed)', () {
    test('charger', () {
      const s = CartSetup(
          pack: _pack,
          charger: ChargerSetup(kind: ChargerKind.none, pack: 'main'));
      expect(validateSetup(s).map((i) => i.path), [r'$.charger']);
    });
    test('monitor', () {
      const s = CartSetup(
          pack: _pack,
          monitor:
              MonitorSetup(kind: MonitorKind.none, pack: 'main', device: 'X'));
      expect(validateSetup(s).map((i) => i.path), [r'$.monitor']);
    });
  });

  test('every model validation accepts encodes, reloads and keeps its fields',
      () {
    final controllers = [
      const ControllerSetup.none(),
      ControllerSetup.excar(pack: 'main'),
      ControllerSetup.excar(
          pack: 'main',
          currentSign: CurrentSign.chargePositive,
          cable: const UsbCable(vid: 0x0403, pid: 0x6001, product: 'FT232R'),
          driver: {
            'inputs': {
              'brake_pedal': null,
              'list': [1, 2.5, 'a', true]
            }
          }),
      ControllerSetup.excar(
          pack: 'main', cable: const UsbCable(vid: 0x1A86, pid: 0x7523)),
    ];
    const chargers = [
      ChargerSetup.none(),
      ChargerSetup(kind: ChargerKind.lester, pack: 'main'),
      ChargerSetup(
          kind: ChargerKind.lester, pack: 'main', bleId: 'A', bleName: 'L'),
      ChargerSetup(kind: ChargerKind.lester, pack: 'main', bleId: 'A'),
      ChargerSetup(kind: ChargerKind.external, pack: 'main'),
      ChargerSetup(kind: ChargerKind.bmsManaged, pack: 'main'),
    ];
    const monitors = [
      MonitorSetup.none(),
      MonitorSetup(kind: MonitorKind.bms, pack: 'main'),
      MonitorSetup(kind: MonitorKind.shunt, pack: 'main', driver: 'd'),
      MonitorSetup(
          kind: MonitorKind.bms, pack: 'main', driver: 'jbd', device: 'X'),
    ];
    var accepted = 0;
    for (final chem in Chemistry.values) {
      for (final cells in [null, 24]) {
        final pack = _pack.copyWith(
            chemistry: chem, seriesCells: () => cells, label: 'P ü');
        for (final c in controllers) {
          for (final ch in chargers) {
            for (final m in monitors) {
              for (final relay in RelayBoxKind.values) {
                for (final acc in AccWiring.values) {
                  final s = CartSetup(
                      pack: pack,
                      controller: c,
                      charger: ch,
                      monitor: m,
                      relayBox: relay,
                      accWiring: acc);
                  if (validateSetup(s).isNotEmpty) continue;
                  accepted++;
                  final text = jsonEncode(s.toJson());
                  final back = CartSetup.fromJson(jsonDecode(text));
                  expect(validateSetup(back), isEmpty, reason: text);
                  expect(jsonEncode(back.toJson()), text);
                  expect(classifySetupChange(s, back), isEmpty, reason: text);
                }
              }
            }
          }
        }
      }
    }
    expect(accepted, greaterThan(1000));
  });

  test('a Bluetooth name change alone is cosmetic', () {
    const a = CartSetup(
        pack: _pack,
        charger: ChargerSetup(
            kind: ChargerKind.lester, pack: 'main', bleId: 'A', bleName: 'x'));
    final b = a.copyWith(
        charger: const ChargerSetup(
            kind: ChargerKind.lester, pack: 'main', bleId: 'A', bleName: 'y'));
    expect(classifySetupChange(a, b), {SetupChange.chargerName});
    expect(SetupChange.chargerName.restartsLinks, isFalse);
    expect(SetupChange.chargerName.invalidatesPackAnchors, isFalse);
    expect(SetupChange.chargerName.changesTarget, isFalse);
  });
}
