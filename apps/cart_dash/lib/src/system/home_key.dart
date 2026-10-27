import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// The head unit's Home key while Cart Dash is the home screen and already
/// in front (`cartdash/home`, MainActivity.onNewIntent): Android hands the
/// press to Cart Dash as a new home intent, and Cart Dash treats it like the
/// Home icon on the rail. [presses] counts them; the shell goes Home, closes
/// the Control Center and wakes a dimmed screen.
class HomeKey {
  HomeKey._();

  static final HomeKey instance = HomeKey._();

  static const _channel = MethodChannel('cartdash/home');

  final ValueNotifier<int> presses = ValueNotifier(0);
  bool _attached = false;

  /// Starts listening to the Android side (once; a no-op off Android, where
  /// nothing calls it).
  void attach() {
    if (_attached) return;
    _attached = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'home') press();
    });
  }

  /// One press (also for tests).
  void press() => presses.value++;
}
