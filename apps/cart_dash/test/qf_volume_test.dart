// The head unit's own volume (QF firmware) over a fake `cartdash/qfvolume`
// channel, alone and inside the QF media source the rail reads.
import 'dart:async';

import 'package:cart_dash/src/head_unit/units/qf/qf_media.dart';
import 'package:cart_dash/src/head_unit/units/qf/qf_volume.dart';
import 'package:flutter_test/flutter_test.dart';

class _Fake {
  _Fake() {
    volume = QfVolume(
        events: events.stream,
        call: (m, a) async => calls.add('$m ${a.values.single}'),
        now: () => now,
        hold: const Duration(seconds: 1),
        throttle: const Duration(milliseconds: 100));
  }

  final events = StreamController<Object?>();
  final calls = <String>[];
  DateTime now = DateTime(2026, 10, 27, 9);
  late final QfVolume volume;

  Future<void> reading(int v,
      {bool muted = false, bool canSet = true, int max = 32}) async {
    events.add({
      'available': true,
      'canSet': canSet,
      'volume': v,
      'max': max,
      'muted': muted,
      'type': 'media_type',
    });
    await pumpEventQueue();
  }

  Future<void> dispose() async {
    volume.dispose();
    await events.close();
  }
}

void main() {
  group('VolumeReading.fromEvent', () {
    test('reads the channel map and clamps to 0..max', () {
      expect(
          VolumeReading.fromEvent(
              {'available': true, 'volume': 22, 'max': 32, 'muted': false}),
          const VolumeReading(volume: 22, max: 32));
      expect(
          VolumeReading.fromEvent(
              {'available': true, 'volume': 40, 'max': 32, 'muted': true}),
          const VolumeReading(volume: 32, max: 32, muted: true));
      expect(VolumeReading.fromEvent({'available': true, 'volume': -3})!.volume,
          0);
      expect(
          VolumeReading.fromEvent(
                  {'available': true, 'volume': 5, 'canSet': false})!
              .canSet,
          isFalse);
    });

    test('no firmware, junk: null', () {
      expect(VolumeReading.fromEvent({'available': false}), isNull);
      expect(VolumeReading.fromEvent({'available': true}), isNull);
      expect(VolumeReading.fromEvent('nope'), isNull);
      expect(VolumeReading.fromEvent(null), isNull);
    });
  });

  group('QfVolume', () {
    test('follows the unit (hardware keys) and ignores sets before a reading',
        () async {
      final f = _Fake();
      expect(f.volume.state.value, isNull);
      f.volume.setVolume(10);
      f.volume.setMuted(true);
      expect(f.calls, isEmpty, reason: 'nothing read yet');
      await f.reading(22);
      expect(f.volume.state.value, const VolumeReading(volume: 22, max: 32));
      await f.reading(23); // volume-up key
      expect(f.volume.state.value!.volume, 23);
      await f.reading(23, muted: true); // mute key
      expect(f.volume.state.value!.muted, isTrue);
      await f.dispose();
    });

    test('set: optimistic, clamped, unmutes above 0, sent to the unit',
        () async {
      final f = _Fake();
      await f.reading(12, muted: true);
      f.volume.setVolume(40);
      expect(f.volume.state.value, const VolumeReading(volume: 32, max: 32));
      expect(f.calls, ['set 32']);
      await f.dispose();
    });

    test('a drag sends at most one set per throttle, the last value wins',
        () async {
      final f = _Fake();
      await f.reading(12);
      f.volume.setVolume(13);
      f.volume.setVolume(14);
      f.volume.setVolume(15);
      expect(f.calls, ['set 13']);
      expect(f.volume.state.value!.volume, 15);
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(f.calls, ['set 13', 'set 15']);
      await f.dispose();
    });

    test('while moving, stale readings do not pull the slider back', () async {
      final f = _Fake();
      await f.reading(12);
      f.volume.setVolume(20);
      await f.reading(12); // poll from before the set landed
      expect(f.volume.state.value!.volume, 20);
      f.now = f.now.add(const Duration(seconds: 2));
      await f.reading(18); // later: a key press wins again
      expect(f.volume.state.value!.volume, 18);
      await f.dispose();
    });

    test('mute goes to the unit; read-only does nothing', () async {
      final f = _Fake();
      await f.reading(12);
      f.volume.setMuted(true);
      expect(f.volume.state.value!.muted, isTrue);
      expect(f.calls, ['setMuted true']);
      await f.reading(12, canSet: false);
      f.volume.setVolume(5);
      f.volume.setMuted(false);
      expect(f.calls, ['setMuted true']);
      expect(f.volume.state.value!.volume, 12);
      await f.dispose();
    });

    test('firmware gone: back to unknown', () async {
      final f = _Fake();
      await f.reading(12);
      f.events.add({'available': false});
      await pumpEventQueue();
      expect(f.volume.state.value, isNull);
      await f.dispose();
    });
  });

  group('QfMediaSource volume', () {
    test('shows the unit volume, 0..32, and sets / mutes through it', () async {
      final f = _Fake();
      final bt = StreamController<Object?>();
      final m = QfMediaSource(
          events: bt.stream, send: (_) async {}, volume: f.volume);
      expect(m.maxVolume, 32);
      expect(m.state.value.volume, 0, reason: 'not read yet');
      await f.reading(22);
      expect(m.state.value.volume, 22);
      expect(m.state.value.muted, isFalse);
      await f.reading(24); // hardware key
      expect(m.state.value.volume, 24);
      m.setVolume(10);
      expect(m.state.value.volume, 10);
      m.toggleMute();
      expect(m.state.value.muted, isTrue);
      expect(f.calls, ['set 10', 'setMuted true']);
      m.dispose(); // disposes the volume it was given
      await bt.close();
      await f.events.close();
    });
  });
}
