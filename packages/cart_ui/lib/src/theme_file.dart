import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'theme_pack.dart';
import 'tokens.dart';

/// Themes as data: a theme file (JSON) names a scene from the library and
/// gives a day and a night palette. Read with [readThemeFile]; checked
/// against [ThemeRules] before it is used. The format is documented in
/// docs/themes.md.
///
/// ```json
/// {
///   "schema": 1,
///   "id": "synthwave",
///   "name": "Synthwave",
///   "blurb": "Neon grid and a striped sun",
///   "scene": "synthwave",
///   "day":   { "brightness": "light", "background": "#F6EEFB", ... },
///   "night": { "brightness": "dark",  "background": "#0F0820", ... }
/// }
/// ```
const int themeFileSchema = 1;

/// The palette fields a theme file must give, in the order the docs list
/// them. `sun`, `moon` and `glow` are optional.
const List<String> themePaletteColors = [
  'background',
  'surface',
  'surfaceHigh',
  'line',
  'grid',
  'text',
  'textDim',
  'textFaint',
  'accent',
  'charge',
  'warn',
  'fault',
  'archFill',
  'shadow',
];

/// A theme file read: the theme, or why it was refused (never both).
@immutable
class ThemeFileResult {
  const ThemeFileResult._(this.pack, this.problems);
  final ThemePack? pack;

  /// Each reason the file was refused, in words; empty when [pack] is set.
  final List<String> problems;

  bool get ok => pack != null;
}

/// Reads one theme file. Never throws: a broken file comes back with its
/// problems, so one bad file cannot stop the dash from starting.
ThemeFileResult readThemeFile(String source) {
  final problems = <String>[];
  Object? json;
  try {
    json = jsonDecode(source);
  } on FormatException catch (e) {
    return ThemeFileResult._(null, ['not JSON: ${e.message}']);
  }
  if (json is! Map<String, Object?>) {
    return const ThemeFileResult._(null, ['not a JSON object']);
  }
  final schema = json['schema'];
  if (schema != themeFileSchema) {
    problems.add('schema must be $themeFileSchema (is $schema)');
  }
  String? text(String key, {bool required = true}) {
    final v = json! as Map<String, Object?>;
    final x = v[key];
    if (x is String && x.trim().isNotEmpty) return x.trim();
    if (required) problems.add('"$key" must be a non-empty string');
    return null;
  }

  final id = text('id');
  if (id != null && !RegExp(r'^[a-z][a-z0-9_-]{1,31}$').hasMatch(id)) {
    problems.add('"id" must be 2-32 lowercase letters, digits, - or _ '
        '(starting with a letter)');
  }
  final name = text('name');
  final blurb = text('blurb');
  final sceneId = text('scene');
  final scene = sceneId == null ? null : StageScene.byId(sceneId);
  if (sceneId != null && scene == null) {
    problems.add('"scene" "$sceneId" is not in the scene library '
        '(${StageScene.library.map((s) => s.id).join(', ')})');
  }
  final day = _palette(json['day'], 'day', Brightness.light, problems);
  final night = _palette(json['night'], 'night', Brightness.dark, problems);
  if (problems.isNotEmpty) return ThemeFileResult._(null, problems);
  final pack = ThemePack(
    id: id!,
    name: name!,
    blurb: blurb!,
    day: day!,
    night: night!,
    scene: scene!,
  );
  final rules = ThemeRules.check(pack);
  if (rules.isNotEmpty) return ThemeFileResult._(null, rules);
  return ThemeFileResult._(pack, const []);
}

CartPalette? _palette(
    Object? json, String which, Brightness want, List<String> problems) {
  if (json is! Map<String, Object?>) {
    problems.add('"$which" must be an object of colours');
    return null;
  }
  final before = problems.length;
  final b = json['brightness'];
  final brightness = switch (b) {
    'light' => Brightness.light,
    'dark' => Brightness.dark,
    _ => null,
  };
  if (brightness == null) {
    problems.add('$which: "brightness" must be "light" or "dark"');
  } else if (brightness != want) {
    // Day is the light look, night the dark one: swapped, Day would show
    // the dark palette.
    problems.add('$which: "brightness" must be "${want.name}" (the $which '
        'look), not "${brightness.name}"');
  }
  Color? color(String key, {bool required = true}) {
    final v = json[key];
    if (v == null && !required) return null;
    final c = v is String ? parseThemeColor(v) : null;
    if (c == null) {
      problems.add('$which: "$key" must be a colour like "#RRGGBB" or '
          '"#AARRGGBB"');
    }
    return c;
  }

  final c = {for (final k in themePaletteColors) k: color(k)};
  final sun = color('sun', required: false);
  final moon = color('moon', required: false);
  final g = json['glow'];
  double glow = 0;
  if (g != null) {
    if (g is num && g >= 0 && g <= 1) {
      glow = g.toDouble();
    } else {
      problems.add('$which: "glow" must be a number from 0 to 1');
    }
  }
  if (problems.length > before) return null;
  return CartPalette(
    brightness: brightness!,
    background: c['background']!,
    surface: c['surface']!,
    surfaceHigh: c['surfaceHigh']!,
    line: c['line']!,
    grid: c['grid']!,
    text: c['text']!,
    textDim: c['textDim']!,
    textFaint: c['textFaint']!,
    accent: c['accent']!,
    charge: c['charge']!,
    warn: c['warn']!,
    fault: c['fault']!,
    archFill: c['archFill']!,
    shadow: c['shadow']!,
    sun: sun ?? const Color(0xFFF6B73C),
    moon: moon ?? const Color(0xFFECE8DC),
    glow: glow,
  );
}

