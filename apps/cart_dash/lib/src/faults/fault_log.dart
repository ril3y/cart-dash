import 'dart:async';
import 'dart:convert';

import 'package:cart_core/cart_core.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../backend.dart';
import '../bus_model.dart';

/// The controller's key-on hours and odometer at one moment. The
/// controller stores only key-on hours with a fault record, so the dash
/// logs this pair while it is connected and turns a record's hours into
/// miles afterwards.
@immutable
class OdoPoint {
  const OdoPoint(this.hours, this.km);
  final double hours;
  final double km;
}

/// Mileage for a fault record, from [FaultLog.mileageAt].
@immutable
class MileageAt {
  const MileageAt(this.km, {required this.exact});
  final double km;

  /// Within about a minute of a logged point (or a fault the dash saw
  /// happen); otherwise interpolated between two points.
  final bool exact;

  double get miles => km / 1.609344;
}

/// What the dash saw on the bus when an active fault or alarm appeared.
@immutable
class FaultEvent {
  const FaultEvent({
    required this.alarm,
    required this.code,
    required this.at,
    this.hours,
    this.km,
    this.mph,
    this.packVolts,
    this.packAmps,
    this.lat,
    this.lon,
  });

  final bool alarm;
  final int code;
  final DateTime at;
  final double? hours;
  final double? km;
  final double? mph;
  final double? packVolts;
  final double? packAmps;
  final double? lat;
  final double? lon;

  Map<String, Object?> toJson() => {
        'alarm': alarm,
        'code': code,
        'at': at.toIso8601String(),
        if (hours != null) 'h': hours,
        if (km != null) 'km': km,
        if (mph != null) 'mph': mph,
        if (packVolts != null) 'v': packVolts,
        if (packAmps != null) 'a': packAmps,
        if (lat != null) 'lat': lat,
        if (lon != null) 'lon': lon,
      };

  static FaultEvent fromJson(Map<String, Object?> j) {
    double? d(String k) => (j[k] as num?)?.toDouble();
    return FaultEvent(
      alarm: j['alarm'] as bool,
      code: (j['code'] as num).toInt(),
      at: DateTime.parse(j['at'] as String),
      hours: d('h'),
      km: d('km'),
      mph: d('mph'),
      packVolts: d('v'),
      packAmps: d('a'),
      lat: d('lat'),
      lon: d('lon'),
    );
  }
}

/// Settings › Faults' memory:
///
/// - the last history read from the controller (`faults.v1`), shown at
///   once with its read time;
/// - an automatic read when the controller connects and when a new active
///   fault or alarm appears;
/// - key-on hours ↔ odometer points (`odolog.v1`) for [mileageAt];
/// - the bus context of every fault the dash saw happen (`faultevents.v1`).
///
/// Simulated cart data is never saved: with a simulated controller all of
/// this lives in memory only and the saved real data is left untouched.
class FaultLog extends ChangeNotifier {
  FaultLog._(this._prefs, this._now);

  factory FaultLog.memory({DateTime Function()? clock}) =>
      FaultLog._(null, clock ?? DateTime.now);

  static const historyKey = 'faults.v1';
  static const odoKey = 'odolog.v1';
  static const eventsKey = 'faultevents.v1';
  static const maxOdoPoints = 5000;
  static const maxEvents = 200;

  /// Log a new odometer point after this much key-on time or distance.
  static const odoEveryHours = 0.02;
  static const odoEveryKm = 0.2;

  final SharedPreferencesAsync? _prefs;
  final DateTime Function() _now;

  Map<String, Object?>? _savedJson; // real data, from or for prefs
  Map<String, Object?>? _simJson; // simulated data, memory only
  FaultHistoryView? _view;
  FaultCatalog? _catalog;
  List<OdoPoint> _odo = [];
  List<FaultEvent> _events = [];

  DashBackend? _backend;
  BusModel? _bus;
  bool _simulated = false;
  bool _reading = false;
  Object? _error;
  String? _lastLink;
  Set<String> _active = {};
  Timer? _readSoon;
  bool _disposed = false;

