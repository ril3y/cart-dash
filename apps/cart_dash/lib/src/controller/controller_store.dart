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
/// A full live readout takes about 0.9 s over the USB link (measured
/// 2026-10-26), mostly the sparse groups far from the dense monitor block.
/// So fast mode reads only [fastGroups] (one dense address range) on most
/// polls and everything every [fullEvery]th poll, merging the partial read
/// into the last full one: [live] always carries every reading, and
/// [lastRead] is exactly what the newest poll read.
///
/// READMEM only, through cart_core.
class ControllerStore extends ChangeNotifier {
  ControllerStore._(this._prefs);

  factory ControllerStore.memory() => ControllerStore._(null);

  static const settingsKey = 'ctrlsettings.v1';
  static const livePeriod = Duration(seconds: 2);

  /// Floor between the starts of two fast-mode live reads.
  static const fastPeriod = Duration(milliseconds: 250);

  /// Vendor groups read on every fast poll: the dense monitor block
  /// (0x1da–0x42e on TFW-P0301), where the inputs, states and raw signals
  /// live.
  static const fastGroups = {
    'Monitor',
    'State Monitor',
    kRawSignalGroupName,
    'BMS Monitor',
    'VCU Monitor',
    'Pump Monitor',
  };
  static const kRawSignalGroupName = 'Raw Signal';

  /// In fast mode, one poll in this many reads every group.
  static const fullEvery = 5;

  final SharedPreferencesAsync? _prefs;

  Map<String, Object?>? _savedSettings; // real controller
  ControllerReadout? _settings;
  ControllerReadout? _live;
  ControllerReadout? _lastRead;
  bool _lastReadFull = true;
  int _fastCount = 0;
  int _linkGeneration = 0;
  bool _liveCurrent = false;
  Object? _settingsError, _liveError;
  bool _readingSettings = false, _readingLive = false;
  DashBackend? _backend;
  BusModel? _bus;
  bool _simulated = false;
  String? _lastLink;
  int _watchers = 0;
  int _fastWatchers = 0;
  Timer? _liveTimer;
  Duration? _lastLiveReadTime, _lastPartialReadTime;
  Duration _liveReadTotal = Duration.zero;
  int _liveReads = 0;
  Duration _partialReadTotal = Duration.zero;
  int _partialReads = 0;
  int _polls = 0;
  DateTime? _rateFrom;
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

  /// What the newest poll actually read (a partial readout in fast mode;
  /// see [lastReadFull]).
  ControllerReadout? get lastRead => _lastRead;
  bool get lastReadFull => _lastReadFull;
  Object? get settingsError => _settingsError;
  Object? get liveError => _liveError;
  bool get liveConnected => _lastLink == 'connected';
  bool get liveCurrent => _liveCurrent;
  bool get readingSettings => _readingSettings;
  ControllerInfoView? get info => _backend?.controllerInfo;

  /// How long the newest full live readout took over the link.
  Duration? get lastLiveReadTime => _lastLiveReadTime;

  /// Mean live readout time since the store attached (null before one).
  Duration? get meanLiveReadTime =>
      _liveReads == 0 ? null : _liveReadTotal ~/ _liveReads;

  /// How long the newest fast partial read ([fastGroups]) took.
  Duration? get lastPartialReadTime => _lastPartialReadTime;
  Duration? get meanPartialReadTime =>
      _partialReads == 0 ? null : _partialReadTotal ~/ _partialReads;

  /// Live polls per second since fast mode was last switched on (null
  /// before two polls).
  double? get pollRate {
    final from = _rateFrom;
    if (from == null || _polls < 2) return null;
    final s = DateTime.now().difference(from).inMilliseconds / 1000;
    return s <= 0 ? null : (_polls - 1) / s;
  }

  /// True while a fast watcher keeps the live poll back-to-back.
  bool get fastLive => _fastWatchers > 0;

  void attach(DashBackend backend, BusModel bus) {
    _bus?.removeListener(_onBus);
    _backend = backend;
    _bus = bus;
    _simulated = backend.config.excar == SourceMode.sim;
    _linkGeneration++;
    _readingLive = _liveCurrent = false;
    _lastLink = null;
    _live = null;
    _lastRead = null;
    _lastReadFull = true;
    _fastCount = 0;
    _liveReadTotal = _partialReadTotal = Duration.zero;
    _liveReads = _partialReads = _polls = 0;
    _lastLiveReadTime = _lastPartialReadTime = null;
    _rateFrom = null;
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
    if (_lastLink == link) return;
    _lastLink = link;
    _linkGeneration++;
    _liveCurrent = false;
    if (liveConnected) {
      _liveError = null;
      unawaited(readSettings());
      if (_watchers > 0) unawaited(_pollLive());
    }
    _notify();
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
    if (fast && _fastWatchers++ == 0) {
      _polls = 0;
      _rateFrom = null;
    }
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
    // Fast mode: the dense groups only, except every [fullEvery]th poll
    // (and whenever there is no full readout to merge into yet).
    final generation = _linkGeneration;
    final fast = _fastWatchers > 0;
    final n = fast ? _fastCount++ : 0;
    final partial = fast && _liveCurrent && _live != null && n % fullEvery != 0;
    try {
      final l = await b.readControllerLive(groups: partial ? fastGroups : null);
      if (!identical(b, _backend) || _linkGeneration != generation) return;
      _liveCurrent = true;
      _lastRead = l;
      _lastReadFull = !partial;
      _live = partial ? _merge(_live!, l) : l;
      _liveError = null;
      _polls++;
      _rateFrom ??= DateTime.now();
      _recordReadTime(sw.elapsed, l.values.length, partial: partial);
    } on Object catch (e) {
      if (identical(b, _backend) && _linkGeneration == generation) {
        _liveCurrent = false;
        _liveError = e;
      }
    } finally {
      if (identical(b, _backend)) _readingLive = false;
      _notify();
      if (_fastWatchers > 0 && identical(b, _backend)) {
        _scheduleFast(sw.elapsed);
      }
    }
  }

  /// [full] with every value [part] re-read replaced (same order); values
  /// only in [part] are appended.
  static ControllerReadout _merge(
      ControllerReadout full, ControllerReadout part) {
    final fresh = {for (final v in part.values) v.name: v};
    final out = [for (final v in full.values) fresh.remove(v.name) ?? v];
    out.addAll(fresh.values);
    return ControllerReadout(
        readAt: part.readAt, table: part.table ?? full.table, values: out);
  }

  void _recordReadTime(Duration took, int values, {required bool partial}) {
    if (partial) {
      _lastPartialReadTime = took;
      _partialReadTotal += took;
      _partialReads++;
    } else {
      _lastLiveReadTime = took;
      _liveReadTotal += took;
      _liveReads++;
    }
    final n = partial ? _partialReads : _liveReads;
    // First read of each kind, then every 25th: the link timing in logcat.
    if (n == 1 || n % 25 == 0) {
      final mean = partial ? meanPartialReadTime! : meanLiveReadTime!;
      final rate = pollRate;
      debugPrint('controller: ${partial ? 'partial' : 'full'} live readout of '
          '$values values took ${took.inMilliseconds} ms (mean '
          '${mean.inMilliseconds} ms over $n reads'
          '${_fastWatchers > 0 ? ', fast mode' : ''}'
          '${rate == null ? '' : ', ${rate.toStringAsFixed(2)} polls/s'})');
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
