import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:cart_core/cart_core.dart' show Keys;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../bus_model.dart';
import 'weather_alerts.dart';
import 'weather_model.dart';
import 'weather_providers.dart';

/// Polling (docs/specs/2026-10-26-weather-app.md, "Polling and caching").
/// Weather and alerts are small and safety-relevant, so unlike album art
/// they run on any online network, the phone's hotspot included.
const Duration kAlertsEvery = Duration(minutes: 5);
const Duration kForecastEvery = Duration(minutes: 30);

/// The first retry after an error; it doubles up to the poll interval.
const Duration kRetryFirst = Duration(minutes: 1);

/// A forecast older than this is shown as stale ("updated 3 h ago").
const Duration kForecastStaleAfter = Duration(hours: 2);

/// Alerts not checked for this long say so ("alerts checked 40 min ago").
const Duration kAlertsStaleAfter = Duration(minutes: 15);

/// A new forecast once the cart is this far from the last one's point.
const double kRefetchAfterKm = 3;

/// Decimal places of the cart's position: [kRequestDecimals] for what is
/// sent (about 1 km) and [kSavedDecimals] for the last fix kept on the unit
/// (about 110 m, enough to pick the same forecast point).
const int kRequestDecimals = 2;
const int kSavedDecimals = 3;

/// The wait before the next try after [failures] errors in a row: 1, 2,
/// 4, 8... minutes, never longer than [every].
Duration retryBackoff(int failures, Duration every) {
  if (failures <= 0) return every;
  final m = kRetryFirst.inSeconds * math.pow(2, math.min(failures - 1, 10));
  return Duration(seconds: math.min(m.toInt(), every.inSeconds));
}

/// When one kind of request last ran and how it went.
class PollTrack {
  DateTime? lastAttempt;
  DateTime? lastSuccess;
  int failures = 0;

  /// Time for another try at [now] (polled every [every], backing off
  /// after errors).
  bool due(DateTime now, Duration every) {
    final last = lastAttempt;
    if (last == null) return true;
    return !now.isBefore(last.add(retryBackoff(failures, every)));
  }

  void ok(DateTime now) {
    lastAttempt = now;
    lastSuccess = now;
    failures = 0;
  }

  void failed(DateTime now) {
    lastAttempt = now;
    failures++;
  }

  /// Forget the schedule (a new place): due at once.
  void reset() {
    lastAttempt = null;
    failures = 0;
  }
}

/// Is there internet? Weather runs on any online network, metered or not.
typedef OnlineCheck = Future<bool> Function();

/// Android: `cartdash/net` status (NetChannel.kt) `online` (validated
/// internet), metered or not. Off Android there is no channel: assume
/// online and let the request decide.
Future<bool> anyNetworkOnline() async {
  try {
    final m = await const MethodChannel('cartdash/net')
        .invokeMapMethod<String, Object?>('status');
    return m?['online'] == true;
  } on MissingPluginException {
    return true;
  } on Object catch (e) {
    debugPrint('weather net: $e');
    return false;
  }
}

/// Where the last forecast, alerts, the last fix and the units are kept.
abstract class WeatherStore {
  Future<Map<String, Object?>?> read();
  Future<void> write(Map<String, Object?> data);
}

class MemoryWeatherStore implements WeatherStore {
  MemoryWeatherStore([this.data]);
  Map<String, Object?>? data;
  int writes = 0;

  @override
  Future<Map<String, Object?>?> read() async => data;

  @override
  Future<void> write(Map<String, Object?> d) async {
    writes++;
    data = jsonDecode(jsonEncode(d)) as Map<String, Object?>;
  }
}

/// One JSON file under app support (`weather/cache.json`).
class FileWeatherStore implements WeatherStore {
  FileWeatherStore(this.file);
  final File file;

  @override
  Future<Map<String, Object?>?> read() async {
    try {
      if (!await file.exists()) return null;
      return jsonDecode(await file.readAsString()) as Map<String, Object?>;
    } on Object catch (e) {
      debugPrint('weather cache: ignoring unreadable ${file.path}: $e');
      return null;
    }
  }

  @override
  Future<void> write(Map<String, Object?> data) async {
    try {
      await file.parent.create(recursive: true);
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(jsonEncode(data), flush: true);
      await tmp.rename(file.path);
    } on Object catch (e) {
      debugPrint('weather cache: $e');
    }
  }
}

/// Why there is nothing (or nothing new) to show.
enum WeatherState {
  /// No GPS fix yet and none saved.
  noFix,

