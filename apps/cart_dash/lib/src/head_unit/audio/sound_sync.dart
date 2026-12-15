import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../settings.dart';
import 'head_unit_audio.dart';
import 'sound_profile.dart';

/// Keeps the head unit's sound on the owner's [SoundProfile]
/// (docs/specs/head-unit-audio-eq.md, "Ownership and persistence"). Cart
/// Dash always owns what [audio] sends (QF: the EQ and balance frames):
/// - [start] sends the profile once now and again at each of
///   [reapplyAfter], because the vendor Sound app replays its own saved
///   frames when its process starts at boot (Cart Dash, the launcher,
///   starts at about the same time);
/// - edits are sent as they happen (at most one send per [throttle], the
///   last edit always goes out);
/// - [reapply] sends it again on demand (the Sound app's Re-apply button).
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
  SoundProfile? _seen;
  bool _started = false;
  bool _disposed = false;

  /// When the profile last went out in full or in part, and the last error
  /// (null once a send succeeds).
  DateTime? get lastSentAt => _lastSentAt;
  DateTime? _lastSentAt;
  String? get lastError => _lastError;
  String? _lastError;

  void start() {
    if (_started) return;
    _started = true;
    _seen = settings.soundProfile;
    settings.addListener(_settingsChanged);
    unawaited(_send(force: true));
    for (final d in reapplyAfter) {
      _timers.add(Timer(d, () => unawaited(_send(force: true))));
    }
  }

  /// Sends the whole profile again.
  Future<void> reapply() => _send(force: true);

  void _settingsChanged() {
    final p = settings.soundProfile;
    if (p == _seen) return;
    _seen = p;
    _schedule();
  }

  void _schedule() {
    if (_pending != null) return;
    final since = _lastSendStart == null
        ? throttle
        : _clock().difference(_lastSendStart!);
    final wait = since >= throttle ? Duration.zero : throttle - since;
    _pending = Timer(wait, () {
      _pending = null;
      unawaited(_send(force: false));
    });
  }

  Completer<void>? _sending;
  bool _requested = false;
  bool _force = false;

  Future<void> _send({required bool force}) async {
    if (_disposed) return;
    _requested = true;
    _force |= force;
    final active = _sending;
    if (active != null) return active.future;
    final done = _sending = Completer<void>();
    try {
      while (_requested && !_disposed) {
        final forceFrame = _force;
        final profile = settings.soundProfile;
        _requested = false;
        _force = false;
        _lastSendStart = _clock();
        try {
          final r = await audio.apply(profile, force: forceFrame);
          if (_disposed || settings.soundProfile != profile) continue;
          if (r.ok && (r.sent > 0 || forceFrame)) _lastSentAt = _clock();
          _lastError = r.error;
        } on Object catch (error) {
          if (_disposed || settings.soundProfile != profile) continue;
          _lastError = error.toString();
        }
        if (_lastError != null) debugPrint('sound: $_lastError');
        notifyListeners();
      }
    } finally {
      _sending = null;
      done.complete();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    settings.removeListener(_settingsChanged);
    for (final t in _timers) {
      t.cancel();
    }
    _pending?.cancel();
    super.dispose();
  }
}
