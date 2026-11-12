import 'package:flutter/foundation.dart';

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

/// The head unit's volume, read and set through its own firmware: the
/// HeadUnit's `volume()` capability (the K706's is `QfVolume` in
/// qf_volume.dart). It can grow into the spec's `AudioCapability` later
/// (docs/specs/head-unit-abstraction.md).
abstract class HeadUnitVolume {
  /// Null until read, and on a device without the firmware.
  ValueListenable<VolumeReading?> get state;

  void setVolume(int volume);
  void setMuted(bool muted);
  void dispose();
}