  static Future<FaultLog> load(SharedPreferencesAsync prefs,
      {DateTime Function()? clock}) async {
    final l = FaultLog._(prefs, clock ?? DateTime.now);
    try {
      final h = await prefs.getString(historyKey);
      if (h != null) l._savedJson = (jsonDecode(h) as Map).cast();
      final o = await prefs.getString(odoKey);
      if (o != null) {
        l._odo = [
          for (final p in jsonDecode(o) as List)
            OdoPoint(
                ((p as List)[0] as num).toDouble(), (p[1] as num).toDouble())
        ];
      }
      final e = await prefs.getString(eventsKey);
      if (e != null) {
        l._events = [
          for (final x in jsonDecode(e) as List)
            FaultEvent.fromJson((x as Map).cast())
        ];
      }
    } on Object catch (e) {
      debugPrint('faults: ignoring unreadable saved data: $e');
    }
    return l;
  }

  /// The last history read (simulated or real, matching the current
  /// source), or null before the first read.
  FaultHistoryView? get history => _view;
  FaultCatalog? get catalog => _catalog;
  bool get reading => _reading;

  /// Why the last read failed; null after a good read.
  Object? get error => _error;
  List<OdoPoint> get odometerLog => List.unmodifiable(_odo);
  List<FaultEvent> get events => List.unmodifiable(_events);

  /// Follows [backend] and [bus] (call again after a source switch).
  void attach(DashBackend backend, BusModel bus) {
    _bus?.removeListener(_onBus);
    _backend = backend;
    _bus = bus;
    _simulated = backend.config.excar == SourceMode.sim;
    _lastLink = null;
    _active = _activeNow(bus);
    _error = null;
    _simJson = null;
    _catalog = null;
    _rebuild();
    bus.addListener(_onBus);
    unawaited(backend.faultCatalog().then((c) {
      if (!identical(_backend, backend)) return;
      _catalog = c;
      _rebuild();
    }, onError: (Object e) => debugPrint('faults: no catalog ($e)')));
    _onBus();
  }

  Map<String, Object?>? get _json => _simulated ? _simJson : _savedJson;

  void _rebuild() {
    final j = _json;
    try {
      _view = j == null ? null : FaultHistoryView.fromJson(j, _catalog);
    } on Object catch (e) {
      debugPrint('faults: ignoring unreadable history: $e');
      _view = null;
    }
    notifyListeners();
  }

  /// Reads the history now (the "Read again" button, and the automatic
  /// reads). Errors land in [error]; the previous history stays.
  Future<void> read() async {
    final b = _backend;
    if (b == null || _reading) return;
    _reading = true;
    notifyListeners();
    try {
      final h = await b.readFaultHistory();
      if (!identical(_backend, b)) return;
      final j = h.toJson();
      if (_simulated) {
        _simJson = j;
      } else {
        _savedJson = j;
        unawaited(_prefs?.setString(historyKey, jsonEncode(j)));
      }
      _error = null;
      _rebuild();
    } on Object catch (e) {
      if (identical(_backend, b)) _error = e;
    } finally {
      if (identical(_backend, b)) {
        _reading = false;
        notifyListeners();
      }
    }
  }

  /// Miles for a record set at [runtimeSeconds] of key-on time: exact near
  /// a logged point, interpolated between two, null outside the log.
  MileageAt? mileageAt(int runtimeSeconds) {
    if (_simulated || _odo.isEmpty) return null;
    final h = runtimeSeconds / 3600;
    const near = 0.02; // ~1 minute of key-on time
    OdoPoint? below, above;
    for (final p in _odo) {
      if ((p.hours - h).abs() <= near) return MileageAt(p.km, exact: true);
      if (p.hours <= h && (below == null || p.hours > below.hours)) below = p;
      if (p.hours >= h && (above == null || p.hours < above.hours)) above = p;
    }
    if (below == null || above == null) return null;
    final span = above.hours - below.hours;
    final f = span <= 0 ? 0.0 : (h - below.hours) / span;
    return MileageAt(below.km + (above.km - below.km) * f, exact: false);
  }

