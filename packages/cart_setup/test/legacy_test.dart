import 'dart:convert';
import 'dart:io';

import 'package:cart_setup/cart_setup.dart';
import 'package:test/test.dart';

Map<String, Object?> _profile() => jsonDecode(
        File('test/fixtures/legacy_profile_2026-12-15.json').readAsStringSync())
    as Map<String, Object?>;

/// The owner's saved settings as of 2026-12-15 (charger chosen, relay live).
const _owner = LegacySettings(
    relayMode: 'live',
    relayBound: true,
    chargerId: 'AA:BB:CC:DD:EE:FF',
    chargerName: 'Lester Summit II');

void main() {
  test("the owner's profile migrates to exactly the checked-in setup", () {
    final r = setupFromLegacy(_profile(), _owner);
    expect(r.notes, isEmpty);
    expect(validateSetup(r.setup), isEmpty);
    final want = jsonDecode(
        File('test/fixtures/owner_setup_v1.json').readAsStringSync());
    expect(jsonDecode(jsonEncode(r.setup.toJson())), want);
  });

  test('carries the EXCAR controller and inputs blocks verbatim', () {
    final p = _profile();
    final s = setupFromLegacy(p, _owner).setup;
    expect(s.controller.kind, ControllerKind.excar);
    expect(s.controller.cable, const AutoCable());
    expect(s.controller.driver['controller'], p['controller']);
    expect(s.controller.driver['inputs'], p['inputs']);
  });

  test('both legacy drivers are installed whatever their source mode', () {
    final s = setupFromLegacy(const {}).setup;
    expect(s.controller.kind, ControllerKind.excar);
    expect(s.charger.kind, ChargerKind.lester);
    expect(s.charger.bleId, isNull);
  });

  test('the Lester keeps the chosen Bluetooth device', () {
    final s = setupFromLegacy(_profile(), _owner).setup;
    expect(s.charger.bleId, 'AA:BB:CC:DD:EE:FF');
    expect(s.charger.bleName, 'Lester Summit II');
  });

  group('relay box installed', () {
    LegacySetup m(String? mode, bool bound) => setupFromLegacy(
        _profile(), LegacySettings(relayMode: mode, relayBound: bound));
    test('when used', () {
      expect(m('live', false).setup.relayBox, RelayBoxKind.battlemesh);
      expect(m('sim', false).setup.relayBox, RelayBoxKind.battlemesh);
    });
    test('when switched off but remembered (stays off in Data sources)', () {
      expect(m('off', true).setup.relayBox, RelayBoxKind.battlemesh);
    });
    test('not when off and never bound', () {
      expect(m('off', false).setup.relayBox, RelayBoxKind.none);
      expect(m(null, false).setup.relayBox, RelayBoxKind.none);
    });
  });

  test('invertPackCurrent maps to a named physical sign', () {
    Map<String, Object?> lim(bool inv) => {
          'limits': {'invertPackCurrent': inv}
        };
    expect(setupFromLegacy(lim(false)).setup.controller.currentSign,
        CurrentSign.dischargePositive);
    expect(setupFromLegacy(lim(true)).setup.controller.currentSign,
        CurrentSign.chargePositive);
  });

  group('chemistry', () {
    Chemistry of(Object? c) => setupFromLegacy({
          'battery': {if (c != null) 'chemistry': c}
        }).setup.pack.chemistry;
    test('missing keeps the legacy flooded default', () {
      expect(of(null), Chemistry.flooded);
    });
    test('known names and aliases', () {
      expect(of('AGM'), Chemistry.agm);
      expect(of('gel'), Chemistry.gel);
      expect(of('LiFePO4'), Chemistry.lithium);
    });
    test('an unrecognised value becomes unknown, with a note', () {
      final r = setupFromLegacy({
        'battery': {'chemistry': 'nickel-iron'}
      });
      expect(r.setup.pack.chemistry, Chemistry.unknown);
      expect(r.notes.single, contains('nickel-iron'));
    });
  });

  group('battery monitor', () {
    test('a declared BMS carries over, bound to the pack', () {
      final s = setupFromLegacy({
        'battery': {
          'monitor': {'kind': 'bms', 'driver': 'jbd', 'id': 'X1'}
        }
      }).setup;
      expect(s.monitor.kind, MonitorKind.bms);
      expect(s.monitor.pack, s.pack.id);
      expect(s.monitor.driver, 'jbd');
      expect(s.monitor.device, 'X1');
    });
    test('an unknown kind becomes none, with a note', () {
      final r = setupFromLegacy({
        'battery': {
          'monitor': {'kind': 'magic'}
        }
      });
      expect(r.setup.monitor.kind, MonitorKind.none);
      expect(r.notes.single, contains('magic'));
    });
  });

  test('ACC wiring starts unknown: the head unit model is not the wiring', () {
    expect(
        setupFromLegacy(_profile(), _owner).setup.accWiring, AccWiring.unknown);
  });
}
