import 'dart:async';
import 'dart:io';

import 'package:cart_core/cart_core.dart' show Keys, Signal, SignalQuality;
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../bus_model.dart';
import '../media/album_art.dart' show NetworkCheck, unmeteredOnline;
import 'tide_api.dart';
import 'tide_model.dart';
import 'tide_store.dart';

/// Where the sync stands, for the pane's footer and empty states.
enum TideSync {
  /// Nothing to do: the cache is fine (or there is no station yet).
  ok,

  /// Downloading the station list or predictions.
  syncing,

  /// Something is needed but the network is offline or metered (the
  /// phone hotspot): it waits for Wi-Fi.
  waitingForNetwork,

  /// The last try failed ([TideService.error] says why).
  failed,
}

/// Tides for the dash: the cached table, the station (the owner's choice,
/// or the nearest to the cart's GPS fix), and the sync. Built once and
/// shared by the Tides pane and its Home widgets ([shared]); it notifies
/// once a minute while anything is listening (the "now" moves), and when
/// data or the sync state change.
///
/// Sync policy (docs/specs/2026-10-26-tides-app.md): only on an online,
/// unmetered network ([unmeteredOnline], as album art); [kFetchBack] to
/// [kFetchAhead] of highs and lows; refreshed when under
/// [kRefreshWhenAheadBelow] is left or after [kMaxTableAge]; retried
/// after [kRetryUrgent] / [kRetryRelaxed]. Everything else works offline
/// from the cache.
///
/// The fix is read from `gps.*` on the bus. Simulated fixes are ignored
/// (the simulator drives a made-up loop; a tide station picked for it
/// would be wrong) unless [acceptSimulatedFix].
class TideService extends ChangeNotifier {
  TideService({
    required this.store,
    required this.api,
    NetworkCheck? network,
    DateTime Function()? now,
    this.acceptSimulatedFix = false,
    this.chunkPause = const Duration(seconds: 1),
  })  : _network = network ?? unmeteredOnline,
        _now = now ?? DateTime.now {
    _ready = _load();
  }

  /// The app's one service: predictions under app support `tides/`,
  /// NOAA over `http`. Tests set their own.
  static TideService get shared => _shared ??= TideService.onDisk();
  static TideService? _shared;

  /// Predictions under app support `tides/`, NOAA over `http`; [now] is
  /// the real time (the app passes `ClockCheck.now`).
  factory TideService.onDisk({DateTime Function()? now}) => TideService(
        store: DiskTideStore(getApplicationSupportDirectory()
            .then((d) => Directory('${d.path}/tides'))),
        api: NoaaTideApi(),
        now: now,
      );

  /// Sets the app's one service (main, before the first use; tests).
  static set shared(TideService? s) => _shared = s;

  final TideStore store;
  final TideApi api;
  final NetworkCheck _network;
  final DateTime Function() _now;
  final bool acceptSimulatedFix;

  /// Between chunked requests (NOAA asks callers to space them out).
  final Duration chunkPause;

  late final Future<void> _ready;
  bool _loaded = false;
  bool _disposed = false;

  TideTable? _table;
  StationList? _list;
  TidePrefs _prefs = const TidePrefs();
  TideStation? _auto;
  ({double lat, double lon})? _fix;
  TideSync _sync = TideSync.ok;
  String? _error;
  DateTime? _lastTry;
  bool _busy = false;
  bool _wantList = false;
  Timer? _tick;

  DateTime now() => _now();

  /// The real time moved (a clock correction): redraw.
  void clockChanged() => _notify();

  /// Completes when the cache has been read.
  Future<void> get ready => _ready;
  bool get loaded => _loaded;

  /// The cached predictions (possibly for the previous station while the
  /// new one waits for Wi-Fi).
  TideTable? get table => _table;

  /// The station list, once downloaded.
  StationList? get stationList => _list;

  /// The owner picked [station] (else it is the nearest).
  bool get manual => _prefs.stationId != null;

  /// The station Tides should show: the owner's choice, else the nearest to
  /// the fix (else, before any fix, the cached one).
  TideStation? get station {
    final id = _prefs.stationId;
    if (id != null) {
      return _list?.byId(id) ??
          (_table?.station.id == id ? _table!.station : null);
    }
    return _auto ?? _table?.station;
  }

