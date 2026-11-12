import 'dart:async';
import 'dart:convert';

import 'package:cart_core/cart_core.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../relay/relay_store.dart';

/// Where the headlight indicator (the status bar's green low-beam
/// telltale, and the headlight rules in Lighting › Automatic) reads the
/// headlights from. More sources go here (a controller digital input, a
/// relay box input); each is offered only where the hardware has it.
enum HeadlightSource {
  /// Nothing senses the headlights: no telltale, no headlight rules.
  none('none', 'Not sensed'),

  /// The head unit's headlight wire (ILL) on the cart's headlight feed.
  headUnitIll('ill', 'Head unit headlight wire (ILL)');

  const HeadlightSource(this.id, this.label);

  /// Saved form.
  final String id;

  /// What Lighting settings call it.
  final String label;

  static HeadlightSource? parse(Object? id) {
    for (final s in values) {
      if (s.id == id) return s;
    }
    return null;
  }
}

/// Lighting settings › Sensing (`sensing.v1`): the owner's headlight input.
/// A new cart starts at [HeadlightSource.none]. Kept apart from
/// `settings.v1`, like the relay store, so it rebuilds only Lighting.
class SensingSettings extends ChangeNotifier {
  SensingSettings._(this._prefs, this._headlights);

  /// In memory only (tests, goldens).
  factory SensingSettings.memory(
          {HeadlightSource headlights = HeadlightSource.none}) =>
      SensingSettings._(null, headlights);

  static const key = 'sensing.v1';

  /// Loads the saved choice. With none saved yet, [relay] migrates: a cart
  /// whose accessory map sensed the low beams from ILL (a saved map with
  /// `light.low_beam` = `sensed:ill`, or a relay store from before the map
  /// was ever edited, when the shipped defaults had it) starts on
  /// [HeadlightSource.headUnitIll]. Sensed entries leave the saved map
  /// either way (they are no longer accessories).
  static Future<SensingSettings> load(SharedPreferencesAsync prefs,
      {PrefsRelayStore? relay}) async {
    final migrated = relay == null ? null : migrateRelayMap(relay);
    final s = SensingSettings._(prefs, HeadlightSource.none);
    try {
      final raw = await prefs.getString(key);
      if (raw != null) {
        final j = jsonDecode(raw) as Map<String, dynamic>;
        s._headlights =
            HeadlightSource.parse(j['headlights']) ?? HeadlightSource.none;
      } else if (migrated != null) {
        s._headlights = migrated;
        s._save();
      }
    } on Object catch (e) {
      debugPrint('sensing: ignoring unreadable $key: $e');
    }
    return s;
  }

  /// What [relay]'s saved accessory map said about the headlights (null:
  /// nothing), dropping its sensed entries.
  @visibleForTesting
  static HeadlightSource? migrateRelayMap(PrefsRelayStore relay) {
    final saved = relay.savedMap;
    if (saved == null) {
      // Never edited: the old shipped defaults (low beams on ILL) applied.
      return relay.stored ? HeadlightSource.headUnitIll : null;
    }
    final low = saved['light.low_beam']?.provider;
    final stripped = saved.withoutSensed();
    if (stripped.accessories.length != saved.accessories.length) {
      relay.setAccessoryMap(stripped);
    }
    return low == const SensedInput('ill') ? HeadlightSource.headUnitIll : null;
  }

  final SharedPreferencesAsync? _prefs;
  HeadlightSource _headlights;

  HeadlightSource get headlights => _headlights;
  set headlights(HeadlightSource v) {
    if (v == _headlights) return;
    _headlights = v;
    notifyListeners();
    _save();
  }

  void _save() {
    final p = _prefs;
    if (p != null) {
      unawaited(p.setString(key, jsonEncode({'headlights': _headlights.id})));
    }
  }
}

/// The headlight input every live backend gets ([input]), following
/// [settings] among the sources this unit [offered].
class SensedLights {
  SensedLights({required this.settings, LightsInput? headUnitIll})
      : _ill = headUnitIll {
    settings.addListener(_apply);
    _apply();
  }

  final SensingSettings settings;
  final LightsInput? _ill;

  /// Handed to cart_core for `body.lights` (real controller data only; the
  /// simulator keeps its own toggle).
  final SelectableLightsInput input = SelectableLightsInput();

  /// The choices Lighting settings shows.
  List<HeadlightSource> get offered => [
        HeadlightSource.none,
        if (_ill != null) HeadlightSource.headUnitIll,
      ];

  /// The source in use: the owner's choice when this unit has it.
  HeadlightSource get active => offered.contains(settings.headlights)
      ? settings.headlights
      : HeadlightSource.none;

  /// Whether anything senses the headlights.
  bool get sensing => active != HeadlightSource.none;

  void _apply() => input.select(switch (active) {
        HeadlightSource.none => null,
        HeadlightSource.headUnitIll => _ill,
      });

  void dispose() {
    settings.removeListener(_apply);
    unawaited(input.dispose());
  }
}
