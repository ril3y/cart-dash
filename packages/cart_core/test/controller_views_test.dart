// Controller app views: stored settings, live values and identity, read
// from the simulated controller (READMEM only).
import 'dart:convert';

import 'package:cart_core/cart_core.dart';
import 'package:cart_core/io.dart';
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
}
