// Themes as data: the theme file format, the rules every theme meets, the
// registry and the scene library.
import 'dart:convert';

import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, Object?> palette(CartPalette p) => {
      'brightness': p.brightness.name,
      for (final (k, c) in [
        ('background', p.background),
        ('surface', p.surface),
        ('surfaceHigh', p.surfaceHigh),
        ('line', p.line),
        ('grid', p.grid),
        ('text', p.text),
        ('textDim', p.textDim),
        ('textFaint', p.textFaint),
        ('accent', p.accent),
        ('charge', p.charge),
        ('warn', p.warn),
        ('fault', p.fault),
        ('archFill', p.archFill),
        ('shadow', p.shadow),
      ])
        k: '#${c.toARGB32().toRadixString(16).padLeft(8, '0').substring(2)}',
    };

/// A valid file: Classic's palettes under another id and the Synthwave
/// scene, with [edit] applied.
String file([void Function(Map<String, Object?> j)? edit]) {
  final j = <String, Object?>{
    'schema': 1,
    'id': 'test-theme',
    'name': 'Test',
    'blurb': 'A test theme',
    'scene': 'synthwave',
    'day': palette(CartPalette.day),
    'night': {...palette(CartPalette.night), 'glow': .5},
  };
  edit?.call(j);
  return jsonEncode(j);
}

