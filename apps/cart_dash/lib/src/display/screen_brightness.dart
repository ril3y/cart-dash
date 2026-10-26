import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// This window's backlight (`cartdash/screen`, ScreenChannel.kt): Cart Dash
/// lowers it while dimmed and hands it back to the system on wake. It sets
/// `WindowManager.LayoutParams.screenBrightness` on its own window only, so
/// it needs no permission and ends with the window. Off Android every call
/// is a no-op and the dim overlay does all the dimming.
abstract class ScreenBrightness {
  const ScreenBrightness();

  /// The channel on Android, a no-op elsewhere.
  factory ScreenBrightness.platform() => !kIsWeb && Platform.isAndroid
      ? const _ChannelBrightness()
      : const NoScreenBrightness();

  /// The backlight really changes (Android): the overlay then dims less.
  bool get supported;

  /// Lowers this window to [level] (0..1) of full brightness, never above
  /// what the system has now (the head unit's night brightness stays).
  Future<void> dim(double level);

  /// Back to the system brightness.
  Future<void> restore();
}

/// Mac/dev and tests.
class NoScreenBrightness extends ScreenBrightness {
  const NoScreenBrightness();
  @override
  bool get supported => false;
  @override
  Future<void> dim(double level) async {}
  @override
  Future<void> restore() async {}
}

class _ChannelBrightness extends ScreenBrightness {
  const _ChannelBrightness();

  static const _channel = MethodChannel('cartdash/screen');

  @override
  bool get supported => true;

  @override
  Future<void> dim(double level) =>
      _call('dim', {'level': level.clamp(0.0, 1.0)});

  @override
  Future<void> restore() => _call('restore');

  Future<void> _call(String method, [Object? args]) async {
    try {
      await _channel.invokeMethod<Object?>(method, args);
    } on Object catch (e) {
      debugPrint('screen: $method failed ($e)');
    }
  }
}
