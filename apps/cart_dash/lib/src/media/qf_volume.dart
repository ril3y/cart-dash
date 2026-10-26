import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// The head unit's own volume as last read.
@immutable
class VolumeReading {
  const VolumeReading(
      {required this.volume,
      required this.max,
      this.muted = false,
      this.canSet = true});

  /// 0..[max].
  final int volume;
  final int max;
  final bool muted;

  /// Cart Dash can change it (false: read-only, the controls do nothing).
  final bool canSet;

  /// From a `cartdash/qfvolume/events` map; null without the firmware or
  /// for a map it cannot read.
  static VolumeReading? fromEvent(Object? e) {
    if (e is! Map) return null;
    if (e['available'] != true) return null;
    final max = (e['max'] as num?)?.toInt() ?? 32;
    final v = (e['volume'] as num?)?.toInt();
    if (v == null || max <= 0) return null;
    return VolumeReading(
      volume: v.clamp(0, max),
      max: max,
      muted: e['muted'] == true,
      canSet: e['canSet'] != false,
    );
  }

  VolumeReading copyWith({int? volume, bool? muted}) => VolumeReading(
      volume: volume ?? this.volume,
      max: max,
      muted: muted ?? this.muted,
      canSet: canSet);

  @override
  bool operator ==(Object other) =>
      other is VolumeReading &&
      other.volume == volume &&
      other.max == max &&
      other.muted == muted &&
      other.canSet == canSet;

  @override
  int get hashCode => Object.hash(volume, max, muted, canSet);

  @override
  String toString() =>
      'VolumeReading($volume/$max${muted ? ', muted' : ''}${canSet ? '' : ', read-only'})';
}

/// The head unit's volume, read and set through its own firmware. A small
/// seam so it can become the HeadUnit audio capability later
/// (docs/specs/head-unit-abstraction.md: `AudioCapability`).
abstract class HeadUnitVolume {
  /// Null until read, and on a device without the firmware.
  ValueListenable<VolumeReading?> get state;

  void setVolume(int volume);
  void setMuted(bool muted);
  void dispose();
}

/// The QF firmware's volume (ROCO K706) through MainActivity's
/// `cartdash/qfvolume` channels (QfVolumeChannel.kt): the level of the
/// current volume type, 0..32, and the mute flag, changed through the same
/// framework call the hardware keys use, so both stay in step.
///
/// A drag sends at most one set per [throttle] (the last value always goes
/// out), and while the owner is moving the slider (until [hold] after the
/// last set) readings from the unit don't pull it back.
class QfVolume implements HeadUnitVolume {
  QfVolume({
    Stream<Object?>? events,
    Future<void> Function(String method, Map<String, Object?> args)? call,
    DateTime Function()? now,
    this.hold = const Duration(milliseconds: 1500),
    this.throttle = const Duration(milliseconds: 80),
  })  : _call = call ?? _invoke,
        _now = now ?? DateTime.now {
    _sub = (events ?? _events.receiveBroadcastStream())
        .listen(_onEvent, onError: (Object e) => debugPrint('qfvolume: $e'));
  }

  static const _methods = MethodChannel('cartdash/qfvolume');
  static const _events = EventChannel('cartdash/qfvolume/events');

  static Future<void> _invoke(String method, Map<String, Object?> args) =>
      _methods.invokeMethod(method, args);

  final Duration hold;
  final Duration throttle;
  final Future<void> Function(String method, Map<String, Object?> args) _call;
  final DateTime Function() _now;
  final _state = ValueNotifier<VolumeReading?>(null);
  late final StreamSubscription<Object?> _sub;

  DateTime? _holdUntil;
  DateTime? _lastSent;
  int? _queued;
  Timer? _timer;
  bool _disposed = false;

  @override
  ValueListenable<VolumeReading?> get state => _state;

  void _onEvent(Object? e) {
    if (_disposed) return;
    final r = VolumeReading.fromEvent(e);
    if (r == null) {
      if (e is Map && e['available'] == false) _state.value = null;
      return;
    }
    final h = _holdUntil;
    final cur = _state.value;
    if (h != null && _now().isBefore(h) && cur != null) {
      // Keep the owner's value; take the rest (mute, max, canSet).
      _state.value = r.copyWith(volume: cur.volume);
      return;
    }
    _state.value = r;
  }

  @override
  void setVolume(int volume) {
    final cur = _state.value;
    if (cur == null || !cur.canSet || _disposed) return;
    final v = volume.clamp(0, cur.max);
    // The firmware unmutes on any level above 0 and mutes at 0.
    _state.value = cur.copyWith(volume: v, muted: v == 0 ? cur.muted : false);
    _holdUntil = _now().add(hold);
    _queued = v;
    final last = _lastSent;
    final wait =
        last == null ? Duration.zero : throttle - _now().difference(last);
    if (wait <= Duration.zero) {
      _flush();
    } else {
      _timer ??= Timer(wait, _flush);
    }
  }

  void _flush() {
    _timer = null;
    final v = _queued;
    if (v == null || _disposed) return;
    _queued = null;
    _lastSent = _now();
    unawaited(_call('set', {'volume': v})
        .catchError((Object e) => debugPrint('qfvolume: $e')));
  }

  @override
  void setMuted(bool muted) {
    final cur = _state.value;
    if (cur == null || !cur.canSet || _disposed) return;
    _state.value = cur.copyWith(muted: muted);
    unawaited(_call('setMuted', {'muted': muted})
        .catchError((Object e) => debugPrint('qfvolume: $e')));
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    unawaited(_sub.cancel());
    _state.dispose();
  }
}
