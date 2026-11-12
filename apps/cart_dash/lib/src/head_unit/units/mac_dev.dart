import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:window_manager/window_manager.dart';

import '../../bluetooth/phone_bluetooth.dart';
import '../../head_unit_frame.dart';
import '../audio/head_unit_audio.dart';
import '../audio/sim_audio.dart';
import '../head_unit.dart';

/// The development host (the Mac build, and web, tests and any other
/// desktop): no hardware at all, so every capability is absent and every
/// source is the simulator. On macOS the window is the head unit's screen.
class MacDevHeadUnit extends HeadUnit {
  const MacDevHeadUnit(super.identity);

  @override
  String get id => 'mac-dev';

  @override
  String get displayName => 'Development host (simulated hardware)';

  /// Simulated: the Sound page works, nothing is sent anywhere.
  @override
  HeadUnitAudio? audio() => SimHeadUnitAudio();

  /// Simulated: a unit with a PIN and a phone connected.
  @override
  PhoneBluetooth? phoneBluetooth() => SimPhoneBluetooth();

  @override
  Future<void> takeScreen() async {
    if (kIsWeb || !Platform.isMacOS) return;
    await windowManager.ensureInitialized();
    await windowManager.waitUntilReadyToShow(kHeadUnitWindow, () async {
      await windowManager.setResizable(false);
      await windowManager.show();
      await windowManager.focus();
    });
  }
}

/// The Mac window: exactly the head unit's 1280x720, no title bar and no
/// traffic-light buttons (they would sit on the status strip's clock).
const kHeadUnitWindow = WindowOptions(
  size: kHeadUnitSize,
  minimumSize: kHeadUnitSize,
  maximumSize: kHeadUnitSize,
  center: true,
  title: 'Cart Dash',
  titleBarStyle: TitleBarStyle.hidden,
  // Hidden title bar keeps the traffic-light buttons by default
  // (window_manager: fullSizeContentView); they would sit on the clock.
  windowButtonVisibility: false,
  backgroundColor: Colors.black,
);
