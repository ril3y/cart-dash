import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Hear and the DM chime (messages spec §6.2, §7.2): Android's
/// `TextToSpeech` and a short tone, ducking the media while they play.
abstract interface class MessageSpeech {
  /// A voice is ready. Hear is absent while false (never a dead button).
  ValueListenable<bool> get available;

  /// Checks for an engine and a voice (once at start; cheap to repeat).
  Future<void> load();

  /// Replaces any pending utterance and returns true only after playback finishes.
  Future<bool> speak(String line);

  Future<void> stop();

  /// The short two-tone a DM plays.
  Future<void> chime();
}

/// No speech and no chime (macOS, tests that don't care).
class NoMessageSpeech implements MessageSpeech {
  const NoMessageSpeech();
  static final _never = ValueNotifier(false);
  @override
  ValueListenable<bool> get available => _never;
  @override
  Future<void> load() async {}
  @override
  Future<bool> speak(String line) async => false;
  @override
  Future<void> stop() async {}
  @override
  Future<void> chime() async {}
}

/// `cartdash/speech` (SpeechChannel.kt): `available` (an engine with a
/// usable English voice), `speak {line}`, `stop`, `chime`. Anything that
/// fails leaves Hear absent; the chime simply does not play.
class AndroidMessageSpeech implements MessageSpeech {
  AndroidMessageSpeech();

  static const _channel = MethodChannel('cartdash/speech');
  final _available = ValueNotifier(false);

  @override
  ValueListenable<bool> get available => _available;

  @override
  Future<void> load() async {
    try {
      _available.value =
          await _channel.invokeMethod<bool>('available') ?? false;
    } on Object catch (e) {
      debugPrint('speech: unavailable ($e)');
      _available.value = false;
    }
  }

  @override
  Future<bool> speak(String line) async {
    if (!_available.value || line.isEmpty) return false;
    try {
      return await _channel.invokeMethod<bool>('speak', {'line': line}) ??
          false;
    } on Object catch (e) {
      debugPrint('speech: speak failed ($e)');
      return false;
    }
  }

  @override
  Future<void> stop() async {
    try {
      await _channel.invokeMethod<void>('stop');
    } on Object {
      return;
    }
  }

  @override
  Future<void> chime() async {
    try {
      await _channel.invokeMethod<void>('chime');
    } on Object catch (e) {
      debugPrint('speech: chime failed ($e)');
    }
  }
}