void main() {
  group('reading a theme file', () {
    test('a valid file is a theme with its scene, palettes and glow', () {
      final r = readThemeFile(file());
      expect(r.problems, isEmpty);
      final t = r.pack!;
      expect(t.id, 'test-theme');
      expect(t.name, 'Test');
      expect(t.scene, StageScene.synthwave);
      expect(t.day.text, CartPalette.day.text);
      expect(t.day.glow, 0);
      expect(t.night.glow, .5);
      expect(t.night.isNight, isTrue);
    });

    for (final (what, edit, says)
        in <(String, void Function(Map<String, Object?>), String)>[
      ('a wrong schema', (j) => j['schema'] = 2, 'schema must be 1'),
      ('a missing name', (j) => j.remove('name'), '"name"'),
      ('a bad id', (j) => j['id'] = 'Bad Id', '"id"'),
      ('an unknown scene', (j) => j['scene'] = 'moon', 'scene library'),
      (
        'a bad colour',
        (j) => (j['day']! as Map)['text'] = 'red',
        'day: "text"'
      ),
      (
        'a missing colour',
        (j) => (j['night']! as Map).remove('accent'),
        'night: "accent"'
      ),
      (
        'glow out of range',
        (j) => (j['night']! as Map)['glow'] = 2,
        'night: "glow"'
      ),
      (
        'unreadable text',
        (j) => (j['day']! as Map)['text'] = '#DDDDDD',
        'day: text on background'
      ),
      (
        'faint secondary text',
        (j) => (j['night']! as Map)['textDim'] = '#3A3A3A',
        'night: textDim'
      ),
      (
        'the wrong brightness for its slot',
        (j) => (j['day']! as Map)['brightness'] = 'dark',
        'day: "brightness" must be "light"'
      ),
      (
        'see-through text',
        (j) => (j['day']! as Map)['text'] = '#001A0B2E',
        'day: "text" must be opaque'
      ),
      (
        'nearly see-through text',
        (j) => (j['night']! as Map)['textDim'] = '#F0C9B8E8',
        'night: "textDim" must be opaque'
      ),
      (
        'a see-through background',
        (j) => (j['night']! as Map)['background'] = '#80111315',
        'night: "background" must be opaque'
      ),
      (
        'day and night swapped',
        (j) {
          final d = j['day'];
          j['day'] = j['night'];
          j['night'] = d;
        },
        'day: "brightness" must be "light"'
      ),
    ]) {
      test('$what is refused, saying why', () {
        final r = readThemeFile(file(edit));
        expect(r.ok, isFalse);
        expect(r.pack, isNull);
        expect(r.problems.join('\n'), contains(says));
      });
    }

    test('not JSON, or not an object, is refused and does not throw', () {
      expect(readThemeFile('{').problems.single, startsWith('not JSON'));
      expect(readThemeFile('[1]').problems, ['not a JSON object']);
    });

    test('colours: #RRGGBB is opaque, #AARRGGBB keeps its alpha', () {
      expect(parseThemeColor('#FF2E97'), const Color(0xFFFF2E97));
      expect(parseThemeColor('#80FF2E97'), const Color(0x80FF2E97));
      expect(parseThemeColor('FF2E97'), isNull);
      expect(parseThemeColor('#FF2E9'), isNull);
    });
  });

  group('the rules', () {
    for (final t in ThemePack.builtIn) {
      test('built-in ${t.name} meets them', () {
        expect(ThemeRules.check(t), isEmpty);
      });
    }

    test('contrast ratio: black on white is 21, a colour on itself 1', () {
      expect(contrastRatio(Colors.black, Colors.white), closeTo(21, .01));
      expect(contrastRatio(Colors.red, Colors.red), closeTo(1, .001));
    });
  });

  group('the registry', () {
    test('built-ins first, files after; an id is taken once', () {
      final r = ThemeRegistry();
      expect(r.all, ThemePack.builtIn);
      expect(r.addFile('a.json', file()), isTrue);
      expect(r.all.last.id, 'test-theme');
      expect(r.addFile('b.json', file()), isFalse);
      expect(r.refused['b.json']!.single, contains('already a theme'));
      expect(r.addFile('c.json', file((j) => j['id'] = 'classic')), isFalse);
      expect(r.all.length, ThemePack.builtIn.length + 1);
    });

    test('a refused file is recorded with its reasons', () {
      final r = ThemeRegistry();
      expect(r.addFile('bad.json', file((j) => j['scene'] = 'moon')), isFalse);
      expect(r.refused['bad.json']!.join(), contains('scene library'));
      expect(r.has('test-theme'), isFalse);
    });

    test('an unknown id is Classic', () {
      expect(ThemeRegistry().byId('gone'), ThemePack.classic);
      expect(ThemeRegistry().byId(null), ThemePack.classic);
    });
  });

  group('the scene library', () {
    test('ids are unique and found by id', () {
      final ids = StageScene.library.map((s) => s.id).toList();
      expect(ids.toSet().length, ids.length);
      for (final s in StageScene.library) {
        expect(StageScene.byId(s.id), same(s));
      }
      expect(StageScene.byId('nope'), isNull);
    });

    test('only the island scene follows the real sky', () {
      expect([
        for (final s in StageScene.library)
          if (s.followsSky) s.id
      ], [
        'island'
      ]);
    });
  });

  group('glow', () {
    test('none by default; still hero figures glow when the palette does', () {
      expect(CartPalette.night.glowFor(Colors.white), isNull);
      expect(const CartType(CartPalette.night).speed.shadows, isNull);
      const neon = CartPalette(
        brightness: Brightness.dark,
        background: Color(0xFF000000),
        surface: Color(0xFF111111),
        surfaceHigh: Color(0xFF222222),
        line: Color(0xFF333333),
        grid: Color(0xFFFF2E97),
        text: Color(0xFFFFFFFF),
        textDim: Color(0xFFCCCCCC),
        textFaint: Color(0xFF777777),
        accent: Color(0xFF2DE2E6),
        charge: Color(0xFF5CFF8A),
        warn: Color(0xFFFFB627),
        fault: Color(0xFFFF4D4D),
        archFill: Color(0xFFFF2E97),
        shadow: Color(0xFF000000),
        glow: 1,
      );
      final s = neon.glowFor(neon.text)!;
      expect(s, hasLength(2));
      expect(s.last.color.toARGB32() & 0xFFFFFF, 0x2DE2E6,
          reason: 'the outer glow is in the accent');
      expect(const CartType(neon).numberXL.shadows, isNotNull);
      expect(const CartType(neon).speed.shadows, isNull,
          reason: 'the moving speed does not glow');
      expect(const CartType(neon).label.shadows, isNull,
          reason: 'only hero figures glow');
    });
  });
}
