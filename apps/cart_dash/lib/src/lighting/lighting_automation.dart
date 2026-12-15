import 'dart:async';

import 'package:cart_core/cart_core.dart';
import 'package:flutter/foundation.dart';

import 'darkness.dart';
import 'lighting_auto_settings.dart';

export 'lighting_auto_settings.dart'
    show LightOff, LightOn, LightRules, kRunningLights;

/// The inputs the rules read, as last seen.
@immutable
class LightInputs {
  const LightInputs(
      {required this.keyOn,
      required this.headlights,
      required this.dark,
      required this.charging});

  /// Counts key-ons, so a key-off and on again is a change even though the
  /// key reads on both times.
  final int keyOn;

  /// The cart's headlights (ILL, `body.lights`); null = not sensed.
  final bool? headlights;

  /// Dusk to dawn; null = no position yet.
  final bool? dark;

  /// Plugged in to the charger (charging, or done and still plugged in).
  final bool? charging;

  /// The values [rules] read, to tell when one of them changes.
  List<Object?> seenBy(LightRules rules) => [
        if (rules.on.contains(LightOn.key)) keyOn,
        if (rules.on.contains(LightOn.headlights) ||
            rules.off.contains(LightOff.headlightsOff))
          headlights,
        if (rules.on.contains(LightOn.dark)) dark,
        if (rules.off.contains(LightOff.charging)) charging,
      ];
}

/// What a light's rules want now and which rule decided it.
typedef RuleVerdict = ({bool on, Enum? why});

/// What [rules] want with [inputs], or null when they have no say (no
/// rules, or only Off rules and none holds). Off wins over On.
RuleVerdict? verdict(LightRules rules, LightInputs inputs) {
  if (rules.off.contains(LightOff.charging) && (inputs.charging ?? false)) {
    return (on: false, why: LightOff.charging);
  }
  if (rules.off.contains(LightOff.headlightsOff) &&
      inputs.headlights == false) {
    return (on: false, why: LightOff.headlightsOff);
  }
  // An explicit off rule can still act. Otherwise wait for the pack to
  // confirm unplugged before letting an on rule energize the light.
  if (rules.off.contains(LightOff.charging) && inputs.charging == null) {
    return null;
  }
  if (rules.on.isEmpty) return null;
  for (final r in LightOn.values) {
    if (!rules.on.contains(r)) continue;
    final holds = switch (r) {
      LightOn.key => true,
      LightOn.headlights => inputs.headlights ?? false,
      LightOn.dark => inputs.dark ?? false,
    };
    if (holds) return (on: true, why: r);
  }
  return (on: false, why: null);
}

/// Lighting's rules (relay spec §3 "Automations"; owner, 2026-10-27). Each
/// switched light (a latching relay-box function) may have On rules (Key
/// on, Headlights on, Dark) and Off rules (Charging, Headlights off; Off
/// wins). The inputs are signals: the pack's `battery.*`, ILL's
/// `body.lights`, the [DarknessSource]; the box being connected is the key.
/// Lighting decides and issues the same command a tap would, through the
/// same [AccessoryCommandPort]: the relay layer just switches.
///
/// **A manual change wins** (a tap, the Home widget, a remote): the light
/// is left alone until one of its own rule inputs next changes.
/// **All lights off** holds every light off until the next key-on.
///
/// Key-on: the box becoming ready after being away for at least
/// [keyOffAfter] (it is on ACC), or the first ready after the head unit
/// starts. A shorter drop (a USB glitch, a box restart) is neither a
/// key-on nor a manual change. Ticked on bus changes (no timer of its own).
class LightingAutomation extends ChangeNotifier {
  LightingAutomation({
    required AccessoryCommandPort Function() port,
    required VehicleBus Function() bus,
    required this.settings,
    required DarknessSource darkness,
    required DateTime Function() clock,
  })  : _port = port,
        _bus = bus,
        _darkness = darkness,
        _now = clock;

  final AccessoryCommandPort Function() _port;
  final VehicleBus Function() _bus;
  final LightingAutoSettings settings;
  final DarknessSource _darkness;
  final DateTime Function() _now;

  /// The box away this long means the key was off.
  static const Duration keyOffAfter = Duration(seconds: 30);

  /// A readback this soon after our own command is ours; the same command
  /// is not sent again sooner.
  static const Duration ownFor = Duration(seconds: 5);

  bool _ready = false;
  int _keyOns = 0;
  DateTime? _downSince;
  bool _held = false;
  LightInputs? _inputs;
  final Map<String, bool?> _last = {};
  final Map<String, (bool, DateTime)> _issued = {};

  /// Lights left to the owner, with the inputs seen when they took over.
  final Map<String, List<Object?>> _manual = {};