  /// Fetching for the first time.
  loading,

  /// Offline with nothing cached.
  offline,

  /// The last try failed and nothing is cached.
  error,

  /// A report to show (maybe stale: see [WeatherService.stale]).
  ready,

  /// No weather service in this build (tests).
  unavailable,
}

/// The Weather app's data: the cart's position from `gps.*` (or the last
/// fix saved on the unit), forecasts and alerts fetched on a schedule,
/// cached on the unit, and what to announce.
///
/// NWS first; outside its area (a 404 for the point) Open-Meteo, which has
/// no alerts. Nothing here draws: the Weather app, its widgets, the status
/// bar and the alert banner all read this.
class WeatherService extends ChangeNotifier {
  WeatherService({
    this.primary,
    this.fallback,
    WeatherStore? store,
    OnlineCheck? online,
    DateTime Function()? clock,
    this.tickEvery = const Duration(seconds: 30),
    this.autoPoll = true,
  })  : _store = store ?? MemoryWeatherStore(),
        _online = online ?? anyNetworkOnline,
        _clock = clock ?? DateTime.now;

  /// No service: the app shows "not available" (tests and goldens that
  /// don't set one).
  factory WeatherService.none() => WeatherService(autoPoll: false);

  /// Usually [NwsProvider] (forecast and alerts).
  final WeatherProvider? primary;

  /// Usually [OpenMeteoProvider] (forecast only), used where [primary]
  /// has no coverage.
  final WeatherProvider? fallback;
  final WeatherStore _store;
  final OnlineCheck _online;
  final DateTime Function() _clock;
  final Duration tickEvery;

  /// Poll on a timer once attached (off in tests: they call [tick]).
  final bool autoPoll;

  bool get available => primary != null || fallback != null;

  final PollTrack forecastTrack = PollTrack();
  final PollTrack alertsTrack = PollTrack();
  final AlertTracker tracker = AlertTracker();

  WeatherUnits _units = const WeatherUnits();
  GeoPoint? _fix;
  bool _fixLive = false;
  DateTime? _fixSavedAt;
  WeatherReport? _report;
  List<WeatherAlert> _alerts = const [];
  DateTime? _alertsAt;
  GeoPoint? _alertsFor;

  /// Points NWS answered 404 for (outside its area).
  final Set<GeoPoint> _outside = {};
  bool _busy = false;
  bool? _wasOnline;
  Object? _error;
  BusModel? _bus;
  Timer? _timer;
  bool _disposed = false;

  DateTime get now => _clock();
  WeatherUnits get units => _units;
  set units(WeatherUnits u) {
    if (u == _units) return;
    _units = u;
    _changed(save: true);
  }

  /// The cart's position as kept on the unit ([kSavedDecimals]); null
  /// before the first fix.
  GeoPoint? get fix => _fix;

  /// [fix] is from the GPS now, not the one saved last time.
  bool get fixLive => _fixLive;

  /// What is sent to the services ([kRequestDecimals]).
  GeoPoint? get requestPoint => _fix == null
      ? null
      : GeoPoint.rounded(_fix!.lat, _fix!.lon, kRequestDecimals);

  WeatherReport? get report => _report;

  /// The last check found no internet.
  bool get offline => _wasOnline == false;

  /// The last attempt failed (shown under the data, not instead of it).
  Object? get error => _error;
  bool get busy => _busy;

  /// The report is older than [kForecastStaleAfter].
  bool get stale =>
      _report != null &&
      now.difference(_report!.fetchedAt) > kForecastStaleAfter;

  /// The service in use for the current point has official alerts.
  bool get alertsSupported {
    final at = requestPoint;
    if (at != null && _outside.contains(at)) return false;
    final src = _report?.source;
    if (src != null) return src.alerts;
    return primary?.source.alerts ?? false;
  }

  /// When alerts were last fetched; null = never.
  DateTime? get alertsCheckedAt => _alertsAt;

  /// Alerts not checked for [kAlertsStaleAfter].
  bool get alertsStale =>
      _alertsAt == null || now.difference(_alertsAt!) > kAlertsStaleAfter;

  WeatherState get state {
    if (!available) return WeatherState.unavailable;
    if (_report != null) return WeatherState.ready;
    if (_fix == null) return WeatherState.noFix;
    if (offline) return WeatherState.offline;
    if (_error != null && !_busy) return WeatherState.error;
    return WeatherState.loading;
  }

