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
///   open ([watchLive] / [unwatchLive]), or back-to-back (no faster than
///   [fastPeriod]) while a fast watcher (the Changes view, the input
///   mapping wizard) is open ([watchLive] with `fast: true`).
///
/// Live reads go out on the driver's bulk lane, which the transaction queue
/// serves only after the dash telemetry's live and slow lanes: polling
/// back-to-back fills idle link time and never starves the telemetry poll
/// (it waits at most one bulk transaction).
///
/// READMEM only, through cart_core.
class ControllerStore extends ChangeNotifier {
  ControllerStore._(this._prefs);

  factory ControllerStore.memory() => ControllerStore._(null);

  static const settingsKey = 'ctrlsettings.v1';
  static const livePeriod = Duration(seconds: 2);

  /// Floor between the starts of two fast-mode live reads.
  static const fastPeriod = Duration(milliseconds: 250);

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
  int _fastWatchers = 0;
  Timer? _liveTimer;
  Duration? _lastLiveReadTime;
  Duration _liveReadTotal = Duration.zero;
  int _liveReads = 0;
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

  /// How long the newest full live readout took over the link.
  Duration? get lastLiveReadTime => _lastLiveReadTime;

  /// Mean live readout time since the store attached (null before one).
  Duration? get meanLiveReadTime =>
      _liveReads == 0 ? null : _liveReadTotal ~/ _liveReads;

  /// True while a fast watcher keeps the live poll back-to-back.
  bool get fastLive => _fastWatchers > 0;

  void attach(DashBackend backend, BusModel bus) {
    _bus?.removeListener(_onBus);
    _backend = backend;
    _bus = bus;
    _simulated = backend.config.excar == SourceMode.sim;
    _lastLink = null;
    _live = null;
    _liveReadTotal = Duration.zero;
    _liveReads = 0;
    _lastLiveReadTime = null;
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

  /// A live view is showing: poll every [livePeriod], or back-to-back
  /// (at most every [fastPeriod]) while any watcher asked for [fast].
  void watchLive({bool fast = false}) {
    _watchers++;
    if (fast) _fastWatchers++;
    if (_watchers == 1) unawaited(_pollLive());
    _reschedule();
  }

  void unwatchLive({bool fast = false}) {
    if (_watchers == 0) return;
    _watchers--;
    if (fast && _fastWatchers > 0) _fastWatchers--;
    _reschedule();
  }

  /// Slow mode: one periodic timer. Fast mode: the next read is scheduled
  /// when the current one finishes ([_pollLive]), so reads never overlap.
  void _reschedule() {
    _liveTimer?.cancel();
    _liveTimer = null;
    if (_watchers == 0) return;
    if (_fastWatchers > 0) {
      if (!_readingLive) _scheduleFast(Duration.zero);
    } else {
      _liveTimer = Timer.periodic(livePeriod, (_) => unawaited(_pollLive()));
    }
  }

  void _scheduleFast(Duration took) {
    if (_disposed || _fastWatchers == 0) return;
    _liveTimer?.cancel();
    final wait = fastPeriod - took;
    _liveTimer = Timer(wait > Duration.zero ? wait : Duration.zero,
        () => unawaited(_pollLive()));
  }

  Future<void> _pollLive() async {
    final b = _backend;
    if (b == null || _readingLive) return;
    if (_bus?.text(Keys.ctrlLink) != 'connected') {
      // Link down (e.g. key off): fast mode retries at the slow period; the
      // bus listener also re-polls as soon as the link is back.
      if (_fastWatchers > 0) {
        _liveTimer?.cancel();
        _liveTimer = Timer(livePeriod, () => unawaited(_pollLive()));
      }
      return;
    }
    _readingLive = true;
    final sw = Stopwatch()..start();
    try {
      final l = await b.readControllerLive();
      if (!identical(b, _backend)) return;
      _live = l;
      _liveError = null;
      _recordReadTime(sw.elapsed, l.values.length);
    } on Object catch (e) {
      if (identical(b, _backend)) _liveError = e;
    } finally {
      if (identical(b, _backend)) _readingLive = false;
      _notify();
      if (_fastWatchers > 0 && identical(b, _backend)) {
        _scheduleFast(sw.elapsed);
      }
    }
  }

  void _recordReadTime(Duration took, int values) {
    _lastLiveReadTime = took;
    _liveReadTotal += took;
    _liveReads++;
    // First read, then every 25th: enough to measure the link in logcat.
    if (_liveReads == 1 || _liveReads % 25 == 0) {
      debugPrint('controller: live readout of $values values took '
          '${took.inMilliseconds} ms (mean '
          '${meanLiveReadTime!.inMilliseconds} ms over $_liveReads reads'
          '${_fastWatchers > 0 ? ', fast mode' : ''})');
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
