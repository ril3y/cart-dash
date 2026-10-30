import 'dart:async';
import 'dart:convert';

import 'package:cart_core/cart_core.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The relay box's settings kept between runs (`relay.v1`): the bound box,
/// the accessory map, which channels were on (opt-in restore at key-on),
/// the controllers Cart Dash enrolled and the owner's "unknown speed is
/// parked" override (docs/specs/relay-box-and-mesh-integration.md §6).
///
/// Kept apart from `settings.v1` so a relay switching (which saves the
/// last-on set) never rebuilds the whole dash.
class PrefsRelayStore extends ChangeNotifier implements RelayBoxStore {
  PrefsRelayStore._(this._prefs);

  /// In memory only (tests, goldens).
  factory PrefsRelayStore.memory(
          {BoxBinding? binding,
          AccessoryMap? map,
          bool unknownSpeedIsParked = false}) =>
      PrefsRelayStore._(null)
        .._binding = binding
        .._map = map
        .._unknownSpeedIsParked = unknownSpeedIsParked;

  static const key = 'relay.v1';

  static Future<PrefsRelayStore> load(SharedPreferencesAsync prefs) async {
    final s = PrefsRelayStore._(prefs);
    final raw = await prefs.getString(key);
    if (raw != null) {
      s._stored = true;
      try {
        s._fromJson(jsonDecode(raw) as Map<String, dynamic>);
      } on Object catch (e) {
        debugPrint('relay: ignoring unreadable $key: $e');
      }
    }
    return s;
  }

  final SharedPreferencesAsync? _prefs;
  bool _stored = false;
  BoxBinding? _binding;
  AccessoryMap? _map;
  Set<String> _lastOn = {};
  Set<String> _enrolled = {};
  bool _unknownSpeedIsParked = false;

  @override
  BoxBinding? get binding => _binding;

  @override
  void setBinding(BoxBinding? binding) {
    _binding = binding;
    _changed();
  }

  @override
  AccessoryMap get accessoryMap => _map ?? AccessoryMap.defaults;

  @override
  void setAccessoryMap(AccessoryMap map) {
    _map = map;
    _changed();
  }

  /// The map as saved (null: never edited, [accessoryMap] is the defaults).
  AccessoryMap? get savedMap => _map;

  /// Whether `relay.v1` existed at load (the box was used before).
  bool get stored => _stored;

  @override
  Set<String> get lastOn => _lastOn;

  @override
  void setLastOn(Set<String> ids) {
    _lastOn = {...ids};
    _save();
  }

  @override
  Set<String> get enrolledControllers => _enrolled;

  @override
  bool get unknownSpeedIsParked => _unknownSpeedIsParked;
  set unknownSpeedIsParked(bool v) {
    _unknownSpeedIsParked = v;
    _changed();
  }

  void _changed() {
    notifyListeners();
    _save();
  }

  void _save() {
    final p = _prefs;
    if (p != null) unawaited(p.setString(key, jsonEncode(_toJson())));
  }

  Map<String, Object?> _toJson() => {
        if (_binding != null) 'binding': _binding!.toJson(),
        if (_map != null) 'accessories': _map!.toJson(),
        'lastOn': [..._lastOn],
        'enrolled': [..._enrolled],
        if (_unknownSpeedIsParked) 'unknownSpeedIsParked': true,
      };

  void _fromJson(Map<String, dynamic> j) {
    _binding = BoxBinding.fromJson(j['binding']);
    final a = j['accessories'];
    if (a != null) {
      // A map this build cannot read drops back to the defaults; the
      // binding and the rest still load.
      try {
        _map = AccessoryMap.fromJson(a);
      } on Object catch (e) {
        debugPrint('relay: ignoring saved accessory map: $e');
      }
    }
    _lastOn = {...((j['lastOn'] as List?) ?? const []).whereType<String>()};
    _enrolled = {...((j['enrolled'] as List?) ?? const []).whereType<String>()};
    _unknownSpeedIsParked = j['unknownSpeedIsParked'] == true;
  }
}
