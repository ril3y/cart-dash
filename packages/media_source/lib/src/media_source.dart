import 'package:flutter/foundation.dart';

/// One playable item as the phone reports it.
@immutable
class MediaTrack {
  const MediaTrack({
    required this.title,
    required this.artist,
    required this.duration,
    this.album,
    this.artColors = const (0xFF7AA7C7, 0xFF2F4F6B),
  });

  final String title;
  final String artist;
  final String? album;
  final Duration duration;

  /// Two ARGB colours for placeholder cover art (gradient) until a backend
  /// supplies real artwork.
  final (int, int) artColors;

  @override
  bool operator ==(Object other) =>
      other is MediaTrack &&
      other.title == title &&
      other.artist == artist &&
      other.album == album &&
      other.duration == duration;

  @override
  int get hashCode => Object.hash(title, artist, album, duration);
}

/// A phone the head unit knows (paired), and whether it is the connected
/// audio source.
@immutable
class MediaPhone {
  const MediaPhone(
      {required this.id, required this.name, this.connected = false});
  final String id;
  final String name;
  final bool connected;

  @override
  bool operator ==(Object other) =>
      other is MediaPhone &&
      other.id == id &&
      other.name == name &&
      other.connected == connected;

  @override
  int get hashCode => Object.hash(id, name, connected);
}

/// Everything the Media app shows, as one immutable snapshot.
@immutable
class MediaState {
  const MediaState({
    this.track,
    this.position = Duration.zero,
    this.playing = false,
    this.phones = const [],
    this.volume = 0,
    this.muted = false,
  });

  /// Null when nothing is queued (no phone, or the phone reports nothing).
  final MediaTrack? track;
  final Duration position;
  final bool playing;
  final List<MediaPhone> phones;

  /// 0..[MediaSource.maxVolume].
  final int volume;
  final bool muted;

  /// The connected phone, if any (the "source device").
  MediaPhone? get source {
    for (final p in phones) {
      if (p.connected) return p;
    }
    return null;
  }

  /// 0..1 through the track.
  double get progress {
    final d = track?.duration ?? Duration.zero;
    if (d <= Duration.zero) return 0;
    return (position.inMilliseconds / d.inMilliseconds).clamp(0.0, 1.0);
  }

  MediaState copyWith({
    MediaTrack? track,
    Duration? position,
    bool? playing,
    List<MediaPhone>? phones,
    int? volume,
    bool? muted,
  }) =>
      MediaState(
        track: track ?? this.track,
        position: position ?? this.position,
        playing: playing ?? this.playing,
        phones: phones ?? this.phones,
        volume: volume ?? this.volume,
        muted: muted ?? this.muted,
      );
}

/// Now playing + transport + phones + volume, whatever plays the audio.
///
/// The Mac build uses [SimMediaSource]. On the head unit the phone's audio
/// arrives over classic Bluetooth (A2DP sink / AVRCP), held by the
/// firmware's own Bluetooth app rather than Android's stack, so the app's
/// implementation talks to that app (no MediaSession); nothing here is BLE.
abstract class MediaSource {
  /// The current snapshot; listeners hear every change.
  ValueListenable<MediaState> get state;

  /// Highest [MediaState.volume].
  int get maxVolume;

  void play();
  void pause();
  void togglePlay() => state.value.playing ? pause() : play();
  void next();
  void previous();

  void setVolume(int volume);
  void toggleMute();

  /// Starts pairing a new phone. Returns a short note for the user (the
  /// simulator only explains; the real one opens Bluetooth pairing).
  Future<String> addPhone();

  void dispose();
}

/// "1:24", "12:05".
String formatTrackTime(Duration d) {
  final s = d.inSeconds.clamp(0, 359999);
  return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
}
