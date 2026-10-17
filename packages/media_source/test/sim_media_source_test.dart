import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_source/media_source.dart';

void main() {
  test('position ticks while playing and stops while paused', () {
    fakeAsync((async) {
      final m = SimMediaSource(position: Duration.zero);
      expect(m.state.value.playing, isTrue);
      async.elapse(const Duration(seconds: 3));
      expect(m.state.value.position, const Duration(seconds: 3));
      m.pause();
      async.elapse(const Duration(seconds: 5));
      expect(m.state.value.position, const Duration(seconds: 3));
      m.togglePlay();
      async.elapse(const Duration(seconds: 1));
      expect(m.state.value.position, const Duration(seconds: 4));
      m.dispose();
    });
  });

  test('the end of a track plays the next one; next/prev wrap', () {
    fakeAsync((async) {
      final first = kSimTracks.first;
      final m = SimMediaSource(
          position: first.duration - const Duration(seconds: 1));
      async.elapse(const Duration(seconds: 1));
      expect(m.state.value.track, kSimTracks[1]);
      expect(m.state.value.position, Duration.zero);
      m.previous();
      expect(m.state.value.track, kSimTracks[0]);
      m.previous();
      expect(m.state.value.track, kSimTracks.last, reason: 'wraps');
      m.next();
      expect(m.state.value.track, kSimTracks.first);
      m.dispose();
    });
  });

  test('prev after 3 s restarts the track', () {
    fakeAsync((async) {
      final m = SimMediaSource(position: const Duration(seconds: 40));
      m.previous();
      expect(m.state.value.track, kSimTracks.first);
      expect(m.state.value.position, Duration.zero);
      m.dispose();
    });
  });

  test('volume clamps and unmutes; phones and source', () async {
    final m = SimMediaSource(playing: false);
    m.toggleMute();
    expect(m.state.value.muted, isTrue);
    m.setVolume(99);
    expect(m.state.value.volume, m.maxVolume);
    expect(m.state.value.muted, isFalse);
    m.setVolume(-3);
    expect(m.state.value.volume, 0);
    expect(m.state.value.source?.name, 'iPhone');
    expect(m.state.value.phones, hasLength(2));
    expect(await m.addPhone(), contains('simulated'));
    m.dispose();
  });

  test('progress and time format', () {
    const s = MediaState(
        track: MediaTrack(
            title: 't', artist: 'a', duration: Duration(seconds: 200)),
        position: Duration(seconds: 50));
    expect(s.progress, .25);
    expect(formatTrackTime(const Duration(seconds: 84)), '1:24');
    expect(formatTrackTime(const Duration(minutes: 12, seconds: 5)), '12:05');
  });
}
