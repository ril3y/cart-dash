import 'dart:async';

import 'package:cart_core/cart_core.dart';
import 'package:flutter/foundation.dart';

import 'darkness.dart';
import 'lighting_auto_settings.dart';

/// The running lights function.
const String kRunningLights = 'light.running';

/// The low beams function.
const String kLowBeams = 'light.low_beam';

/// Lighting's automations (owner, 2026-10-27; relay spec §3
/// "Automations"): daytime running lights and auto headlights. The relay
/// layer stays dumb: these issue the same commands a tap would, through the
/// same [AccessoryCommandPort] (readback, signals and policy unchanged).
///
/// - **Daytime running lights:** running lights on while the key is on
///   (the box connected means the key is on).
/// - **Auto headlights:** low beams on from civil dusk to dawn
///   ([DarknessSource]), and off at dawn when [LightingAutoSettings.
///   offAtSunrise] is on. Never off while moving: the dawn turn-off waits
///   until the cart stops.
/// - **A manual change wins until the next transition.** Any change of a
///   function's readback that the automation did not ask for (a tap, All
///   lights off, the Home widget, a remote) pauses that function until the
///   next dusk or dawn (headlights) or the next key-on (both). All lights
///   off is never undone before then.
///
/// Key-on: the box becoming ready after being away for at least
/// [keyOffAfter] (it is on ACC), or the first ready after the head unit
/// starts.
class LightingAutomation extends ChangeNotifier {
  LightingAutomation({
    required AccessoryCommandPort Function() port,
    required VehicleBus Function() bus,
    required DarknessSource darkness,
    required this.settings,
    required DateTime Function() clock,
  })  : _port = port,
        _bus = bus,
        _darkness = darkness,
        _now = clock;

  final AccessoryCommandPort Function() _port;
  final VehicleBus Function() _bus;
  final DarknessSource _darkness;
  final LightingAutoSettings settings;
  final DateTime Function() _now;

  /// The box away this long means the key was off.
  static const Duration keyOffAfter = Duration(seconds: 30);

  /// A readback this soon after our own command is ours.
  static const Duration ownFor = Duration(seconds: 5);

  bool _ready = false;
  bool _everReady = false;
  DateTime? _downSince;
  bool? _lastDark;
  bool _dawnOffPending = false;
  final Map<String, bool?> _last = {};
  final Set<String> _paused = {};
  final Map<String, (bool, DateTime)> _issued = {};
  final Set<String> _busy = {};

  bool _mapped(String id) =>
      _port().accessories.any((a) => a.id == id && a.role != null);

  /// [id] is on a relay channel.
  bool mapped(String id) => _mapped(id);

  /// Daytime running lights are on (the owner's choice, else on when
  /// running lights are mapped).
  bool get runningLightsOn => settings.runningLights ?? _mapped(kRunningLights);

  /// Auto headlights are on (the owner's choice, else on when low beams are
  /// mapped).
  bool get autoHeadlightsOn => settings.autoHeadlights ?? _mapped(kLowBeams);

  /// [id] is paused by a manual change until its next transition.
  bool paused(String id) => _paused.contains(id);

  /// The dawn turn-off is waiting for the cart to stop.
  bool get dawnOffPending => _dawnOffPending;

  /// Dark now (null: no position yet).
  bool? get dark => _darkness.isDark(_now());

  /// The next dusk or dawn.
  DateTime? get nextChange => _darkness.nextChange(_now());

  bool? _readback(String id) {
    final s = _bus().latest(Keys.accessory(id));
    return s == null || !s.isFresh ? null : s.asBool;
  }

  /// All lights off ran: nothing may relight on its own until the next
  /// transition. (The readback watch would catch it too; this does not
  /// wait for it.)
  void manualAllOff() {
    _paused.addAll([kRunningLights, kLowBeams]);
    _dawnOffPending = false;
    notifyListeners();
  }

  /// Works out what to do now; called on bus changes and a timer.
  Future<void> tick() async {
    final now = _now();
    final link = _bus().latest(Keys.relayLink)?.asString;
    final ready = link == 'ready' || link == 'misconfigured';
    if (!ready) {
      if (_ready) _downSince = now;
      _ready = false;
      return;
    }
    if (!_ready) {
      _ready = true;
      final keyOn = !_everReady ||
          (_downSince != null && now.difference(_downSince!) >= keyOffAfter);
      _everReady = true;
      _downSince = null;
      // The box came back: adopt its readback afresh (a restart that
      // dropped the relays is not the owner's doing).
      _last.clear();
      if (keyOn) {
        _paused.clear();
        _dawnOffPending = false;
        notifyListeners();
      }
    }
    _watchManual(now);
    final dark = _darkness.isDark(now);
    final was = _lastDark;
    _lastDark = dark;
    if (was != null && dark != null && dark != was) {
      // Dusk or dawn: a manual pause on the headlights ends here.
      _paused.remove(kLowBeams);
      _dawnOffPending = !dark && settings.offAtSunrise;
      notifyListeners();
    }

    final port = _port();
    final jobs = <Future<void>>[];
    if (runningLightsOn &&
        _mapped(kRunningLights) &&
        !paused(kRunningLights) &&
        _readback(kRunningLights) == false) {
      jobs.add(_issue(port, kRunningLights, on: true));
    }
    if (autoHeadlightsOn && _mapped(kLowBeams)) {
      if ((dark ?? false) &&
          !paused(kLowBeams) &&
          _readback(kLowBeams) == false) {
        jobs.add(_issue(port, kLowBeams, on: true));
      }
      if (_dawnOffPending) {
        if (paused(kLowBeams) || _readback(kLowBeams) == false) {
          _dawnOffPending = false;
        } else if (!port.moving && (_readback(kLowBeams) ?? false)) {
          // Never off while moving: this waited for the cart to stop.
          _dawnOffPending = false;
          jobs.add(_issue(port, kLowBeams, on: false));
        }
      }
    } else {
      _dawnOffPending = false;
    }
    await Future.wait(jobs);
  }

  /// A readback change the automation did not ask for is the owner's (or a
  /// remote's): pause that function until its next transition.
  void _watchManual(DateTime now) {
    for (final id in [kRunningLights, kLowBeams]) {
      final v = _readback(id);
      final was = _last[id];
      _last[id] = v;
      if (was == null || v == null || v == was) continue;
      final ours = _issued[id];
      if (ours != null && ours.$1 == v && now.difference(ours.$2) <= ownFor) {
        continue;
      }
      if (_busy.contains(id)) continue;
      _paused.add(id);
      if (id == kLowBeams) _dawnOffPending = false;
      notifyListeners();
    }
  }

  Future<void> _issue(AccessoryCommandPort port, String id,
      {required bool on}) async {
    if (!_busy.add(id)) return;
    _issued[id] = (on, _now());
    try {
      await port.set(id, on: on, from: AccessorySurface.automation);
    } finally {
      _busy.remove(id);
      // Our own change is not a manual one.
      _issued[id] = (on, _now());
      _last[id] = _readback(id);
    }
  }
}
