// Goldens at 1280x720, ratio 1.0, for every built-in screen in day and
// night. Night comes from body.lights (theme Auto), as in the car.
import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

void main() {
  final screens = <String, (String, Map<String, Object?> Function(bool))>{
    'drive': ('builtin.drive', (l) => cruising(lights: l)),
    'charging': ('builtin.charging', (l) => equalizing(lights: l)),
    'battery': ('builtin.battery', (l) => parked(lights: l)),
    'faults': (
      'builtin.faults',
      (l) => {
            ...parked(lights: l),
            Keys.faultCodes: [17],
            Keys.alarmCodes: [23],
          }
    ),
    'apps': ('builtin.apps', (l) => parked(lights: l)),
    'settings': ('builtin.settings', (l) => parked(lights: l)),
  };

  for (final e in screens.entries) {
    for (final night in [false, true]) {
      final mode = night ? 'night' : 'day';
      testWidgets('${e.key} ($mode)', (tester) async {
        final (app, values) = e.value;
        final b = FakeBackend(
            values: values(night),
            health: sampleHealth(),
            history: sampleHistory());
        final c = controllerFor(b,
            app: app, theme: night ? ThemeChoice.auto : ThemeChoice.day);
        await pumpDash(tester, c);
        if (e.key == 'faults') {
          await tester.tap(find.byKey(const Key('faults.readHistory')));
          await settle(tester);
        }
        await expectLater(find.byType(MaterialApp),
            matchesGoldenFile('goldens/${e.key}_$mode.png'));
        c.dispose();
      });
    }
  }

  testWidgets('drive with a red cart and the thermal chip (night)',
      (tester) async {
    final b = FakeBackend(values: {
      ...cruising(lights: true),
      Keys.ctrlIgbtTempC: 71,
      Keys.ctrlLimitReason: 'Thermal',
    });
    final c = controllerFor(b, color: const Color(0xFFC6262E));
    await pumpDash(tester, c);
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile('goldens/drive_red_warm_night.png'));
    c.dispose();
  });
}