/// `#RRGGBB` or `#AARRGGBB`; null otherwise.
Color? parseThemeColor(String s) {
  final m = RegExp(r'^#([0-9a-fA-F]{6}|[0-9a-fA-F]{8})$').firstMatch(s.trim());
  if (m == null) return null;
  final hex = m.group(1)!;
  final v = int.parse(hex, radix: 16);
  return Color(hex.length == 6 ? 0xFF000000 | v : v);
}

/// What every theme must meet to be shown, built in or from a file: words
/// stay readable on the panes and cards while moving. Checked for both
/// palettes.
abstract final class ThemeRules {
  /// Main text over the background and the cards (WCAG AAA body text).
  static const double text = 7;

  /// Secondary text (labels, units) over the background and the cards.
  static const double textDim = 4.5;

  /// The rules [pack] breaks, in words; empty when it passes.
  static List<String> check(ThemePack pack) => [
        ..._palette(pack.day, 'day'),
        ..._palette(pack.night, 'night'),
      ];

  static List<String> _palette(CartPalette p, String which) {
    final out = <String>[];
    // Contrast is measured on the colours as given: the inks and grounds
    // it covers must be opaque, or a see-through text could pass.
    for (final (name, c) in [
      ('background', p.background),
      ('surface', p.surface),
      ('text', p.text),
      ('textDim', p.textDim),
    ]) {
      if (c.a < 1) {
        out.add('$which: "$name" must be opaque (no alpha)');
      }
    }
    if (out.isNotEmpty) return out;
    for (final (name, fg, min) in [
      ('text', p.text, text),
      ('textDim', p.textDim, textDim),
    ]) {
      for (final (bgName, bg) in [
        ('background', p.background),
        ('surface', p.surface),
      ]) {
        final r = contrastRatio(fg, bg);
        if (r < min) {
          out.add('$which: $name on $bgName is ${r.toStringAsFixed(1)}:1, '
              'needs ${min.toStringAsFixed(1)}:1');
        }
      }
    }
    // The brightness says which way the text goes: dark text on a light
    // page, or light on dark.
    final light = p.background.computeLuminance() > p.text.computeLuminance();
    if (light != (p.brightness == Brightness.light)) {
      out.add('$which: "brightness" is ${p.brightness.name} but the '
          'background is ${light ? 'lighter' : 'darker'} than the text');
    }
    if (p.glow < 0 || p.glow > 1) out.add('$which: glow must be 0..1');
    return out;
  }
}

/// WCAG contrast ratio of two opaque colours, 1..21.
double contrastRatio(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  return (math.max(la, lb) + .05) / (math.min(la, lb) + .05);
}

/// The themes the dash can show: the built-in ones, then those read from
/// theme files. One per id; a later theme with a taken id is refused.
class ThemeRegistry {
  ThemeRegistry({List<ThemePack> builtIn = ThemePack.builtIn})
      : _all = [...builtIn];

  final List<ThemePack> _all;

  /// Theme files refused, by file name: the reasons, to show in Settings.
  final Map<String, List<String>> refused = {};

  List<ThemePack> get all => List.unmodifiable(_all);

  /// Adds [pack] unless its id is taken; returns whether it was added.
  bool add(ThemePack pack, {String? source}) {
    if (_all.any((t) => t.id == pack.id)) {
      refused[source ?? pack.id] = ['id "${pack.id}" is already a theme'];
      return false;
    }
    _all.add(pack);
    return true;
  }

  /// Reads one theme file and adds it, or records why not ([refused]).
  bool addFile(String name, String source) {
    final r = readThemeFile(source);
    if (!r.ok) {
      refused[name] = r.problems;
      return false;
    }
    return add(r.pack!, source: name);
  }

  /// The theme with [id]; Classic for null or an unknown id.
  ThemePack byId(String? id) =>
      _all.firstWhere((t) => t.id == id, orElse: () => ThemePack.classic);

  /// Whether [id] names a theme here.
  bool has(String? id) => _all.any((t) => t.id == id);
}
