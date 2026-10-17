import 'dart:async';

import 'package:flutter/foundation.dart';

import 'media_source.dart';

/// Made-up tracks for the simulator (no real artists or titles).
const List<MediaTrack> kSimTracks = [
  MediaTrack(
      title: 'Back Nine Sunset',
      artist: 'The Fairway Drifters',
      album: 'Clubhouse Sessions',
      duration: Duration(minutes: 3, seconds: 42),
      artColors: (0xFFF2B36B, 0xFFB5476B)),
  MediaTrack(
      title: 'Cart Path Only',
      artist: 'Low Tide Static',
      album: 'Golden Hour',
      duration: Duration(minutes: 4, seconds: 5),
      artColors: (0xFF7AA7C7, 0xFF2F4F6B)),
  MediaTrack(
      title: 'Morning Dew',
      artist: 'Juniper Lane',
      album: 'Front Nine',
      duration: Duration(minutes: 2, seconds: 58),
      artColors: (0xFF9AD0A5, 0xFF2E6B57)),
  MediaTrack(
      title: 'Electric Avenue Loop',
      artist: 'Quiet Motors',
      album: 'Regen',
      duration: Duration(minutes: 3, seconds: 21),
      artColors: (0xFFC3B6F2, 0xFF4A3F8C)),
];

/// The paired phones the simulator pretends to know.
const List<MediaPhone> kSimPhones = [
  MediaPhone(id: 'sim-iphone', name: 'iPhone', connected: true),
  MediaPhone(id: 'sim-pixel', name: 'Pixel 8'),
];

/// A [MediaSource] with fake tracks: the position ticks every [tick] while
/// playing, the end of a track moves to the next one, prev restarts a
/// track that has played for more than 3 s (like a phone), and "add phone"
/// only explains.
class SimMediaSource extends MediaSource {
  SimMediaSource({
    List<MediaTrack> tracks = kSimTracks,
    List<MediaPhone> phones = kSimPhones,
    int index = 0,
    Duration position = const Duration(minutes: 1, seconds: 24),
    bool playing = true,
    int volume = 18,
    this.tick = const Duration(seconds: 1),
  })  : assert(tracks.isNotEmpty),
        _tracks = List.unmodifiable(tracks),
        _index = index,
        _state = ValueNotifier(MediaState(
          track: tracks[index],
          position: position,
          playing: playing,
          phones: List.unmodifiable(phones),
          volume: volume,
        )) {
    if (playing) _startTicking();
  }

  final List<MediaTrack> _tracks;
  final ValueNotifier<MediaState> _state;
  final Duration tick;
  int _index;
  Timer? _timer;
  bool _disposed = false;

  @override
  ValueListenable<MediaState> get state => _state;

  @override
  int get maxVolume => 30;

  MediaState get _s => _state.value;

  void _emit(MediaState s) {
    if (!_disposed) _state.value = s;
  }

  void _startTicking() {
    _timer?.cancel();
    _timer = Timer.periodic(tick, (_) => _advance());
  }

  void _advance() {
    final t = _s.track;
    if (t == null) return;
    final next = _s.position + tick;
    if (next >= t.duration) {
      _go(_index + 1, playing: true);
    } else {
      _emit(_s.copyWith(position: next));
    }
  }

  void _go(int i, {required bool playing}) {
    _index = i % _tracks.length;
    _emit(MediaState(
      track: _tracks[_index],
      position: Duration.zero,
      playing: playing,
      phones: _s.phones,
      volume: _s.volume,
      muted: _s.muted,
    ));
  }

  @override
  void play() {
    if (_s.playing) return;
    _emit(_s.copyWith(playing: true));
    _startTicking();
  }

  @override
  void pause() {
    _timer?.cancel();
    _timer = null;
    _emit(_s.copyWith(playing: false));
  }

  @override
  void next() => _go(_index + 1, playing: _s.playing);

  @override
  void previous() {
    if (_s.position > const Duration(seconds: 3)) {
      _emit(_s.copyWith(position: Duration.zero));
    } else {
      _go(_index - 1 + _tracks.length, playing: _s.playing);
    }
  }

  @override
  void setVolume(int volume) =>
      _emit(_s.copyWith(volume: volume.clamp(0, maxVolume), muted: false));

  @override
  void toggleMute() => _emit(_s.copyWith(muted: !_s.muted));

  @override
  Future<String> addPhone() async =>
      'Pairing is simulated on this build. On the head unit, a new phone '
      'pairs through the unit\'s Bluetooth settings and then shows up here.';

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    _state.dispose();
  }
}
