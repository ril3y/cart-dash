import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../settings.dart';

/// The Control Center's brightness slider: this window's backlight through
/// the existing `cartdash/screen` channel (ScreenChannel.kt), which keeps
/// the owner's level under the idle dimmer (dim never goes above it, wake
/// returns to it). Off Android there is none and the slider is hidden.
abstract class PanelBrightness {
  /// 0..1; null until read.
  ValueListenable<double?> get level;

  /// Reads the level (the saved choice, else the system's). With
  /// [restoreSaved] false the saved choice is read but not applied (the
  /// caller applies its own level next).
  Future<void> load({bool restoreSaved = true});

  /// The owner's choice: applied and saved, so it comes back at start.
  void set(double level);

  /// Applied now but not saved: the sun's level, a manual Dim. A restart
  /// never comes back to it.
  void apply(double level);

  void dispose();
}

/// Tests: replaces the head unit's brightness (`HeadUnit.panelBrightness()`,
/// the channel on Android, none elsewhere) in the Control Center.
PanelBrightness? Function()? panelBrightnessFactory;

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
  Future<void> load({bool restoreSaved = true}) async {
    try {
      final saved = await _prefs.getDouble(prefsKey);
      if (saved != null && restoreSaved) {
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

  @override
  void apply(double level) {
    final v = level.clamp(.02, 1.0);
    _level.value = v;
    unawaited(_call('set', {'level': v}));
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

/// The backlight's policy over [inner] (the channel): the Control Center's
/// slider and Dim tile, and with [DashSettings.brightnessBySun] the sun.
///
/// **By the sun** (when [settings] and [isNight] are given and the setting
/// is on): full by day, [DashSettings.nightBrightness] at night, applied at
/// start and whenever [follow] sees day turn to night or back. The slider
/// still works: after dark it sets the night level (saved); by day it holds
/// until the light changes. Nothing the sun applies is saved as the owner's
/// level.
///
/// **Otherwise** the slider is the owner's level, saved and applied again
/// at start.
///
/// **Dim** ([toggleDim]) drops the backlight to [dimLevel] (a tunnel, a dark
/// garage: still readable, never off) and is never saved, so a restart does
/// not come back dim. A second tap goes back (to the sun's level, or the
/// level before); moving the slider or the light changing ends it too.
class BrightnessDimmer implements PanelBrightness {
  BrightnessDimmer(this.inner, {this.settings, this.isNight}) {
    settings?.addListener(_settingsChanged);
    _bySunSeen = bySun;
  }

  final PanelBrightness inner;

  /// The owner's settings; null = no sun policy (tests, other hosts).
  final DashSettings? settings;

  /// Night by the sun now (civil dusk to dawn, else the fixed schedule).
  final bool Function()? isNight;

  /// The lowest usable backlight (share of full).
  static const double dimLevel = .05;

  final _dimmed = ValueNotifier<bool>(false);
  double? _before;
  bool? _night;
  late bool _bySunSeen;
  bool _loaded = false;

  /// The Dim tile is on.
  ValueListenable<bool> get dimmed => _dimmed;

  /// The sun decides the backlight now.
  bool get bySun =>
      settings != null && isNight != null && settings!.brightnessBySun;

  /// The level the sun asks for now (full by day).
  double get sunLevel => isNight!() ? settings!.nightBrightness : 1.0;

  @override
  ValueListenable<double?> get level => inner.level;

  @override
  Future<void> load({bool restoreSaved = true}) async {
    if (!bySun) {
      await inner.load(restoreSaved: restoreSaved);
    } else {
      await inner.load(restoreSaved: false);
      _night = isNight!();
      inner.apply(sunLevel);
    }
    _loaded = true;
  }

  /// Re-checks day or night (the app's minute tick, the sun context): on a
  /// change, ends a manual Dim and applies the sun's level.
  void follow() {
    if (!_loaded || !bySun) return;
    final n = isNight!();
    if (n == _night) return;
    _night = n;
    _endDim();
    inner.apply(sunLevel);
  }

  void _settingsChanged() {
    final now = bySun;
    if (now == _bySunSeen) return;
    _bySunSeen = now;
    if (!_loaded) return;
    _endDim();
    if (now) {
      _night = isNight!();
      inner.apply(sunLevel);
    } else {
      // Back to the owner's saved level (else the system's).
      _night = null;
      unawaited(inner.load());
    }
  }

  void _endDim() {
    _before = null;
    _dimmed.value = false;
  }

  @override
  void set(double level) {
    _endDim();
    if (bySun) {
      if (isNight!()) settings!.nightBrightness = level;
      inner.apply(level);
    } else {
      inner.set(level);
    }
  }

  @override
  void apply(double level) => inner.apply(level);

  void toggleDim() {
    if (_dimmed.value) {
      final back = bySun ? sunLevel : (_before ?? 1);
      _endDim();
      inner.apply(back);
    } else {
      final now = inner.level.value ?? 1;
      _before = now > dimLevel ? now : 1;
      _dimmed.value = true;
      inner.apply(dimLevel);
    }
  }

  @override
  void dispose() {
    settings?.removeListener(_settingsChanged);
    _dimmed.dispose();
    inner.dispose();
  }
}
