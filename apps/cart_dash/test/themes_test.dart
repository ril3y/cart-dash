// Themes as a first-class feature: the bundled theme files, loading them
// (bundled and dropped in), the setting that names one, the picker, and
// Synthwave on the dash.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cart_dash/src/settings.dart';
import 'package:cart_dash/src/shell/car_stage.dart' show odoBackingAlpha;
import 'package:cart_dash/src/themes/theme_loader.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';
import 'sky_theme_test.dart' show kNight, kNoon, parkedTampa;

/// The themes the app ships: built in, plus every bundled theme file.
ThemeRegistry shippedThemes() {
  final r = ThemeRegistry();
  final dir = Directory('assets/themes');
  final files = dir.listSync().whereType<File>().toList()
    ..sort((a, b) => a.path.compareTo(b.path));
  for (final f in files) {
    r.addFile(f.uri.pathSegments.last, f.readAsStringSync());
  }
  return r;
}

void main() {
  group('bundled theme files', () {
    test('every one loads and meets the rules', () {
      final r = shippedThemes();
      expect(r.refused, isEmpty);
      expect(r.all.map((t) => t.id), ['classic', 'island', 'synthwave']);
      for (final t in r.all) {
        expect(ThemeRules.check(t), isEmpty, reason: t.id);
      }
    });

    test('Synthwave: its scene, neon at night, a softer glow by day', () {
      final t = shippedThemes().byId('synthwave');
      expect(t.scene, StageScene.synthwave);
      expect(t.night.glow, greaterThan(t.day.glow));
      expect(t.night.isNight, isTrue);
      expect(t.day.isNight, isFalse);
      // The accent stays clear of the charge green and the fault red.
      expect(t.night.accent, isNot(t.night.charge));
      expect(t.night.accent, isNot(t.night.fault));
    });
  });

  group('loading theme files', () {
    late Directory dropIn;
    setUp(() => dropIn = Directory.systemTemp.createTempSync('themes'));
    tearDown(() => dropIn.deleteSync(recursive: true));

    String synthwave() =>
        File('assets/themes/synthwave.json').readAsStringSync();

    test('bundled first, then dropped in; bad files refused with reasons',
        () async {
      File('${dropIn.path}/b-mine.json').writeAsStringSync(synthwave()
          .replaceFirst('"id": "synthwave"', '"id": "mine"')
          .replaceFirst('"name": "Synthwave"', '"name": "Mine"'));
      File('${dropIn.path}/a-broken.json').writeAsStringSync('{ nope');
      File('${dropIn.path}/notes.txt').writeAsStringSync('not a theme');
      final r = ThemeRegistry();
      await loadThemeFiles(r,
          assets: () async => const [
                'assets/themes/synthwave.json',
                'assets/map/zips.json',
              ],
          loadAsset: (p) async {
            expect(p, 'assets/themes/synthwave.json');
            return synthwave();
          },
          dropIn: () async => dropIn);
      expect(
          r.all.map((t) => t.id), ['classic', 'island', 'synthwave', 'mine']);
      expect(r.refused.keys, ['a-broken.json']);
      expect(r.refused['a-broken.json']!.single, startsWith('not JSON'));
    });

    test('a dropped-in copy of a bundled id is refused, the bundled kept',
        () async {
      File('${dropIn.path}/synthwave.json').writeAsStringSync(synthwave());
      final r = ThemeRegistry();
      await loadThemeFiles(r,
          assets: () async => const ['assets/themes/synthwave.json'],
          loadAsset: (_) async => synthwave(),
          dropIn: () async => dropIn);
      expect(r.all.where((t) => t.id == 'synthwave'), hasLength(1));
      expect(r.refused['synthwave.json']!.single, contains('already'));
    });

    test('an unreadable asset or a missing folder does not stop the rest',
        () async {
      final r = ThemeRegistry();
      await loadThemeFiles(r,
          assets: () async => const ['assets/themes/x.json'],
          loadAsset: (_) async => throw const FileSystemException('gone'),
          dropIn: () async => Directory('${dropIn.path}/missing'));
      expect(r.all, ThemePack.builtIn);
      expect(r.refused['x.json']!.single, startsWith('cannot read'));
    });
  });

  group('loading never stops the dash from starting', () {
    late Directory dropIn;
    setUp(() => dropIn = Directory.systemTemp.createTempSync('themes'));
    tearDown(() => dropIn.deleteSync(recursive: true));

    String synthwave() =>
        File('assets/themes/synthwave.json').readAsStringSync();
    String mine(String id) =>
        synthwave().replaceFirst('"id": "synthwave"', '"id": "$id"');

    test('a manifest that throws: built-ins kept, drop-ins still read',
        () async {
      File('${dropIn.path}/mine.json').writeAsStringSync(mine('mine'));
      final r = ThemeRegistry();
      await loadThemeFiles(r,
          assets: () async => throw StateError('no manifest'),
          loadAsset: (_) async => fail('nothing to load'),
          dropIn: () async => dropIn);
      expect(r.all.map((t) => t.id), ['classic', 'island', 'mine']);
    });

    test('a folder lookup that throws: bundled themes kept', () async {
      final r = ThemeRegistry();
      await loadThemeFiles(r,
          assets: () async => const ['assets/themes/synthwave.json'],
          loadAsset: (_) async => synthwave(),
          dropIn: () async => throw const FileSystemException('no folder'));
      expect(r.all.map((t) => t.id), ['classic', 'island', 'synthwave']);
    });

    test('an oversized file is refused unread', () async {
      File('${dropIn.path}/huge.json')
          .writeAsStringSync(' ' * (kMaxThemeFileBytes + 1));
      final r = ThemeRegistry();
      await loadThemeFiles(r,
          assets: () async => const [],
          loadAsset: (_) async => '',
          dropIn: () async => dropIn);
      expect(r.refused['huge.json']!.single, startsWith('too big'));
    });

    test('a scan that ends after the deadline changes nothing, even later',
        () async {
      File('${dropIn.path}/late.json').writeAsStringSync(mine('late'));
      final release = Completer<Directory?>();
      final r = ThemeRegistry();
      await loadThemeFiles(r,
          assets: () async => const [],
          loadAsset: (_) async => '',
          dropIn: () => release.future,
          budget: const Duration(milliseconds: 50));
      final themes = r.all.map((t) => t.id).toList();
      final refused = {...r.refused};
      expect(themes, ['classic', 'island']);
      expect(refused[kDropInFolderName]!.single, contains('took longer'));
      // The folder answers late: nothing it holds may appear.
      release.complete(dropIn);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(r.all.map((t) => t.id), themes);
      expect(r.refused, refused);
    });

    test('a folder with too many entries is skipped whole, saying why',
        () async {
      for (var i = 0; i <= kMaxDropInEntries; i++) {
        File('${dropIn.path}/n$i.txt').writeAsStringSync('');
      }
      File('${dropIn.path}/aaa.json').writeAsStringSync(mine('aaa'));
      final r = ThemeRegistry();
      await loadThemeFiles(r,
          assets: () async => const [],
          loadAsset: (_) async => '',
          dropIn: () async => dropIn);
      expect(r.has('aaa'), isFalse);
      expect(r.refused[kDropInFolderName]!.single, contains('more than'));
    });

    test('the bounded reader: the limit is read, one byte more is refused',
        () async {
      final f = File('${dropIn.path}/x.json');
      f.writeAsStringSync('a' * 10);
      expect(await readThemeFileBounded(f, maxBytes: 10), 'a' * 10);
      f.writeAsStringSync('a' * 11);
      expect(await readThemeFileBounded(f, maxBytes: 10), isNull);
      // A real theme padded to exactly the cap still loads.
      final padded = mine('padded');
      File('${dropIn.path}/padded.json').writeAsStringSync(
          padded + ' ' * (kMaxThemeFileBytes - utf8.encode(padded).length));
      f.deleteSync();
      final r = ThemeRegistry();
      await loadThemeFiles(r,
          assets: () async => const [],
          loadAsset: (_) async => '',
          dropIn: () async => dropIn);
      expect(r.has('padded'), isTrue);
    });

    test('at most $kMaxDropInThemes files are read; the rest are named',
        () async {
      for (var i = 0; i < kMaxDropInThemes + 2; i++) {
        final id = 't${i.toString().padLeft(2, '0')}';
        File('${dropIn.path}/$id.json').writeAsStringSync(mine(id));
      }
      final r = ThemeRegistry();
      await loadThemeFiles(r,
          assets: () async => const [],
          loadAsset: (_) async => '',
          dropIn: () async => dropIn);
      expect(r.all.length, ThemePack.builtIn.length + kMaxDropInThemes);
      expect(r.refused.keys, ['t16.json', 't17.json']);
      expect(r.refused['t17.json']!.single, startsWith('more than'));
    });
  });

  group('the odometer stays readable over the Synthwave scene', () {
    // Its words are in textDim over a page-colour backing
    // (odoBackingAlpha): checked against every floor colour and a grid
    // line, by day and by night.
    for (final (look, colors) in [
      ('day', SynthwaveScene.dayColors),
      ('night', SynthwaveScene.nightColors),
    ]) {
      test(look, () {
        final t = shippedThemes().byId('synthwave');
        final p = look == 'day' ? t.day : t.night;
        final backing = p.background.withValues(alpha: odoBackingAlpha);
        for (final under in [...colors.floor, colors.grid]) {
          final ground = Color.alphaBlend(backing, under);
          expect(contrastRatio(p.textDim, ground), greaterThanOrEqualTo(4.5),
              reason: '$look textDim over $under');
        }
      });
    }

    testWidgets('the stage draws it that way', (tester) async {
      final c = await pumpDash(
          tester,
          controllerFor(FakeBackend(values: parkedTampa()),
              clock: () => kNoon,
              settings: DashSettings.memory(
                  themePack: 'synthwave',
                  timeZone: 'America/New_York',
                  themes: shippedThemes())));
      final p = tester.widget<CartTheme>(find.byType(CartTheme).first).palette;
      final box = tester
          .widget<DecoratedBox>(find.byKey(const Key('stage.odoBacking')));
      expect((box.decoration as BoxDecoration).color,
          p.background.withValues(alpha: odoBackingAlpha));
      for (final w in ['ODOMETER', 'mi']) {
        expect(tester.widget<Text>(find.text(w)).style!.color, p.textDim);
      }
      c.dispose();
    });
  });

  group('the setting', () {
    test('a saved id with no theme shows Classic and is kept for later', () {
      final themes = ThemeRegistry();
      final s = DashSettings.memory(themePack: 'synthwave', themes: themes);
      expect(s.themePack, ThemePack.classic);
      // The file comes back (a reinstall, a dropped-in copy): so does the
      // owner's choice.
      themes.addFile('synthwave.json',
          File('assets/themes/synthwave.json').readAsStringSync());
      expect(s.themePack.id, 'synthwave');
    });
  });

  group('on the dash', () {
    testWidgets('Synthwave: its scene on the stage, the hero figures glow',
        (tester) async {
      final c = await pumpDash(
          tester,
          controllerFor(FakeBackend(values: parkedTampa()),
              clock: () => kNight,
              settings: DashSettings.memory(
                  themePack: 'synthwave',
                  timeZone: 'America/New_York',
                  themes: shippedThemes())));
      expect(find.byType(SynthwaveScene), findsOneWidget);
      expect(find.byType(GroundGrid), findsNothing);
      final theme = tester.widget<CartTheme>(find.byType(CartTheme).first);
      expect(theme.pack.id, 'synthwave');
      expect(theme.palette.isNight, isTrue);
      expect(theme.palette.glow, greaterThan(0));
      // The charge % on the arch glows; the moving speed does not.
      final soc = tester.widget<ValueText>(find.byKey(const Key('stage.soc')));
      expect(soc.style!.shadows, isNotNull);
      expect(CartType(theme.palette).speed.shadows, isNull);
      c.dispose();
    });

    testWidgets('Settings › Display: every theme is a card; tap to pick',
        (tester) async {
      final themes = shippedThemes()..addFile('bad.json', '{');
      final c = await pumpDash(
          tester,
          controllerFor(FakeBackend(values: parkedTampa()),
              clock: () => kNoon,
              app: 'builtin.settings',
              page: 'display',
              settings: DashSettings.memory(
                  timeZone: 'America/New_York', themes: themes)));
      // Each theme shows both its looks.
      expect(find.byType(ThemePreview), findsNWidgets(6));
      for (final id in ['classic', 'island', 'synthwave']) {
        expect(find.byKey(Key('settings.themePack.$id')), findsOneWidget);
      }
      // A refused file says why.
      expect(find.byKey(const Key('settings.themeRefused.bad.json')),
          findsOneWidget);
      await tester.tap(find.byKey(const Key('settings.themePack.synthwave')));
      await tester.pump();
      expect(c.settings.themePack.id, 'synthwave');
      expect(find.byType(SynthwaveScene), findsWidgets);
      c.dispose();
    });
  });

  group('Synthwave goldens', () {
    for (final (name, at) in [('day', kNoon), ('night', kNight)]) {
      testWidgets('synthwave $name', (tester) async {
        final c = await pumpDash(
            tester,
            controllerFor(FakeBackend(values: parkedTampa()),
                clock: () => at,
                settings: DashSettings.memory(
                    themePack: 'synthwave',
                    timeZone: 'America/New_York',
                    themes: shippedThemes())));
        await expectLater(find.byType(MaterialApp),
            matchesGoldenFile('goldens/synthwave_$name.png'));
        c.dispose();
      });
    }

    testWidgets('synthwave settings display (night)', (tester) async {
      final c = await pumpDash(
          tester,
          controllerFor(FakeBackend(values: parkedTampa()),
              clock: () => kNight,
              app: 'builtin.settings',
              page: 'display',
              settings: DashSettings.memory(
                  themePack: 'synthwave',
                  timeZone: 'America/New_York',
                  themes: shippedThemes())));
      await expectLater(find.byType(MaterialApp),
          matchesGoldenFile('goldens/synthwave_settings_display_night.png'));
      c.dispose();
    });
  });
}
