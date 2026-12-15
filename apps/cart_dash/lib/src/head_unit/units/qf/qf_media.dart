import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:media_source/media_source.dart';

import '../../../bluetooth/phone_bluetooth.dart';

import '../../../media/head_unit_volume.dart';

/// The firmware Bluetooth app's music commands (com.qf.action.BT.MUSIC.CONTROL).
abstract final class QfCommand {
  static const previous = 1;
  static const next = 2;
  static const toggle = 3;
  static const play = 4;
  static const pause = 5;
}

/// The phone's music on the head unit, through MainActivity's
/// `cartdash/qfbt` channels: the firmware's own Bluetooth app
/// (com.qf.bluetooth) holds the phone, not Android's stack, so there is no
/// MediaSession; it broadcasts the track and the link, keeps the play
/// state and progress in system properties, and takes transport commands
/// as broadcasts.
///
/// The play state follows our own commands at once and the firmware's
/// property after [hold] (it lags about a second); without that property
/// it stays optimistic, and a new track counts as playing. The phone's
/// name never comes through, so it is "Phone".
///
/// **Claiming the audio.** The firmware's Bluetooth service only asks for
/// Android audio focus (which is what switches the head unit's amp to the
/// Bluetooth input) when its own music screen is in front, or when it gets a
/// play command. With Cart Dash as the home screen that screen never is, so
/// a phone that starts playing on its own (on connect after key-on, or from
/// the phone) streamed into a silent amp until someone pressed skip or play
/// (seen on the K706 2026-11-18 and 2026-11-20). So whenever the firmware's
/// play state turns to playing, the source sends one play command
/// ([QfCommand.play]: the phone is already playing, so it only claims the
/// audio), unless our own play went out within [claimAfterOwnPlay].
///
/// Volume and mute are the head unit's own ([HeadUnitVolume]; the K706 head
/// unit passes in its `QfVolume`): the rail shows the real level and follows
/// the hardware keys; without it (or before the first reading) the controls
/// do nothing.
/// The source owns [volume] and disposes it.
class QfMediaSource extends MediaSource {
  QfMediaSource({
    Stream<Object?>? events,
    Future<void> Function(int command)? send,
    DateTime Function()? now,
    HeadUnitVolume? volume,
    ValueListenable<PhoneBtState>? phoneName,
    this.hold = const Duration(milliseconds: 2500),
    this.claimAfterOwnPlay = const Duration(seconds: 5),
  })  : _send = send ?? _sendBroadcast,
        _now = now ?? DateTime.now,
        _volume = volume,
        _phoneBt = phoneName {
    _listen(events);
    _volume?.state.addListener(_emit);
    _phoneBt?.addListener(_emit);
  }

  final HeadUnitVolume? _volume;

  /// The external module's reader: the connected phone's real name (the
  /// music props only say a phone is connected).
  final ValueListenable<PhoneBtState>? _phoneBt;

  static const _methods = MethodChannel('cartdash/qfbt');
  static const _events = EventChannel('cartdash/qfbt/events');

  static Future<void> _sendBroadcast(int command) =>
      _methods.invokeMethod('control', {'command': command});

  /// How long our own play/pause wins over the firmware's property.
  final Duration hold;

  /// A play command sent this recently already claimed the audio.
  final Duration claimAfterOwnPlay;
  final Future<void> Function(int command) _send;
  final DateTime Function() _now;
  final _state = ValueNotifier(const MediaState());
  late StreamSubscription<Object?> _sub;
  Timer? _retry;
  bool _disposed = false;

  void _listen([Stream<Object?>? supplied]) {
    final platform = supplied == null;
    void lost() {
      if (_disposed) return;
      _disconnect();
      _emit();
      if (platform) {
        _retry?.cancel();
        _retry = Timer(const Duration(seconds: 5), _listen);
      }
    }

    _sub = (supplied ?? _events.receiveBroadcastStream()).listen(_onEvent,
        onError: (Object e) {
      debugPrint('qfbt: $e');
      lost();
    }, onDone: lost, cancelOnError: platform);
  }

  bool _connected = false;
  String? _address;
  String? _title;
  String? _artist;
  String? _album;
  Duration _duration = Duration.zero;
  Duration _position = Duration.zero;
  bool _playing = false;
  DateTime? _holdUntil;

  /// The firmware's own play state (1 playing) while connected, unlike
  /// [_playing], which our commands move at once.
  int? _firmwarePlayState;
  DateTime? _lastPlaySent;

  @override
  ValueListenable<MediaState> get state => _state;

  @override
  int get maxVolume => _volume?.state.value?.max ?? 32;

