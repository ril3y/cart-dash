import 'package:flutter/foundation.dart';

import '../settings.dart';
import 'head_unit_volume.dart';

/// The owner's maximum volume over the head unit's own volume ([inner]).
///
/// Some head units' amps clip into small speakers well below their top
/// step (the K706 on the owner's cart: a bass-heavy song is clean up to 21
/// of 32). The limit is set by ear in the Sound app and kept per head-unit
/// model ([key], [DashSettings.volumeLimitFor]); none is set until the
/// owner chooses one.
///
/// With a limit, [state] reports it as the top of the range (`max`), so
/// every volume slider's full travel is the clean range; a set above it is
/// clamped; and a level above it from anywhere else (the unit's hardware
/// keys, its own apps) is put back to the limit at once.
class LimitedVolume implements HeadUnitVolume {
  LimitedVolume(this.inner, {required this.settings, required this.key}) {
    _seenLimit = limit;
    inner.state.addListener(_onInner);
    settings.addListener(_onSettings);
    _onInner();
  }

  final HeadUnitVolume inner;
  final DashSettings settings;

  /// Which head unit the limit belongs to (`HeadUnit.volumeKey`).
  final String key;

  final _state = ValueNotifier<VolumeReading?>(null);
  int? _seenLimit;

  @override
  ValueListenable<VolumeReading?> get state => _state;

  /// The owner's limit for this unit (null = none).
  int? get limit => settings.volumeLimitFor(key);

  /// The unit's whole range and its level now, before the limit (the
  /// Sound app sets the limit on this scale); null until read.
  ValueListenable<VolumeReading?> get unlimited => inner.state;

  int _cap(int max) => (limit ?? max).clamp(1, max);

  void _onInner() {
    final r = inner.state.value;
    if (r == null) {
      _state.value = null;
      return;
    }
    final cap = _cap(r.max);
    if (r.canSet && r.volume > cap) {
      // Raised past the limit outside Cart Dash (hardware keys): back down.
      inner.setVolume(cap);
    }
    _state.value = VolumeReading(
        volume: r.volume.clamp(0, cap),
        max: cap,
        muted: r.muted,
        canSet: r.canSet);
  }

  void _onSettings() {
    final l = limit;
    if (l == _seenLimit) return;
    _seenLimit = l;
    _onInner();
  }

  @override
  void setVolume(int volume) {
    final max = inner.state.value?.max;
    inner.setVolume(max == null ? volume : volume.clamp(0, _cap(max)));
  }

  @override
  void setMuted(bool muted) => inner.setMuted(muted);

  @override
  void dispose() {
    inner.state.removeListener(_onInner);
    settings.removeListener(_onSettings);
    inner.dispose();
    _state.dispose();
  }
}
