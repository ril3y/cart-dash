// Control Center goldens at 1280x720, ratio 1.0: the panel open over Home's
// content side (the stage stays in view), by day, by night, while driving,
// and in the Island theme.
import 'package:cart_dash/src/control/control_center.dart';
import 'package:cart_dash/src/control/panel_brightness.dart';
import 'package:cart_dash/src/dash_controller.dart';
import 'package:cart_dash/src/head_unit/audio/sim_audio.dart';
import 'package:cart_dash/src/head_unit/audio/sound_sync.dart';
import 'package:cart_dash/src/settings.dart';
import 'package:cart_dash/src/wifi/wifi_source.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_source/media_source.dart';

import 'helpers.dart';
import 'weather_helpers.dart';

class _Brightness implements PanelBrightness {
  final _l = ValueNotifier<double?>(.7);
  @override
  ValueListenable<double?> get level => _l;
  @override
  Future<void> load({bool restoreSaved = true}) async {}
  @override
  void set(double level) => _l.value = level;
  @override
  void apply(double level) => _l.value = level;
  @override
  void dispose() {}
}

Future<DashController> _pump(WidgetTester tester,
    {required bool night, bool moving = false, String pack = 'classic'}) async {
  panelBrightnessFactory = _Brightness.new;
  shadeGuardFactory = () => null;
  final weather = await readyWeather(alerts: [
    wxAlert('Small Craft Advisory',
        id: 'sca', ends: kWxNow.add(const Duration(hours: 20))),
  ]);
  final settings = DashSettings.memory(
      theme: night ? ThemeChoice.auto : ThemeChoice.day,
      themePack: pack,
      timeZone: 'America/New_York',
      // The slider as the owner left it (70 %), not the sun's level.
      brightnessBySun: false);
  final c = controllerFor(
      FakeBackend(
          values: moving ? cruising(lights: night) : parked(lights: night)),
      weather: weather,
      clock: () => kWxNow,
      settings: settings,
      media: SimMediaSource(playing: false),
      wifi: SimWifiSource(),
      sound: SoundSync(SimHeadUnitAudio(), settings, reapplyAfter: const []));
  final n = c.notices;
  n.post(
      kind: 'phone',
      title: 'iPhone connected',
      route: 'app:builtin.media',
      at: kWxNow.subtract(const Duration(hours: 1, minutes: 10)));
  n.post(
      kind: 'trip',
      title: 'Trip saved',
      body: '3.4 mi · 139 Wh/mi',
      route: 'app:builtin.trip',
      at: kWxNow.subtract(const Duration(minutes: 55)));
  n.post(
      kind: 'charge',
      title: 'Charge complete',
      body: '26.3 Ah in · 2 h 44 m',
      route: 'app:builtin.charging',
      at: kWxNow.subtract(const Duration(minutes: 38)));
  await pumpDash(tester, c);
  final scope = tester
      .element(find.byKey(const Key('control.pull')))
      .dependOnInheritedWidgetOfExactType<ControlCenterScope>()!;
  scope.center.open();
  await settle(tester);
  // The panel settles at its measured height (250 ms).
  await tester.pump(const Duration(milliseconds: 300));
  return c;
}

void main() {
  for (final (name, night, moving, pack) in [
    ('control_center_day', false, false, 'classic'),
    ('control_center_night', true, false, 'classic'),
    ('control_center_driving', false, true, 'classic'),
    ('control_center_island_day', false, false, 'island'),
  ]) {
    testWidgets(name, (tester) async {
      final c = await _pump(tester, night: night, moving: moving, pack: pack);
      await expectLater(
          find.byType(MaterialApp), matchesGoldenFile('goldens/$name.png'));
      c.dispose();
    });
  }
}
