import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'phone_bluetooth.dart';

/// Android's own Bluetooth as the phone link (a head unit Cart Dash does
/// not know): the adapter's name and state and the first connected paired
/// device, through AndroidBtChannel.kt (`cartdash/btphone`). Pairing is
/// the system's: Android shows the code itself, and [requestVisible] asks
/// it to make the device visible. Read once at start and every
/// [pollEvery] while a Bluetooth page is open.
class AndroidPhoneBluetooth extends PhoneBluetooth {
  AndroidPhoneBluetooth({
    Future<Object?> Function(String method)? call,
    this.pollEvery = const Duration(seconds: 2),
  }) : _call = call ?? _invoke {
    unawaited(_read());
  }

  static const _methods = MethodChannel('cartdash/btphone');

  static Future<Object?> _invoke(String method) =>
      _methods.invokeMethod<Object?>(method);

  final Duration pollEvery;
  final Future<Object?> Function(String method) _call;
  final _state = ValueNotifier(const PhoneBtState());
  Timer? _poll;
  int _watchers = 0;
  bool _disposed = false;

  @override
  ValueListenable<PhoneBtState> get state => _state;

  @override
  PhonePairing get pairing => PhonePairing.confirmCode;

  @override
  bool get canRequestVisible => true;

  @override
  Future<void> requestVisible() async {
    try {
      await _call('requestVisible');
    } on Object catch (e) {
      debugPrint('btphone: $e');
    }
  }

  @override
  void watchPairing() {
    if (_watchers++ > 0) return;
    unawaited(_read());
    _poll = Timer.periodic(pollEvery, (_) => unawaited(_read()));
  }

  @override
  void unwatchPairing() {
    if (_watchers == 0) return;
    if (--_watchers == 0) {
      _poll?.cancel();
      _poll = null;
    }
  }

  Future<void> _read() async {
    Object? r;
    try {
      r = await _call('info');
    } on Object catch (e) {
      debugPrint('btphone: $e');
      return;
    }
    if (_disposed || r is! Map) return;
    final name = r['phoneName'] as String?;
    _state.value = PhoneBtState(
      enabled: r['enabled'] as bool?,
      unitName: r['name'] as String?,
      connected: name != null,
      phoneName: name,
      phoneAddress: r['phoneAddress'] as String?,
    );
  }

  @override
  void dispose() {
    _disposed = true;
    _poll?.cancel();
    _state.dispose();
  }
}
