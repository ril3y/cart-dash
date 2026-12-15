import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reactive_ble_platform_interface/reactive_ble_platform_interface.dart';

/// Isolates the charger's platform startup on CI. Linux uses the platform
/// instance directly. The mobile implementation uses Flutter channels on Mac.
void useQuietBle() {
  final previous = ReactiveBlePlatform.instance;
  ReactiveBlePlatform.instance = _QuietBle();
  addTearDown(() => ReactiveBlePlatform.instance = previous);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  for (final name in [
    'flutter_reactive_ble_method',
    'flutter_reactive_ble_status'
  ]) {
    final channel = MethodChannel(name);
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  }
}

class _QuietBle extends ReactiveBlePlatform {
  @override
  Future<void> initialize() async {}

  @override
  Stream<BleStatus> get bleStatusStream => const Stream.empty();
}
