// Goldens at 1280x720, ratio 1.0: every pane parked and (where it has a
// glance) moving, day and night, plus charging, a fault, and a red cart.
// Night comes from body.lights (theme Auto), as in the car.
import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

typedef Values = Map<String, Object?> Function(bool lights);

class Shot {
  const Shot(this.app, this.values, {this.page, this.readHistory = false});
  final String app;
  final Values values;
  final String? page;
  final bool readHistory;
}

Map<String, Object?> withFault(bool l) => {
      ...parked(lights: l),
      Keys.faultCodes: [17],
      Keys.alarmCodes: [23],
    };

void main() {
  final shots = <String, Shot>{
    // Parked.
    'home': Shot('builtin.home', (l) => parked(lights: l)),
    'media': Shot('builtin.media', (l) => parked(lights: l)),
    'charging': Shot('builtin.charging', (l) => equalizing(lights: l)),
    'battery': Shot('builtin.battery', (l) => parked(lights: l)),
    'lighting': Shot('builtin.lighting', (l) => parked(lights: l)),
    'apps': Shot('builtin.apps', (l) => parked(lights: l)),
    'settings': Shot('builtin.settings', withFault),
    'settings_faults':
        Shot('builtin.settings', withFault, page: 'faults', readHistory: true),
    'settings_display':
        Shot('builtin.settings', (l) => parked(lights: l), page: 'display'),
    // Charging seen from Home (the stage turns green).
    'home_charging': Shot('builtin.home', (l) => equalizing(lights: l)),
    // Moving: glance views (and one hidden app).
    'home_moving': Shot('builtin.home', (l) => cruising(lights: l)),
    'media_moving': Shot('builtin.media', (l) => cruising(lights: l)),
    'charging_moving': Shot('builtin.charging', (l) => cruising(lights: l)),
    'lighting_moving': Shot('builtin.lighting', (l) => cruising(lights: l)),
    'battery_moving': Shot('builtin.battery', (l) => cruising(lights: l)),
  };

  for (final e in shots.entries) {
    for (final night in [false, true]) {
      final mode = night ? 'night' : 'day';
      testWidgets('${e.key} ($mode)', (tester) async {
        final s = e.value;
        final b = FakeBackend(
            values: s.values(night),
            health: sampleHealth(),
            history: sampleHistory());
        final c = controllerFor(b,
            app: s.app,
            page: s.page,
            theme: night ? ThemeChoice.auto : ThemeChoice.day);
        await pumpDash(tester, c);
        if (s.readHistory) {
          await tester.tap(find.byKey(const Key('faults.readHistory')));
          await settle(tester);
        }
        await expectLater(find.byType(MaterialApp),
            matchesGoldenFile('goldens/${e.key}_$mode.png'));
        c.dispose();
      });
    }
  }

  testWidgets('home with a fault, plugged in at 100 % (day)', (tester) async {
    final b = FakeBackend(values: {
      ...withFault(false),
      Keys.chargerAcPresent: true,
      Keys.chargerSocPct: 100,
      Keys.chargerStage: 'done',
    });
    final c = controllerFor(b, theme: ThemeChoice.day);
    await pumpDash(tester, c);
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile('goldens/home_fault_complete_day.png'));
    c.dispose();
  });

  testWidgets('a red cart in low-battery derate, regen (night)',
      (tester) async {
    final b = FakeBackend(values: {
      ...cruising(lights: true),
      Keys.speedMph: 9.6,
      Keys.powerKw: -2.4,
      Keys.packSocPct: 18.0,
      Keys.ctrlLimitReason: 'Battery sag',
    });
    final c = controllerFor(b, color: const Color(0xFFC6262E));
    await pumpDash(tester, c);
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile('goldens/home_red_derate_night.png'));
    c.dispose();
  });
}
