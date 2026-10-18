// Controller app views: stored settings, live values and identity, read
// from the simulated controller (READMEM only).
import 'dart:convert';

import 'package:cart_core/cart_core.dart';
import 'package:cart_core/io.dart';
import 'package:cart_core/src/controller_views.dart';
import 'package:excar_tables/excar_tables.dart';
import 'package:test/test.dart';

import 'helpers.dart';

void main() {
  late CartAssets assets;
  setUpAll(() async => assets = await loadPackageAssets());

  test('settings, live values and identity from the controller', () async {
    final core = CartCore.create(config: const SourceConfig(), assets: assets);
    expect(core.readControllerSettings, throwsStateError);
    expect(core.controllerInfo, isNull);
    core.start();
    await waitFor(() => core.bus.text(Keys.ctrlLink) == 'connected',
        what: 'controller', timeout: const Duration(seconds: 10));

    final info = core.controllerInfo!;
    expect(info.table, startsWith('TFW-P03'));

    final s = await core.readControllerSettings();
    expect(s.values, isNotEmpty);
    expect(s.values.every((v) => v.retained), isTrue);
    expect(s.byGroup.keys, contains('Battery'));
    expect(s.byGroup.keys, isNot(contains('RESERVED')));
    final empty = s['BatEmptyVolts'];
    expect(empty, isNotNull);
    expect(empty!.unit, 'V');
    expect(empty.label, 'BDI Empty Volts');

    final live = await core.readControllerLive();
    expect(live.values, isNotEmpty);
    expect(live.values.any((v) => v.retained), isFalse);
    expect(live['DCVoltage']?.unit, 'V');

    // Cache round trip.
    final again = ControllerReadout.fromJson(
        jsonDecode(jsonEncode(s.toJson())) as Map<String, Object?>);
    expect(again.values.length, s.values.length);
    expect(again['BatEmptyVolts']?.text, empty.text);
    await core.stop();
  }, timeout: const Timeout(Duration(seconds: 60)));

  group('formatting real values (2026-10-18 dump)', () {
    VarDef d(String name, String type, int size,
            {String? scale, String? unit, int? decimals}) =>
        VarDef(
            name: name,
            addr: 0,
            type: type,
            size: size,
            scaleFormula: scale,
            unit: unit,
            decimals: decimals,
            group: 'Monitor');

    test('0xA5A5 is unused memory, at any width', () {
      expect(isUnwritten(d('RampAccDecThres', 'Word16', 2), -23131), isTrue);
      expect(isUnwritten(d('X', 'UWord16', 2), 0xA5A5), isTrue);
      expect(isUnwritten(d('X', 'acc32_t', 4), 0xA5A5A5A5), isTrue);
      expect(isUnwritten(d('X', 'UWord16', 2), 0xA5A4), isFalse);
      expect(isUnwritten(d('X', 'UWord16', 2), 0), isFalse);
    });

    test('unscaled volts, digital inputs, unit spellings', () {
      const scales = {'U16VoltageScale': 100};
      final soc = controllerValue(
          d('BatSocLevel', 'UWord16', 2, scale: '1.0'), 4862, scales);
      expect('${soc.text} ${soc.unit}', '48.62 V');
      final cell = controllerValue(
          d('BatCellVolts', 'UWord16', 2, scale: '1.0'), 2000, scales);
      expect('${cell.text} ${cell.unit}', '2.000 V');
      expect(controllerValue(d('BrakeDI', 'UWord16', 2), 1, scales).text, 'On');
      expect(controllerValue(d('RevDI', 'UWord16', 2), 0, scales).text, 'Off');
      expect(tidyUnit('KW'), 'kW');
      expect(tidyUnit('KM/H'), 'km/h');
      expect(tidyUnit('RPM'), 'rpm');
      expect(tidyUnit('℃'), '°C');
      expect(tidyUnit('null'), isNull);
      expect(controllerValue(d('X', 'UWord16', 2), 7, scales).raw, 7);
    });
  });
}
