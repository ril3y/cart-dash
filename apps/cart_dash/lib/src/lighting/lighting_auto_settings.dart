import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The running lights function.
const String kRunningLights = 'light.running';

/// What turns a switched light on (any one is enough).
enum LightOn {
  /// The key is on (the relay box is connected).
  key,

  /// The cart's headlights are on (sensed from ILL, `body.lights`).
  headlights,

  /// Dusk to dawn (the darkness source).
  dark,
}

/// What turns it off (any one, and it wins over [LightOn]).
enum LightOff {
  /// Plugged in to the charger.
  charging,

  /// The cart's headlights are off.
  headlightsOff,
}

/// One switched light's rules (relay spec §3 "Automations"). Empty = manual
/// only. With [on] rules the light follows them (off when none holds);
/// with only [off] rules it is just switched off when one holds.
@immutable
class LightRules {
  const LightRules({this.on = const {}, this.off = const {}});

  static const none = LightRules();

  final Set<LightOn> on;
  final Set<LightOff> off;

  bool get isEmpty => on.isEmpty && off.isEmpty;

  LightRules toggleOn(LightOn r) => LightRules(
      on: on.contains(r) ? ({...on}..remove(r)) : {...on, r}, off: off);
  LightRules toggleOff(LightOff r) => LightRules(
      on: on, off: off.contains(r) ? ({...off}..remove(r)) : {...off, r});

  Map<String, Object?> toJson() => {
        'on': [
          for (final r in LightOn.values)
            if (on.contains(r)) r.name
        ],
        'off': [
          for (final r in LightOff.values)
            if (off.contains(r)) r.name
        ],
      };

  static LightRules fromJson(Object? j) {
    if (j is! Map) return none;
    Set<T> names<T extends Enum>(Object? list, List<T> values) => {
          if (list is List)
            for (final n in list)
              if (values.asNameMap()[n] case final v?) v,
        };
    return LightRules(
        on: names(j['on'], LightOn.values),
        off: names(j['off'], LightOff.values));
  }

  @override
  bool operator ==(Object other) =>
      other is LightRules &&
      setEquals(other.on, on) &&
      setEquals(other.off, off);

  @override
  int get hashCode =>
      Object.hash(Object.hashAllUnordered(on), Object.hashAllUnordered(off));

  @override
  String toString() => 'LightRules(on: $on, off: $off)';
}

/// Lighting › Automatic (`lighting.auto.v2`): each switched light's rules.
/// A light the owner never touched has its default: the running lights on
/// with the key and off while charging, everything else manual only. (No
/// headlight rules: the cart's own hand control switches the headlights;
/// owner, 2026-10-27.)
class LightingAutoSettings extends ChangeNotifier {
  LightingAutoSettings._(this._prefs);

  /// In memory only (tests, goldens); [rules] replace the defaults for
  /// the lights named.
  factory LightingAutoSettings.memory(
          {Map<String, LightRules> rules = const {}}) =>
      LightingAutoSettings._(null).._rules.addAll(rules);

  /// No rules at all (tests that want only their own commands).
  factory LightingAutoSettings.manual() =>
      LightingAutoSettings.memory(rules: {kRunningLights: LightRules.none});

  static const key = 'lighting.auto.v2';

  /// The first version: daytime running lights on or off.
  static const _v1 = 'lighting.auto.v1';

  static const Map<String, LightRules> defaults = {
    kRunningLights: LightRules(on: {LightOn.key}, off: {LightOff.charging}),
  };

  static Future<LightingAutoSettings> load(SharedPreferencesAsync prefs) async {
    final s = LightingAutoSettings._(prefs);
    try {
      final raw = await prefs.getString(key);
      if (raw != null) {
        final j = jsonDecode(raw) as Map<String, dynamic>;
        final rules = j['rules'];
        if (rules is Map) {
          for (final e in rules.entries) {
            if (e.key is String) {
              s._rules[e.key as String] = LightRules.fromJson(e.value);
            }
          }
        }
      } else if (await prefs.getString(_v1) case final old?) {
        // Daytime running lights switched off there: no rules here.
        if ((jsonDecode(old) as Map)['runningLights'] == false) {
          s._rules[kRunningLights] = LightRules.none;
        }
      }
    } on Object catch (e) {
      debugPrint('lighting: ignoring unreadable $key: $e');
    }
    return s;
  }

  final SharedPreferencesAsync? _prefs;
  final Map<String, LightRules> _rules = {};

  /// [id]'s rules: the owner's, else the default.
  LightRules rulesFor(String id) =>
      _rules[id] ?? defaults[id] ?? LightRules.none;

  void setRules(String id, LightRules rules) {
    _rules[id] = rules;
    notifyListeners();
    final p = _prefs;
    if (p == null) return;
    unawaited(p.setString(
        key,
        jsonEncode({
          'rules': {for (final e in _rules.entries) e.key: e.value.toJson()},
        })));
  }
}