  /// The event the dash recorded for [e], if it saw it happen.
  FaultEvent? eventFor(FaultHistoryEntry e) {
    if (_simulated) return null;
    FaultEvent? best;
    var bestGap = double.infinity;
    for (final ev in _events) {
      if (ev.alarm != e.alarm || ev.code != e.code || ev.hours == null) {
        continue;
      }
      final gap = (ev.hours! * 3600 - e.runtimeSeconds).abs();
      // The bus's hours are coarse (0.01-0.1 h); allow ~10 minutes.
      if (gap <= 600 && gap < bestGap) {
        best = ev;
        bestGap = gap;
      }
    }
    return best;
  }

  static Set<String> _activeNow(BusModel bus) => {
        for (final c in bus.list(Keys.faultCodes)) 'f$c',
        for (final c in bus.list(Keys.alarmCodes)) 'a$c',
      };

  void _onBus() {
    final bus = _bus;
    if (bus == null) return;
    final link = bus.text(Keys.ctrlLink);
    final connected = link == 'connected';
    if (connected && _lastLink != 'connected') _scheduleRead();
    _lastLink = link;
    if (!connected) return;

    _logOdometer(bus);

    final now = _activeNow(bus);
    final fresh = now.difference(_active);
    _active = now;
    if (fresh.isNotEmpty) {
      for (final k in fresh) {
        _recordEvent(bus,
            alarm: k.startsWith('a'), code: int.parse(k.substring(1)));
      }
      _scheduleRead();
    }
  }

  void _scheduleRead() {
    _readSoon?.cancel();
    // Let the poller settle (and the controller write the record) first.
    _readSoon = Timer(const Duration(seconds: 2), () => unawaited(read()));
  }

  double? _live(BusModel bus, String key) =>
      bus.stale(key) ? null : bus.number(key);

  void _logOdometer(BusModel bus) {
    if (_simulated) return;
    final h = _live(bus, Keys.ctrlOperatingHours);
    final km = _live(bus, Keys.ctrlOdometerKm);
    if (h == null || km == null || h <= 0) return;
    final last = _odo.isEmpty ? null : _odo.last;
    if (last != null &&
        (h - last.hours).abs() < odoEveryHours &&
        (km - last.km).abs() < odoEveryKm) {
      return;
    }
    // Hours and km come from different slow blocks, so one may lag the
    // other by a poll: a point at the same hours replaces the last one.
    final same = last != null && (h - last.hours).abs() < 0.005;
    _odo = [
      if (same) ..._odo.take(_odo.length - 1) else ..._odo,
      OdoPoint(h, km)
    ];
    if (_odo.length > maxOdoPoints) {
      _odo = _odo.sublist(_odo.length - maxOdoPoints);
    }
    unawaited(_prefs?.setString(
        odoKey,
        jsonEncode([
          for (final p in _odo) [p.hours, p.km]
        ])));
  }

  void _recordEvent(BusModel bus, {required bool alarm, required int code}) {
    if (_simulated) return;
    final fix = bus.flag(Keys.gpsFix) ?? false;
    _events = [
      ..._events,
      FaultEvent(
        alarm: alarm,
        code: code,
        at: _now(),
        hours: _live(bus, Keys.ctrlOperatingHours),
        km: _live(bus, Keys.ctrlOdometerKm),
        mph: _live(bus, Keys.speedMph),
        packVolts: _live(bus, Keys.packVoltage),
        packAmps: _live(bus, Keys.packCurrent),
        lat: fix ? _live(bus, Keys.gpsLat) : null,
        lon: fix ? _live(bus, Keys.gpsLon) : null,
      ),
    ];
    if (_events.length > maxEvents) {
      _events = _events.sublist(_events.length - maxEvents);
    }
    unawaited(_prefs?.setString(
        eventsKey, jsonEncode([for (final e in _events) e.toJson()])));
    notifyListeners();
  }

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _backend = null;
    _readSoon?.cancel();
    _bus?.removeListener(_onBus);
    super.dispose();
  }
}
