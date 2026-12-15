import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Classic is the existing palettes and the grid', () {
    expect(identical(ThemePack.classic.day, CartPalette.day), isTrue);
    expect(identical(ThemePack.classic.night, CartPalette.night), isTrue);
    expect(ThemePack.classic.scene, StageScene.grid);
    final themes = ThemeRegistry();
    expect(themes.byId('island'), ThemePack.island);
    expect(themes.byId('gone'), ThemePack.classic);
  });

  test('Island keeps the accent clear of the charge green', () {
    for (final p in [ThemePack.islandDay, ThemePack.islandNight]) {
      final a = HSVColor.fromColor(p.accent).hue;
      final c = HSVColor.fromColor(p.charge).hue;
      expect((a - c).abs(), greaterThan(30));
    }
  });

  // The stage's ink sits on the sky (SOC, kW, gear): whatever the sun does,
  // a day palette's sky stays light and a night palette's stays dark.
  test('the Island sky stays legible for the palette at every elevation', () {
    for (var e = -30.0; e <= 80; e += 2.5) {
      for (final rising in [true, false]) {
        final light = SceneLight(sunElevationDeg: e, rising: rising);
        final day = IslandLook.of(light, ThemePack.islandDay);
        final night = IslandLook.of(light, ThemePack.islandNight);
        for (final c in [day.zenith, day.skyMid, day.skyHorizon]) {
          expect(c.computeLuminance(), greaterThanOrEqualTo(.39),
              reason: 'day palette, sun $e°');
        }
        for (final c in [night.zenith, night.skyMid, night.skyHorizon]) {
          expect(c.computeLuminance(), lessThanOrEqualTo(.1),
              reason: 'night palette, sun $e°');
        }
      }
    }
  });

  test('stars only at night, the sun only when up', () {
    const p = ThemePack.islandNight;
    expect(
        IslandLook.of(const SceneLight(sunElevationDeg: -20), p).starAlpha, 1);
    expect(
        IslandLook.of(const SceneLight(sunElevationDeg: 10), p).starAlpha, 0);
    expect(IslandLook.of(const SceneLight(sunElevationDeg: 10), p).sunVisible,
        isTrue);
    expect(IslandLook.of(const SceneLight(sunElevationDeg: -5), p).sunVisible,
        isFalse);
  });
}