  void _onEvent(Object? e) {
    if (e is! Map) return;
    final m = e.cast<String, Object?>();
    switch (m['type']) {
      case 'info':
        final title = (m['title'] as String?)?.trim() ?? '';
        if (title.isEmpty) return;
        final artist = _text(m['artist']);
        final album = _text(m['album']);
        // Properties can arrive before the first title on connection.
        if (_title != null &&
            (_title != title || _artist != artist || _album != album)) {
          _duration = _position = Duration.zero;
        }
        _title = title;
        _artist = artist;
        _album = album;
        _connected = true;
        if (!_holding) _playing = true;
      case 'unavailable':
        _disconnect();
      case 'link':
        switch (m['state']) {
          case 4:
            _connected = true;
          case 3 || 5:
            _disconnect();
        }
      case 'props':
        final connected = m['connected'] as bool?;
        if (connected == false) {
          _disconnect();
        } else if (connected ?? false) {
          _connected = true;
        }
        _address = m['address'] as String? ?? _address;
        final playState = (m['playState'] as num?)?.toInt();
        if (_connected && playState != null && !_holding) {
          _playing = playState == 1;
        }
        if (_connected && playState != null) {
          final started = playState == 1 && _firmwarePlayState != 1;
          _firmwarePlayState = playState;
          if (started) _claimAudio();
        }
        final pos = (m['positionMs'] as num?)?.toInt();
        final len = (m['durationMs'] as num?)?.toInt();
        if (_connected) {
          if (len == null || len <= 0) {
            _duration = _position = Duration.zero;
          } else {
            _duration = Duration(milliseconds: len);
            _position = Duration(milliseconds: (pos ?? 0).clamp(0, len));
          }
        }
      default:
        return;
    }
    _emit();
  }

  static String? _text(Object? v) {
    final s = (v as String?)?.trim();
    return s == null || s.isEmpty ? null : s;
  }

  bool get _holding {
    final h = _holdUntil;
    return h != null && _now().isBefore(h);
  }

  /// Sends one play so the firmware's Bluetooth service takes the audio
  /// focus (and the amp's input); see the class doc.
  void _claimAudio() {
    final last = _lastPlaySent;
    if (last != null && _now().difference(last) < claimAfterOwnPlay) return;
    _lastPlaySent = _now();
    debugPrint('qfbt: phone playing; play sent to claim the audio');
    unawaited(
        _send(QfCommand.play).catchError((Object e) => debugPrint('qfbt: $e')));
  }

  void _disconnect() {
    _firmwarePlayState = null;
    _address = null;
    _lastPlaySent = null;
    _connected = false;
    _title = _artist = _album = null;
    _duration = _position = Duration.zero;
    _playing = false;
    _holdUntil = null;
  }

  void _emit() {
    final title = _title;
    final vol = _volume?.state.value;
    final s = MediaState(
      track: !_connected || title == null
          ? null
          : MediaTrack(
              title: title,
              artist: _artist ?? '',
              album: _album,
              duration: _duration,
              artColors: artColorsFor(title, _artist)),
      position: _position,
      playing: _connected && _playing,
      phones: _connected
          ? [
              MediaPhone(
                  id: _address ?? 'phone',
                  name: _phoneBt?.value.phoneName ?? 'Phone',
                  connected: true)
            ]
          : const [],
      volume: vol?.volume ?? 0,
      muted: vol?.muted ?? false,
    );
    final o = _state.value;
    if (s.track == o.track &&
        s.position == o.position &&
        s.playing == o.playing &&
        s.volume == o.volume &&
        s.muted == o.muted &&
        listEquals(s.phones, o.phones)) {
      return;
    }
    _state.value = s;
  }

  void _command(int command, {bool? playing}) {
    if (command == QfCommand.play) _lastPlaySent = _now();
    if (_connected && playing != null) {
      _playing = playing;
      _holdUntil = _now().add(hold);
      _emit();
    }
    unawaited(_send(command).catchError((Object e) => debugPrint('qfbt: $e')));
  }

  @override
  void play() => _command(QfCommand.play, playing: true);

  @override
  void pause() => _command(QfCommand.pause, playing: false);

  /// The firmware's own toggle, so a stale play state never sends the
  /// wrong command.
  @override
  void togglePlay() => _command(QfCommand.toggle, playing: !_playing);

  @override
  void next() => _command(QfCommand.next);

  @override
  void previous() => _command(QfCommand.previous);

  @override
  void setVolume(int volume) => _volume?.setVolume(volume);

  @override
  void toggleMute() {
    final v = _volume?.state.value;
    if (v != null) _volume!.setMuted(!v.muted);
  }

  @override
  Future<String> addPhone() async =>
      "Pair a new phone in the head unit's own Bluetooth app. Once it is "
      'connected, its music shows up here.';

  @override
  void dispose() {
    _disposed = true;
    _retry?.cancel();
    unawaited(_sub.cancel());
    _volume?.state.removeListener(_emit);
    _phoneBt?.removeListener(_emit);
    _volume?.dispose();
    _state.dispose();
  }
}

/// Placeholder cover colours that stay the same for a track.
(int, int) artColorsFor(String title, String? artist) {
  const pairs = [
    (0xFFF2B36B, 0xFFB5476B),
    (0xFF7AA7C7, 0xFF2F4F6B),
    (0xFF9AD0A5, 0xFF2E6B57),
    (0xFFC3B6F2, 0xFF4A3F8C),
  ];
  var h = 0;
  for (final c in '$title\u0000${artist ?? ''}'.codeUnits) {
    h = (h * 31 + c) & 0x7fffffff;
  }
  return pairs[h % pairs.length];
}