  /// Alerts in force now, most serious first. Expired or cancelled ones
  /// never show, cached or not; one with no end time only while the list
  /// is under an hour old.
  List<WeatherAlert> get active {
    final t = now;
    final fresh = _alertsAt != null &&
        t.difference(_alertsAt!) < const Duration(hours: 1);
    return activeAlerts([
      for (final a in _alerts)
        if (a.until != null || fresh) a
    ], t);
  }

  AlertLevel get level => topLevel(active);

  /// Every cached alert, in force or not (an alert opened from the banner
  /// that has since expired still shows its text, marked as over).
  List<WeatherAlert> get allAlerts => List.unmodifiable(_alerts);

  String? _requested;

  /// Asks the Weather app to open [id] (the banner, the takeover and the
  /// widgets): opening it is the owner seeing it.
  void requestAlert(String id) {
    _requested = id;
    acknowledge(id);
  }

  /// The alert asked for by [requestAlert], once.
  String? takeRequestedAlert() {
    final r = _requested;
    _requested = null;
    return r;
  }

  /// The most serious announced alert the owner has not dismissed yet.
  WeatherAlert? get pending {
    for (final a in active) {
      if (tracker.isPending(a.id)) return a;
    }
    return null;
  }

  /// The owner dismissed (or opened) [id].
  void acknowledge(String id) {
    if (!tracker.isPending(id)) return;
    tracker.acknowledge(id);
    _changed(save: true);
  }

  /// `weather.*` context for others (the Island theme's rain and clouds;
  /// docs/specs/2026-10-26-location-and-ambient-design.md). Not on the
  /// vehicle bus: cart_core is its only writer and stays free of network
  /// code, so this is the same names as a read-only map.
  Map<String, Object?> get context {
    final r = _report;
    final n = r?.now;
    double? f(double? c) => c == null ? null : c * 9 / 5 + 32;
    double? mph(double? k) => k == null ? null : k / 1.609344;
    return {
      'weather.tempF': f(n?.tempC),
      'weather.condition': n?.condition.name,
      'weather.isDay': n?.isDay,
      'weather.precipChancePct': n?.rainNextHourPct,
      'weather.windMph': mph(n?.windKmh),
      'weather.gustMph': mph(n?.gustKmh),
      'weather.alertLevel': level.name,
      'weather.updatedAt': r?.fetchedAt.toIso8601String(),
      'weather.stale': r == null || stale,
    };
  }

  /// Reads the cache: the last report, alerts, what was announced, the
  /// last fix and the units.
  Future<void> load() async {
    final j = await _store.read();
    if (j == null) return;
    try {
      _units = WeatherUnits.fromJson(j['units']);
      _fix = GeoPoint.fromJson(j['lastFix']);
      final r = j['report'];
      if (r is Map) _report = WeatherReport.fromJson(r);
      _alerts = [
        for (final a in (j['alerts'] as List? ?? const []))
          WeatherAlert.fromJson(a as Map)
      ];
      _alertsAt = DateTime.tryParse(j['alertsAt'] as String? ?? '');
      _alertsFor = GeoPoint.fromJson(j['alertsFor']);
      tracker.loadJson(j['tracker']);
      for (final o in (j['outside'] as List? ?? const [])) {
        if (GeoPoint.fromJson(o) case final g?) _outside.add(g);
      }
    } on Object catch (e) {
      debugPrint('weather cache: $e');
    }
    if (!_disposed) notifyListeners();
  }

  Map<String, Object?> _toJson() => {
        'v': 1,
        'units': _units.toJson(),
        if (_fix != null) 'lastFix': _fix!.toJson(),
        if (_report != null) 'report': _report!.toJson(),
        'alerts': [for (final a in _alerts) a.toJson()],
        if (_alertsAt != null) 'alertsAt': _alertsAt!.toIso8601String(),
        if (_alertsFor != null) 'alertsFor': _alertsFor!.toJson(),
        'tracker': tracker.toJson(),
        'outside': [for (final o in _outside) o.toJson()],
      };

  /// Follows `gps.*` on [bus] (the controller re-attaches after a source
  /// switch) and starts polling.
  void attach(BusModel bus) {
    _bus?.removeListener(_onBus);
    _bus = bus..addListener(_onBus);
    _onBus();
    if (autoPoll && available && _timer == null) {
      _timer = Timer.periodic(tickEvery, (_) => unawaited(tick()));
      unawaited(tick());
    }
  }

