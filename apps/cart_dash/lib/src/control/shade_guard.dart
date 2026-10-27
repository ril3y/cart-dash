import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Android's notification shade is replaced, not shared
/// (docs/specs/2026-10-26-control-center.md): when Cart Dash loses window
/// focus while resumed (an edge swipe pulled the system shade down),
/// MainActivity says `focusLost` on `cartdash/shade` and this answers with
/// `collapse` (StatusBarManager.collapsePanels(), EXPAND_STATUS_BAR).
///
/// Android-generic; on the Mac nothing ever calls in. A failure is logged
/// once, never thrown.
class ShadeGuard {
  ShadeGuard({MethodChannel channel = const MethodChannel(channelName)})
      : _channel = channel;

  static const channelName = 'cartdash/shade';

  final MethodChannel _channel;
  bool _started = false;
  bool _failed = false;

  /// Collapses done (tests, logs).
  int collapses = 0;

  /// Starts answering `focusLost`.
  void start() {
    if (_started) return;
    _started = true;
    _channel.setMethodCallHandler(_handle);
  }

  Future<Object?> _handle(MethodCall call) async {
    if (call.method == 'focusLost') await collapse();
    return null;
  }

  /// Collapses the system shade now.
  Future<void> collapse() async {
    collapses++;
    try {
      final ok = await _channel.invokeMethod<bool>('collapse');
      if (ok == false) _fail('the unit refused');
    } on Object catch (e) {
      _fail('$e');
    }
  }

  void _fail(String why) {
    if (_failed) return;
    _failed = true;
    debugPrint('control: collapsing the system shade failed ($why)');
  }

  void stop() {
    if (!_started) return;
    _started = false;
    _channel.setMethodCallHandler(null);
  }
}
