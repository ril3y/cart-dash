import 'package:flutter/foundation.dart';

import 'media_source.dart';

/// No audio source wired (real cart data on the Mac, before the head
/// unit's MediaSession reader exists): nothing playing, no phones, and the
/// controls do nothing.
class NoMediaSource extends MediaSource {
  final _state = ValueNotifier(const MediaState());

  @override
  ValueListenable<MediaState> get state => _state;
  @override
  int get maxVolume => 30;
  @override
  void play() {}
  @override
  void pause() {}
  @override
  void next() {}
  @override
  void previous() {}
  @override
  void setVolume(int volume) {}
  @override
  void toggleMute() {}
  @override
  Future<String> addPhone() async =>
      'No audio source on this device yet (the head unit will use '
      'Android Bluetooth pairing).';
  @override
  void dispose() => _state.dispose();
}
