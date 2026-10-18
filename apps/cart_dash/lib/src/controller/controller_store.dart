import 'dart:async';
import 'dart:convert';

import 'package:cart_core/cart_core.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../backend.dart';
import '../bus_model.dart';

/// The Controller app's reads:
///
/// - the stored settings (`ctrlsettings.v1`, real controller only): read
///   once when the controller connects and on "Read again", shown from
///   the cache otherwise;
/// - every live value, polled every [livePeriod] while the Live tab is
///   open ([watchLive] / [unwatchLive]).
///
/// READMEM only, through cart_core.
class ControllerStore extends ChangeNotifier {
  ControllerStore._(this._prefs);

  factory ControllerStore.memory() => ControllerStore._(null);

  static const settingsKey = 'ctrlsettings.v1';
  static const livePeriod = Duration(seconds: 2);

  final SharedPreferencesAsync? _prefs;

  Map<String, Object?>? _savedSettings; // real controller
  ControllerReadout? _settings;
  ControllerReadout? _live;
  Object? _settingsError, _liveError;
  bool _readingSettings = false, _readingLive = false;
  DashBackend? _backend;
  BusModel? _bus;
  bool _simulated = false;
  String? _lastLink;
  int _watchers = 0;
  Timer? _liveTimer;
  bool _disposed = false;

  static Future<ControllerStore> load(SharedPreferencesAsync prefs) async {
    final s = ControllerStore._(prefs);
    try {
      final raw = await prefs.getString(settingsKey);
      if (raw != null) s._savedSettings = (jsonDecode(raw) as Map).cast();
    } on Object catch (e) {
      debugPrint('controller: ignoring unreadable settings cache: $e');
    }
    return s;
  }

  ControllerReadout? get settings => _settings;
  ControllerReadout? get live => _live;
  Object? get settingsError => _settingsError;
  Object? get liveError => _liveError;
  bool get readingSettings => _readingSettings;
  ControllerInfoView? get info => _backend?.controllerInfo;

  void attach(DashBackend backend, BusModel bus) {
    _bus?.removeListener(_onBus);
    _backend = backend;
    _bus = bus;
    _simulated = backend.config.excar == SourceMode.sim;
    _lastLink = null;
    _live = null;
    _settingsError = _liveError = null;
    _settings = null;
    final saved = _savedSettings;
    if (!_simulated && saved != null) {
      try {
        _settings = ControllerReadout.fromJson(saved);
      } on Object catch (e) {
        debugPrint('controller: ignoring unreadable settings cache: $e');
      }
    }
    bus.addListener(_onBus);
    _onBus();
    _notify();
  }

  void _onBus() {
    final link = _bus?.text(Keys.ctrlLink);
    if (link == 'connected' && _lastLink != 'connected') {
      unawaited(readSettings());
      if (_watchers > 0) unawaited(_pollLive());
    }
    _lastLink = link;
  }

  Future<void> readSettings() async {
    final b = _backend;
    if (b == null || _readingSettings) return;
    _readingSettings = true;
    _notify();
    try {
      final s = await b.readControllerSettings();
      if (!identical(b, _backend)) return;
      _settings = s;
      _settingsError = null;
      if (!_simulated) {
        final j = s.toJson();
        _savedSettings = j;
        unawaited(_prefs?.setString(settingsKey, jsonEncode(j)));
      }
    } on Object catch (e) {
      if (identical(b, _backend)) _settingsError = e;
    } finally {
      if (identical(b, _backend)) _readingSettings = false;
      _notify();
    }
  }

  /// The Live tab is showing: poll every [livePeriod].
  void watchLive() {
    _watchers++;
    if (_watchers == 1) {
      unawaited(_pollLive());
      _liveTimer = Timer.periodic(livePeriod, (_) => unawaited(_pollLive()));
    }
  }

  void unwatchLive() {
    if (_watchers == 0) return;
    _watchers--;
    if (_watchers == 0) {
      _liveTimer?.cancel();
      _liveTimer = null;
    }
  }

  Future<void> _pollLive() async {
    final b = _backend;
    if (b == null || _readingLive) return;
    if (_bus?.text(Keys.ctrlLink) != 'connected') return;
    _readingLive = true;
    try {
      final l = await b.readControllerLive();
      if (!identical(b, _backend)) return;
      _live = l;
      _liveError = null;
    } on Object catch (e) {
      if (identical(b, _backend)) _liveError = e;
    } finally {
      if (identical(b, _backend)) _readingLive = false;
      _notify();
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _liveTimer?.cancel();
    _bus?.removeListener(_onBus);
    super.dispose();
  }
}