  /// A fresh fix arrived this session.
  bool get hasFix => _fix != null;

  /// The fix, or the last one saved (rounded to about a kilometre).
  ({double lat, double lon})? get position {
    final f = _fix;
    if (f != null) return f;
    final lat = _prefs.lastLat, lon = _prefs.lastLon;
    return lat == null || lon == null ? null : (lat: lat, lon: lon);
  }

  /// From [position] to [s] (default: the station shown), km.
  double? distanceKm([TideStation? s]) {
    final st = s ?? _table?.station ?? station;
    final p = position;
    return st == null || p == null ? null : st.distanceKm(p.lat, p.lon);
  }

  TideSync get sync => _sync;
  String? get error => _error;

  /// The tide now; null without a table covering now.
  TideNow? get current => _table?.now(now());

  /// [TideNow.toContext] for now (empty without data).
  Map<String, Object?> get context => current?.toContext() ?? const {};

  /// Stations near [position] (or near the station shown), nearest first.
  List<(TideStation, double)> nearby({int n = 25}) {
    final list = _list?.stations;
    if (list == null) return const [];
    final p = position ??
        switch (station) {
          final s? => (lat: s.lat, lon: s.lon),
          null => null,
        };
    if (p == null) return const [];
    return nearestStations(list, p.lat, p.lon, n: n);
  }

  Future<void> _load() async {
    try {
      _table = await store.readTable();
      _list = await store.readStations();
      _prefs = await store.readPrefs();
    } on Object catch (e) {
      debugPrint('tides: cache unreadable ($e)');
    }
    _loaded = true;
    _repick();
    _notify();
    unawaited(_maybeSync());
  }

  // -- GPS ----------------------------------------------------------------

  BusModel? _bus;
  Signal? _seenLat, _seenLon;

  /// Reads the fix from [bus] (idempotent; a new bus after a source switch
  /// replaces the old). Called from widgets' didChangeDependencies, so the
  /// first read waits for a microtask (never notifying mid-build).
  void follow(BusModel bus) {
    if (identical(bus, _bus)) return;
    _bus?.removeListener(_onBus);
    _bus = bus..addListener(_onBus);
    scheduleMicrotask(_onBus);
  }

  void _onBus() {
    final bus = _bus;
    if (bus == null || _disposed) return;
    final lat = bus[Keys.gpsLat], lon = bus[Keys.gpsLon];
    if (lat == null || lon == null) return;
    if (identical(lat, _seenLat) && identical(lon, _seenLon)) return;
    _seenLat = lat;
    _seenLon = lon;
    if (lat.isStale || lon.isStale || bus.flag(Keys.gpsFix) != true) return;
    if (!acceptSimulatedFix &&
        (lat.quality == SignalQuality.sim ||
            lat.quality == SignalQuality.replay)) {
      return;
    }
    final a = lat.asDouble, b = lon.asDouble;
    if (a == null || b == null) return;
    noteFix(a, b);
  }

  /// A fresh fix. Acted on only when it moved a kilometre or more, so
  /// driving around never costs more than a distance check.
  void noteFix(double lat, double lon) {
    final f = _fix;
    if (f != null && greatCircleKm(f.lat, f.lon, lat, lon) < 1) return;
    _fix = (lat: lat, lon: lon);
    final rLat = (lat * 100).round() / 100, rLon = (lon * 100).round() / 100;
    if (rLat != _prefs.lastLat || rLon != _prefs.lastLon) {
      _prefs =
          TidePrefs(stationId: _prefs.stationId, lastLat: rLat, lastLon: rLon);
      unawaited(store.writePrefs(_prefs));
    }
    _repick();
    _notify();
    unawaited(_maybeSync());
  }

  void _repick() {
    if (manual) return;
    final p = position, list = _list;
    if (p == null || list == null) return;
    _auto = pickStation(list.stations, p.lat, p.lon,
        current: _auto ?? _table?.station);
  }

  // -- Owner choices ------------------------------------------------------

  /// Uses [s] from now on; null goes back to the nearest station.
  Future<void> choose(TideStation? s) async {
    _prefs = TidePrefs(
        stationId: s?.id, lastLat: _prefs.lastLat, lastLon: _prefs.lastLon);
    await store.writePrefs(_prefs);
    _repick();
    _notify();
    await _maybeSync(force: true);
  }

