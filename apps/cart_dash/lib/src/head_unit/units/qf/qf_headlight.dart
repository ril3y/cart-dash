import 'dart:async';

import 'package:cart_core/cart_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// The QF firmware's ILL input (the head unit's headlight wire on the
/// cart's 12 V headlight feed): `sys.qf.vehicle.headlight_state`, read
/// through HeadUnitChannel.kt's `headlight` method every [interval] while
/// anyone listens. Read-only: the property is never set. (A
/// `com.qf.action.headlight_state` broadcast may exist; unverified, so not
/// relied on.)
class QfHeadlightInput implements LightsInput {
  QfHeadlightInput(
      {Future<bool?> Function()? read,
      this.interval = const Duration(milliseconds: 500)})
      : _read = read ?? _readProp {
    _changes = StreamController<bool?>.broadcast(
        onListen: _startPolling, onCancel: _stopPolling);
  }

  static const _channel = MethodChannel('cartdash/headunit');

  static Future<bool?> _readProp() => _channel.invokeMethod<bool>('headlight');

  final Future<bool?> Function() _read;
  final Duration interval;
  late final StreamController<bool?> _changes;
  Timer? _timer;
  bool? _on;
  bool _reading = false;

  void _startPolling() {
    _timer ??= Timer.periodic(interval, (_) => unawaited(poll()));
    unawaited(poll());
  }

  void _stopPolling() {
    _timer?.cancel();
    _timer = null;
  }

  /// One read; a change goes out on [changes]. A failed or absent read
  /// keeps the last value.
  @visibleForTesting
  Future<void> poll() async {
    if (_reading) return;
    _reading = true;
    try {
      final v = await _read();
      if (v != null && v != _on && !_changes.isClosed) {
        _on = v;
        _changes.add(v);
      }
    } on Object catch (e) {
      debugPrint('headlight: $e');
    } finally {
      _reading = false;
    }
  }

  @override
  Stream<bool?> get changes => _changes.stream;
  @override
  bool? get current => _on;
  @override
  String get source => 'hu.ill';
  @override
  SignalQuality get quality => SignalQuality.live;
}
