import 'dart:async';
import 'dart:io' show Platform;

import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'control_center.dart';

/// Android's own status bar, which an edge swipe slides over Cart Dash
/// even in immersive mode (and from which the white system shade opens).
/// On Android 10 it can be moved above the glass with a negative top
/// overscan (SystemBarsChannel.kt has the details); nothing else an app can
/// do stops the swipe (docs/specs/2026-10-26-control-center.md, "System
/// status bar").
abstract class SystemBars {
  /// The unit can do it (Android 10).
  Future<bool> supported();

  /// Moves the status bar off the glass ([hide]) or back. Returns null when
  /// done, else why not.
  Future<String?> hideStatusBar(bool hide);
}

/// The channel on Android, none elsewhere. Tests replace it.
SystemBars? Function() systemBarsFactory =
    () => !kIsWeb && Platform.isAndroid ? ChannelSystemBars() : null;

/// `cartdash/systembars` (SystemBarsChannel.kt).
class ChannelSystemBars implements SystemBars {
  ChannelSystemBars(
      {MethodChannel channel = const MethodChannel('cartdash/systembars')})
      : _channel = channel;
  final MethodChannel _channel;

  @override
  Future<bool> supported() async {
    try {
      return await _channel.invokeMethod<bool>('supported') ?? false;
    } on Object catch (e) {
      debugPrint('systembars: supported failed ($e)');
      return false;
    }
  }

  @override
  Future<String?> hideStatusBar(bool hide) async {
    try {
      final r = await _channel
          .invokeMethod<Map<Object?, Object?>>('hideStatusBar', {'hide': hide});
      if (r?['ok'] == true) return null;
      return '${r?['error'] ?? 'refused'}';
    } on Object catch (e) {
      return '$e';
    }
  }
}

/// Settings › Display › "Hide Android's status bar": saved in
/// `control.hideStatusBar` (default off), applied at every start while on
/// (the overscan also survives a reboot by itself), and undone when turned
/// off.
class StatusBarHider extends ChangeNotifier {
  StatusBarHider(this.bars, {SharedPreferencesAsync? prefs})
      : _prefs = prefs ?? SharedPreferencesAsync();

  static const prefsKey = 'control.hideStatusBar';

  final SystemBars bars;
  final SharedPreferencesAsync _prefs;
  bool _supported = false;
  bool _on = false;
  String? _error;
  bool _disposed = false;

  bool get supported => _supported;
  bool get on => _on;

  /// Why the last change did not take.
  String? get error => _error;

  /// Reads the choice and applies it when on.
  Future<void> load() async {
    _supported = await bars.supported();
    try {
      _on = await _prefs.getBool(prefsKey) ?? false;
    } on Object catch (e) {
      debugPrint('systembars: $prefsKey unreadable ($e)');
    }
    if (_supported && _on) _error = await bars.hideStatusBar(true);
    _changed();
  }

  Future<void> set(bool on) async {
    if (!_supported) return;
    _on = on;
    _changed();
    _error = await bars.hideStatusBar(on);
    try {
      await _prefs.setBool(prefsKey, on);
    } on Object catch (e) {
      debugPrint('systembars: save failed ($e)');
    }
    _changed();
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// The switch in Settings › Display; nothing where the unit cannot do it.
class SystemStatusBarSwitch extends StatelessWidget {
  const SystemStatusBarSwitch({super.key});

  @override
  Widget build(BuildContext context) {
    final hider = ControlCenterScope.maybeOf(context)?.statusBar;
    if (hider == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: hider,
      builder: (context, _) {
        if (!hider.supported) return const SizedBox.shrink();
        final t = context.type;
        final err = hider.error;
        return Padding(
          padding: const EdgeInsets.only(top: 22),
          child: Row(children: [
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text("Hide Android's status bar",
                        style: t.body.copyWith(fontWeight: FontWeight.w600)),
                    Text(
                        err == null
                            ? 'A swipe from the top edge no longer brings '
                                "down the system's bar and shade; the "
                                'Control Center is pulled from the top bar'
                            : 'Could not change it: $err',
                        style: t.caption.copyWith(
                            color: err == null ? null : context.palette.warn)),
                  ]),
            ),
            const SizedBox(width: 12),
            Switch(
              key: const Key('settings.hideStatusBar'),
              value: hider.on,
              onChanged: (v) => unawaited(hider.set(v)),
            ),
          ]),
        );
      },
    );
  }
}