  /// The station chooser is open: fetch the list if it is missing.
  Future<void> wantStations() async {
    if (_list != null) return;
    _wantList = true;
    await _maybeSync(force: true);
  }

  /// "Try again" / pull now (still only on an unmetered network).
  Future<void> syncNow() => _maybeSync(force: true);

  // -- Sync ---------------------------------------------------------------

  bool get _needList {
    final list = _list;
    if (list == null) return _wantList || (!manual && position != null);
    return now().difference(list.fetchedAt) > kMaxStationListAge;
  }

  Future<void> _maybeSync({bool force = false}) async {
    if (!_loaded || _busy || _disposed) return;
    final t = now();
    final needList = _needList;
    final reason = tideSyncReason(_table, station?.id, t);
    if (!needList && reason == null) {
      if (_sync != TideSync.ok) {
        _sync = TideSync.ok;
        _notify();
      }
      return;
    }
    final urgent = reason == TideSyncReason.missing || _list == null;
    if (!force &&
        !tideMayTry(urgent ? TideSyncReason.missing : TideSyncReason.runningLow,
            _lastTry, t)) {
      return;
    }
    _busy = true;
    _lastTry = t;
    try {
      if (!await _network()) {
        _sync = TideSync.waitingForNetwork;
        return;
      }
      _sync = TideSync.syncing;
      _notify();
      if (needList) {
        final all = await api.stations();
        if (all.isEmpty) throw const TideDataException('no stations');
        _list = StationList(all, t);
        _wantList = false;
        await store.writeStations(_list!);
        _repick();
      }
      final s = station;
      if (s != null && tideSyncReason(_table, s.id, t) != null) {
        final spans = tideFetchSpans(t);
        final got = <DateTime, TideExtreme>{};
        for (var i = 0; i < spans.length; i++) {
          if (i > 0 && chunkPause > Duration.zero) {
            await Future<void>.delayed(chunkPause);
          }
          final chunk = await api.hiLo(s.id, spans[i].$1, spans[i].$2);
          // Every chunk must have predictions: a hole would leave days
          // with no tide while the table looks fresh. Keep the old table.
          if (chunk.isEmpty) {
            throw TideDataException(
                'NOAA sent no predictions for ${_ymd(spans[i].$1)} to '
                '${_ymd(spans[i].$2)}');
          }
          for (final e in chunk) {
            got[e.at] = e;
          }
        }
        if (got.length < 2) {
          throw TideDataException('no predictions for ${s.displayName}');
        }
        final fresh = TideTable(
          station: s,
          extremes: got.values.toList(),
          from: spans.first.$1,
          to: spans.last.$2.add(const Duration(days: 1)),
          fetchedAt: t,
        );
        // A truncated download never replaces a working table.
        final problem = tideTableProblem(fresh, t);
        if (problem != null) {
          throw TideDataException('NOAA sent incomplete data: $problem');
        }
        _table = fresh;
        await store.writeTable(fresh);
      }
      _sync = TideSync.ok;
      _error = null;
    } on Object catch (e) {
      debugPrint('tides: sync failed ($e)');
      _sync = TideSync.failed;
      _error = switch (e) {
        TideDataException(:final message) => message,
        TimeoutException() => 'NOAA did not answer',
        SocketException() || http.ClientException() => 'No connection',
        HttpException(:final message) => message,
        _ => '$e',
      };
    } finally {
      _busy = false;
      _notify();
    }
  }

  // -- Listening ----------------------------------------------------------

  /// Ticks once a minute while something listens (the "now" moves; a due
  /// refresh is tried).
  @override
  void addListener(VoidCallback listener) {
    final first = !hasListeners;
    super.addListener(listener);
    if (first && !_disposed) {
      _tick ??= Timer.periodic(const Duration(minutes: 1), (_) {
        _notify();
        unawaited(_maybeSync());
      });
      unawaited(_maybeSync());
    }
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (!hasListeners) {
      _tick?.cancel();
      _tick = null;
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _tick?.cancel();
    _bus?.removeListener(_onBus);
    if (identical(_shared, this)) _shared = null;
    super.dispose();
  }
}

String _ymd(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';
