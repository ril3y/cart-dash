import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The Control Center's brightness slider: this window's backlight through
/// the existing `cartdash/screen` channel (ScreenChannel.kt), which keeps
/// the owner's level under the idle dimmer (dim never goes above it, wake
/// returns to it). Off Android there is none and the slider is hidden.
abstract class PanelBrightness {
  /// 0..1; null until read.
  ValueListenable<double?> get level;

  /// Reads the level (the saved choice, else the system's).
  Future<void> load();

  void set(double level);

  void dispose();
}

/// Which brightness the Control Center uses: the channel on Android, none
/// elsewhere. Tests replace it.
PanelBrightness? Function() panelBrightnessFactory =
    () => !kIsWeb && Platform.isAndroid ? ChannelPanelBrightness() : null;

/// Android: `cartdash/screen` `level` / `set`, the choice saved in
/// `control.brightness` and applied again at start.
class ChannelPanelBrightness implements PanelBrightness {
  ChannelPanelBrightness(
      {MethodChannel channel = const MethodChannel('cartdash/screen'),
      SharedPreferencesAsync? prefs})
      : _channel = channel,
        _prefs = prefs ?? SharedPreferencesAsync();

  static const prefsKey = 'control.brightness';

  final MethodChannel _channel;
  final SharedPreferencesAsync _prefs;
  final _level = ValueNotifier<double?>(null);
  Timer? _save;
  bool _failed = false;

  @override
  ValueListenable<double?> get level => _level;

  @override
  Future<void> load() async {
    try {
      final saved = await _prefs.getDouble(prefsKey);
      if (saved != null) {
        _level.value = saved.clamp(.02, 1.0);
        await _call('set', {'level': _level.value});
        return;
      }
      final v = await _channel.invokeMethod<double>('level');
      if (v != null) _level.value = v.clamp(0.0, 1.0);
    } on Object catch (e) {
      _log('load', e);
    }
  }

  @override
  void set(double level) {
    final v = level.clamp(.02, 1.0);
    _level.value = v;
    unawaited(_call('set', {'level': v}));
    _save?.cancel();
    _save = Timer(const Duration(milliseconds: 600),
        () => unawaited(_prefs.setDouble(prefsKey, v)));
  }

  Future<void> _call(String method, Object? args) async {
    try {
      await _channel.invokeMethod<Object?>(method, args);
    } on Object catch (e) {
      _log(method, e);
    }
  }

  void _log(String what, Object e) {
    if (_failed) return;
    _failed = true;
    debugPrint('control: brightness $what failed ($e)');
  }

  @override
  void dispose() {
    _save?.cancel();
    _level.dispose();
  }
}

/// The Control Center's Dim tile over [inner]: [toggleDim] drops the
/// backlight to [dimLevel] (still readable at night, never off) and
/// remembers the level before; a second tap goes back to it. Moving the
/// brightness slider ([set]) overrides it: no longer dimmed, nothing to go
/// back to.
class BrightnessDimmer implements PanelBrightness {
  BrightnessDimmer(this.inner);

  final PanelBrightness inner;

  /// The lowest usable backlight (share of full).
  static const double dimLevel = .05;

  final _dimmed = ValueNotifier<bool>(false);
  double? _before;

  /// The Dim tile is on.
  ValueListenable<bool> get dimmed => _dimmed;

  @override
  ValueListenable<double?> get level => inner.level;

  @override
  Future<void> load() => inner.load();

  @override
  void set(double level) {
    _before = null;
    _dimmed.value = false;
    inner.set(level);
  }

  void toggleDim() {
    if (_dimmed.value) {
      final back = _before ?? 1;
      _before = null;
      _dimmed.value = false;
      inner.set(back);
    } else {
      final now = inner.level.value ?? 1;
      _before = now > dimLevel ? now : 1;
      _dimmed.value = true;
      inner.set(dimLevel);
    }
  }

  @override
  void dispose() {
    _dimmed.dispose();
    inner.dispose();
  }
}
