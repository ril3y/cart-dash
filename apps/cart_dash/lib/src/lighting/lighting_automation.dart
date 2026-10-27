import 'dart:async';

import 'package:cart_core/cart_core.dart';
import 'package:flutter/foundation.dart';

import 'lighting_auto_settings.dart';

/// The running lights function.
const String kRunningLights = 'light.running';

/// Lighting's automation (relay spec §3 "Automations"; owner, 2026-10-27):
/// **daytime running lights**, the running lights on while the key is on
/// (the box connected means the key is on). It issues the same command a
/// tap would, through the same [AccessoryCommandPort]: the relay layer
/// stays dumb, and the readback, signals and policy are unchanged. There
/// are no auto headlights: the cart's own hand control switches them.
///
/// **A manual change wins until the next key-on.** A change of the running
/// lights' readback the automation did not ask for (a tap, All lights off,
/// the Home widget, a remote) pauses it until the next key-on; All lights
/// off is never undone before then.
///
/// Key-on: the box becoming ready after being away for at least
/// [keyOffAfter] (it is on ACC), or the first ready after the head unit
/// starts. A shorter drop (a USB glitch, a box restart) is neither a
/// key-on nor a manual change.
class LightingAutomation extends ChangeNotifier {
  LightingAutomation({
    required AccessoryCommandPort Function() port,
    required VehicleBus Function() bus,
    required this.settings,
    required DateTime Function() clock,
  })  : _port = port,
        _bus = bus,
        _now = clock;

  final AccessoryCommandPort Function() _port;
  final VehicleBus Function() _bus;
  final LightingAutoSettings settings;
  final DateTime Function() _now;

  /// The box away this long means the key was off.
  static const Duration keyOffAfter = Duration(seconds: 30);

  /// A readback this soon after our own command is ours.
  static const Duration ownFor = Duration(seconds: 5);

  bool _ready = false;
  bool _everReady = false;
  DateTime? _downSince;
  bool? _last;
  bool _paused = false;
  (bool, DateTime)? _issued;
  bool _busy = false;

  /// [id] is on a relay channel.
  bool mapped(String id) =>
      _port().accessories.any((a) => a.id == id && a.role != null);

  /// Daytime running lights are on (the owner's choice, else on when
  /// running lights are mapped).
  bool get runningLightsOn => settings.runningLights ?? mapped(kRunningLights);

  /// Paused by a manual change until the next key-on.
  bool get paused => _paused;

  bool? _readback() {
    final s = _bus().latest(Keys.accessory(kRunningLights));
    return s == null || !s.isFresh ? null : s.asBool;
  }

  /// All lights off ran: nothing relights on its own until the next
  /// key-on. (The readback watch would catch it too; this does not wait.)
  void manualAllOff() {
    _paused = true;
    notifyListeners();
  }

  /// Works out what to do now; called on bus changes.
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
      // The box came back: adopt its readback afresh.
      _last = null;
      if (keyOn && _paused) {
        _paused = false;
        notifyListeners();
      }
    }
    _watchManual(now);
    if (runningLightsOn &&
        mapped(kRunningLights) &&
        !_paused &&
        _readback() == false) {
      await _issue(on: true);
    }
  }

  void _watchManual(DateTime now) {
    final v = _readback();
    final was = _last;
    _last = v;
    if (was == null || v == null || v == was || _busy) return;
    final ours = _issued;
    if (ours != null && ours.$1 == v && now.difference(ours.$2) <= ownFor) {
      return;
    }
    _paused = true;
    notifyListeners();
  }

  Future<void> _issue({required bool on}) async {
    if (_busy) return;
    _busy = true;
    _issued = (on, _now());
    try {
      await _port()
          .set(kRunningLights, on: on, from: AccessorySurface.automation);
    } finally {
      _busy = false;
      _issued = (on, _now());
      _last = _readback();
    }
  }
}
