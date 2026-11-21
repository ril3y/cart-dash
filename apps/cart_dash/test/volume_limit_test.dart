// The owner's maximum volume (Sound app) over the head unit's own volume.
import 'package:cart_dash/src/media/head_unit_volume.dart';
import 'package:cart_dash/src/media/volume_limit.dart';
import 'package:cart_dash/src/settings.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

/// A head unit volume on its 0..32 scale; [press] is a hardware key.
class FakeVolume implements HeadUnitVolume {
  FakeVolume({int volume = 12, this.max = 32})
      : _state = ValueNotifier(VolumeReading(volume: volume, max: max));
  final int max;
  final ValueNotifier<VolumeReading?> _state;
  final sets = <int>[];

  int get volume => _state.value!.volume;

  @override
  ValueListenable<VolumeReading?> get state => _state;

  @override
  void setVolume(int v) {
    sets.add(v);
    _state.value = _state.value!.copyWith(volume: v.clamp(0, max));
  }

  @override
  void setMuted(bool m) => _state.value = _state.value!.copyWith(muted: m);

  /// The unit's own volume key (outside Cart Dash).
  void press(int v) =>
      _state.value = _state.value!.copyWith(volume: v.clamp(0, max));

  @override
  void dispose() {}
}

void main() {
  late DashSettings s;
  late FakeVolume inner;
  late LimitedVolume v;

  setUp(() {
    s = DashSettings.memory();
    inner = FakeVolume(volume: 18);
    v = LimitedVolume(inner, settings: s, key: 'qf:K706');
  });

  test('no limit: the unit as it is', () {
    expect(v.state.value, const VolumeReading(volume: 18, max: 32));
    v.setVolume(30);
    expect(inner.volume, 30);
  });

  test('a limit is the top of every slider; a set above it is clamped', () {
    s.setVolumeLimit('qf:K706', 21);
    expect(v.state.value, const VolumeReading(volume: 18, max: 21));
    v.setVolume(32);
    expect(inner.volume, 21);
    expect(v.state.value!.volume, 21);
  });

  test('the hardware keys past the limit are put back at once', () {
    s.setVolumeLimit('qf:K706', 21);
    inner.press(25);
    expect(inner.volume, 21);
    expect(v.state.value!.volume, 21);
  });

  test('lowering the limit below the level brings the level down', () {
    s.setVolumeLimit('qf:K706', 15);
    expect(inner.volume, 15);
  });

  test('each head unit model keeps its own limit', () {
    s.setVolumeLimit('qf:OtherUnit', 10);
    expect(v.limit, isNull);
    expect(v.state.value!.max, 32);
    s.setVolumeLimit('qf:K706', 24);
    expect(s.volumeLimitFor('qf:OtherUnit'), 10);
    expect(v.state.value!.max, 24);
  });

  test('cleared: the whole range again', () {
    s.setVolumeLimit('qf:K706', 21);
    s.setVolumeLimit('qf:K706', null);
    expect(v.state.value!.max, 32);
    v.setVolume(28);
    expect(inner.volume, 28);
  });
}