  void _onBus() {
    final bus = _bus;
    if (bus == null) return;
    final lat = bus[Keys.gpsLat], lon = bus[Keys.gpsLon];
    if (lat == null || lon == null || lat.isStale || lon.isStale) return;
    if (bus.flag(Keys.gpsFix) != true) return;
    final a = lat.asDouble, b = lon.asDouble;
    if (a == null || b == null) return;
    setFix(a, b);
  }

  /// A fresh fix (from the bus, or a test).
  void setFix(double lat, double lon) {
    final p = GeoPoint.rounded(lat, lon, kSavedDecimals);
    final first = _fix == null;
    final wasLive = _fixLive;
    _fixLive = true;
    if (p == _fix && wasLive) return;
    final before = requestPoint;
    _fix = p;
    // Saved at most every 5 min while driving.
    final t = now;
    final save = _fixSavedAt == null ||
        t.difference(_fixSavedAt!) > const Duration(minutes: 5);
    if (save) _fixSavedAt = t;
    _changed(save: save);
    if (first ||
        (before != null && before.kmTo(requestPoint!) > kRefetchAfterKm)) {
      if (autoPoll && _timer != null) unawaited(tick());
    }
  }

  /// One step of the schedule: fetch what is due (forecast every
  /// [kForecastEvery], alerts every [kAlertsEvery], sooner for a new
  /// place, later after errors) if there is internet, then update the
  /// announcements.
  Future<void> tick() async {
    if (_busy || _disposed || !available) return;
    final at = requestPoint;
    final t = now;
    if (at == null) return;
    final moved = _report == null || _report!.at.kmTo(at) > kRefetchAfterKm;
    // A new place is due at once (unless that place is already failing:
    // then the back-off holds).
    if (moved && _report != null && forecastTrack.failures == 0) {
      forecastTrack.reset();
    }
    final forecastDue = forecastTrack.due(t, kForecastEvery);
    final alertsWanted =
        (primary?.source.alerts ?? false) && !_outside.contains(at);
    if (_alertsFor != null &&
        _alertsFor!.kmTo(at) > 1 &&
        alertsTrack.failures == 0) {
      alertsTrack.reset();
    }
    final alertsDue = alertsWanted && alertsTrack.due(t, kAlertsEvery);
    if (!forecastDue && !alertsDue) {
      // Nothing to fetch: expiry and "updated N min ago" still move on.
      _announce();
      _changed();
      return;
    }
    _busy = true;
    try {
      final online = await _online();
      _wasOnline = online;
      if (!online) return;
      if (forecastDue) await _fetchForecast(at, t);
      if (alertsDue && !_outside.contains(at)) await _fetchAlerts(at, t);
      if (_outside.contains(at) && _alerts.isNotEmpty) {
        // Out of NWS's area: its alerts were for somewhere else.
        _alerts = const [];
        _alertsFor = at;
      }
    } finally {
      _busy = false;
      _announce();
      _changed(save: true);
    }
  }

  Future<void> _fetchForecast(GeoPoint at, DateTime t) async {
    WeatherProvider? p =
        _outside.contains(at) ? fallback : (primary ?? fallback);
    if (p == null) return;
    try {
      try {
        _report = await p.forecast(at, t);
      } on OutsideCoverage {
        _outside.add(at);
        p = fallback;
        if (p == null) rethrow;
        _report = await p.forecast(at, t);
      }
      _error = null;
      forecastTrack.ok(t);
    } on Object catch (e) {
      debugPrint('weather forecast: $e');
      _error = e;
      forecastTrack.failed(t);
    }
  }

  Future<void> _fetchAlerts(GeoPoint at, DateTime t) async {
    final p = primary;
    if (p == null || !p.source.alerts) return;
    try {
      _alerts = await p.alerts(at);
      _alertsAt = t;
      _alertsFor = at;
      alertsTrack.ok(t);
    } on OutsideCoverage {
      _outside.add(at);
      alertsTrack.ok(t);
    } on Object catch (e) {
      debugPrint('weather alerts: $e');
      _error ??= e;
      alertsTrack.failed(t);
    }
  }

  void _announce() {
    final before = tracker.pendingIds.length;
    tracker.update(active, now);
    if (tracker.pendingIds.length != before) _changed(save: true);
  }

  void _changed({bool save = false}) {
    if (_disposed) return;
    notifyListeners();
    if (save) unawaited(_store.write(_toJson()));
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _bus?.removeListener(_onBus);
    super.dispose();
  }
}
