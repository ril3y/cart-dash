// The Lester charger pads its BLE name with NULs; a raw name once showed as
// a blank "Connected to" in Charging (2026-10-26).
import 'package:cart_ble/cart_ble.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('strips NUL padding and control characters', () {
    expect(cleanBleName('Lester\u0000\u0000\u0000'), 'Lester');
    expect(cleanBleName('\u0007Summit II\u007F'), 'Summit II');
  });

  test('trims spaces around the name, keeps the ones inside', () {
    expect(cleanBleName('  Summit II  '), 'Summit II');
  });

  test('a name that is only padding becomes empty', () {
    expect(cleanBleName('\u0000\u0000'), isEmpty);
    expect(cleanBleName(''), isEmpty);
  });
}
