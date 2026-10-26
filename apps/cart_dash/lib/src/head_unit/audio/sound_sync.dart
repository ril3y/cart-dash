import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../settings.dart';
import 'head_unit_audio.dart';
import 'sound_profile.dart';

/// Keeps the head unit's sound in line with the owner's [SoundProfile]
/// while "Cart Dash controls sound" is on (docs/specs/head-unit-audio-eq.md,
/// "Ownership and persistence"):
/// - nothing is ever sent while it is off;
/// - turning it on sends the whole profile;
/// - edits are sent as they happen (at most one send per [throttle], the
///   last edit always goes out);
/// - [start] sends it once now and again at each of [reapplyAfter], because
///   the vendor Sound app replays its own saved frames when its process
///   starts at boot (Cart Dash, the launcher, starts at about the same time);
/// - [reapply] sends it again on demand (the page's Re-apply button).
class SoundSync extends ChangeNotifier {
  SoundSync(this.audio, this.settings,
      {this.throttle = const Duration(milliseconds: 150),
      this.reapplyAfter = const [Duration(seconds: 20), Duration(seconds: 60)],
      DateTime Function()? clock})
      : _clock = clock ?? DateTime.now;

  final HeadUnitAudio audio;
  final DashSettings settings;
  final Duration throttle;
  final List<Duration> reapplyAfter;
  final DateTime Function() _clock;

  final _timers = <Timer>[];
  Timer? _pending;
  DateTime? _lastSendStart;
  bool _wasOn = false;
  SoundProfile? _seen;
  bool _started = false;

  /// When the profile last went out in full or in part, and the last error
  /// (null once a send succeeds).
  DateTime? get lastSentAt => _lastSentAt;
  DateTime? _lastSentAt;
  String? get lastError => _lastError;
  String? _lastError;

  void start() {
    if (_started) return;
    _started = true;
    _wasOn = settings.soundControl;
    _seen = settings.soundProfile;
    settings.addListener(_settingsChanged);
    if (_wasOn) unawaited(_send(force: true));
    for (final d in reapplyAfter) {
      _timers.add(Timer(d, () {
        if (settings.soundControl) unawaited(_send(force: true));
      }));
    }
  }

  /// Sends the whole profile again (only while control is on).
  Future<void> reapply() async {
    if (settings.soundControl) await _send(force: true);
  }

  void _settingsChanged() {
    final on = settings.soundControl;
    final p = settings.soundProfile;
    final turnedOn = on && !_wasOn;
    final changed = p != _seen;
    _wasOn = on;
    _seen = p;
    if (!on) {
      _pending?.cancel();
      _pending = null;
      return;
    }
    if (turnedOn) {
      _pending?.cancel();
      _pending = null;
      unawaited(_send(force: true));
    } else if (changed) {
      _schedule();
    }
  }

  void _schedule() {
    if (_pending != null) return;
    final since = _lastSendStart == null
        ? throttle
        : _clock().difference(_lastSendStart!);
    final wait = since >= throttle ? Duration.zero : throttle - since;
    _pending = Timer(wait, () {
      _pending = null;
      if (settings.soundControl) unawaited(_send(force: false));
    });
  }

  Future<void> _send({required bool force}) async {
    _lastSendStart = _clock();
    final r = await audio.apply(settings.soundProfile, force: force);
    if (r.ok) {
      if (r.sent > 0 || force) _lastSentAt = _clock();
      _lastError = null;
    } else {
      _lastError = r.error;
      debugPrint('sound: ${r.error}');
    }
    notifyListeners();
  }

  @override
  void dispose() {
    settings.removeListener(_settingsChanged);
    for (final t in _timers) {
      t.cancel();
    }
    _pending?.cancel();
    super.dispose();
  }
}
