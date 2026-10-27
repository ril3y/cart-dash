import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// What [LauncherSetup] reports (`cartdash/launcher`, LauncherChannel.kt).
class LauncherState {
  const LauncherState(
      {this.isDefault = false, this.canPrompt = false, this.mechanism});

  /// Cart Dash is the unit's current home/launcher.
  final bool isDefault;

  /// There is a way to ask the owner to make Cart Dash the launcher.
  final bool canPrompt;

  /// How [LauncherSetup.prompt] will ask: `qf` (the firmware's own launcher
  /// picker), `role` (Android's Home-role dialog) or `settings` (the Home
  /// settings screen); null when [canPrompt] is false.
  final String? mechanism;

  factory LauncherState.fromMap(Map<Object?, Object?> m) => LauncherState(
        isDefault: m['isDefault'] == true,
        canPrompt: m['canPrompt'] == true,
        mechanism: m['mechanism'] as String?,
      );
}

/// Lets the owner make Cart Dash the unit's home screen. Any Android head
/// unit hands one out ([HeadUnit.launcherSetup]); off Android there is none.
///
/// Cart Dash never sets the launcher itself — that needs system privileges a
/// normal app does not have. It only opens the platform's own chooser: on QF
/// firmware the Car Settings launcher picker (which writes the persistent
/// `launcher_default_app`, so the pick survives a reboot — a raw setprop does
/// not), and on stock Android the Home-role dialog, falling back to the Home
/// settings screen. Which one is used, and whether Cart Dash is the home
/// already, come from [status]; the chooser only exists where the firmware
/// has one, so a non-QF unit never touches `com.qf.carsettings`. A channel
/// failure reads as null/false (logged), never a throw.
class LauncherSetup {
  const LauncherSetup();

  static const _channel = MethodChannel('cartdash/launcher');

  /// Whether Cart Dash is the home now, and whether we can offer to set it.
  Future<LauncherState?> status() async {
    try {
      final m = await _channel.invokeMethod<Map<Object?, Object?>>('status');
      return m == null ? null : LauncherState.fromMap(m);
    } on Object catch (e) {
      debugPrint('launcher: status failed ($e)');
      return null;
    }
  }

  /// Opens the platform's launcher chooser for the owner to pick Cart Dash.
  /// Returns false when nothing could be opened.
  Future<bool> prompt() async {
    try {
      return await _channel.invokeMethod<bool>('prompt') ?? false;
    } on Object catch (e) {
      debugPrint('launcher: prompt failed ($e)');
      return false;
    }
  }
}