  /// The lights rules can switch: latching functions on a relay channel,
  /// never the headlights (the cart's own; even on a relay they are
  /// switched by hand only).
  List<AccessoryConfig> get switched => [
        for (final a in _port().accessories)
          if (a.role != null &&
              a.kind == AccessoryKind.latching &&
              !kHeadlights.contains(a.id))
            a,
      ];

  static const kHeadlights = {'light.low_beam', 'light.high_beam'};

  /// All lights off ran: nothing is switched on until the next key-on.
  bool get held => _held;

  /// [id] was changed by hand and its rules are waiting for an input to
  /// change.
  bool isManual(String id) => _manual.containsKey(id);

  /// The inputs as last seen (null before the box was first ready).
  LightInputs? get inputs => _inputs;

  /// What [id]'s rules want now, or null.
  RuleVerdict? verdictFor(String id) {
    final i = _inputs;
    return i == null ? null : verdict(settings.rulesFor(id), i);
  }

  bool? _readback(String id) {
    final s = _bus().latest(Keys.accessory(id));
    return s == null || !s.isFresh ? null : s.asBool;
  }

  bool? _fresh(String key) {
    final s = _bus().latest(key);
    return s == null || !s.isFresh ? null : s.asBool;
  }

  /// All lights off ran: hold every light off until the next key-on. (The
  /// readback watch would see the changes too; this does not wait.)
  void manualAllOff() {
    _held = true;
    notifyListeners();
  }

  int _generation = 0;

  /// An outstanding command may finish after its backend starts shutting
  /// down. Its result must not start more commands or update a new source.
  void cancelPendingTick() => _generation++;

  @override
  void dispose() {
    cancelPendingTick();
    super.dispose();
  }

  /// Works out what to do now; called on bus changes.
  Future<void> tick() async {
    final generation = _generation;
    final now = _now();
    final link = _bus().latest(Keys.relayLink)?.asString;
    final ready = link == 'ready' || link == 'misconfigured';
    if (!ready) {
      if (_ready) _downSince = now;
      _ready = false;
      return;
    }
    var changed = false;
    if (!_ready) {
      _ready = true;
      final keyOn = _keyOns == 0 ||
          (_downSince != null && now.difference(_downSince!) >= keyOffAfter);
      _downSince = null;
      // The box came back: adopt its readback afresh.
      _last.clear();
      if (keyOn) {
        _keyOns++;
        if (_held) changed = true;
        _held = false;
      }
    }
    final state = _bus().latest(Keys.batteryState);
    final charging =
        state != null && state.isFresh && state.asString == 'charging';
    final inputs = LightInputs(
        keyOn: _keyOns,
        headlights: _fresh(Keys.bodyLights),
        dark: _darkness.isDark(now),
        charging: charging ? true : _fresh(Keys.batteryPlugged));
    final before = _inputs;
    _inputs = inputs;
    if (before == null ||
        before.headlights != inputs.headlights ||
        before.dark != inputs.dark ||
        before.charging != inputs.charging ||
        before.keyOn != inputs.keyOn) {
      changed = true;
    }
    for (final a in switched) {
      final rules = settings.rulesFor(a.id);
      if (_watchManual(a.id, now, inputs.seenBy(rules))) changed = true;
      final took = _manual[a.id];
      if (took != null && !listEquals(took, inputs.seenBy(rules))) {
        _manual.remove(a.id);
        changed = true;
      }
      if (_held || _manual.containsKey(a.id)) continue;
      final want = verdict(rules, inputs);
      final have = _readback(a.id);
      if (want == null || have == null || have == want.on) continue;
      final sent = _issued[a.id];
      if (sent != null &&
          sent.$1 == want.on &&
          now.difference(sent.$2) < ownFor) {
        continue;
      }
      await _issue(a.id, on: want.on, generation: generation);
      if (generation != _generation) return;
    }
    if (changed) notifyListeners();
  }

  /// A readback change nobody here asked for: the owner took over [id].
  bool _watchManual(String id, DateTime now, List<Object?> seen) {
    final v = _readback(id);
    final was = _last[id];
    _last[id] = v;
    if (was == null || v == null || v == was) return false;
    final ours = _issued[id];
    if (ours != null && ours.$1 == v && now.difference(ours.$2) <= ownFor) {
      return false;
    }
    _manual[id] = seen;
    return true;
  }

  Future<void> _issue(String id,
      {required bool on, required int generation}) async {
    _issued[id] = (on, _now());
    try {
      await _port().set(id, on: on, from: AccessorySurface.automation);
    } finally {
      if (generation == _generation) {
        _issued[id] = (on, _now());
        _last[id] = _readback(id);
      }
    }
  }
}
