import 'dart:math' as math;

import 'package:vehicle_bus/vehicle_bus.dart';

import 'detector.dart';
import 'model.dart';
import 'store.dart';

/// A trip is kept once the cart has gone this far (500 yd); a shorter key-on
/// (moving the cart in the garage, checking the dash) is discarded.
const double kTripKeepMeters = 457.2;

/// KSI at or above this is key on. The key switches pack voltage (the sim
/// reports pack − 0.2 V), so anything near zero is off; 10 V leaves room for
/// a 12 V keyed supply.
const double kKsiOnVolts = 10;

/// What the bus says about the key, from the best source that answers.
class KeyState {
  const KeyState(this.on, {this.sim = false, this.source, this.why = ''});

  /// True = on, false = seen off, null = nothing fresh says (link lost, or
  /// no source at all).
  final bool? on;

  /// The deciding signal came from a simulator.
  final bool sim;
  final String? source;

  /// Which rule decided (tests, the log).
  final String why;

  static const unknown = KeyState(null, why: 'no source');

  /// Best source first:
  /// 1. Plugged in or charging (fresh `battery.plugged` /
  ///    `battery.state`): off. The cart cannot drive on the charger, and a
  ///    controller that stays powered during a charge must not open a
  ///    trip.
  /// 2. The controller: `ctrl.link` connected with fresh data. KSI
  ///    (`ctrl.ksi_voltage`) decides when fresh (≥ [kKsiOnVolts] = on);
  ///    otherwise fresh controller data means on (a key-powered controller
  ///    only talks with the key on).
  /// 3. The head unit's ACC (`body.acc`), when the controller gives no
  ///    answer (link lost, or no controller).
  ///
  /// A lost controller link alone is not "off": it may be a USB blip, so
  /// the trip is held (see [TripDetector.resumeGap]).
  static KeyState of(BusRead read) {
    bool? fresh(String k) {
      final s = read(k);
      return s != null && s.isFresh ? s.asBool : null;
    }

    final state = read(Keys.batteryState);
    final charging =
        state != null && state.isFresh && state.value == 'charging';
    if ((fresh(Keys.batteryPlugged) ?? false) || charging) {
      final s = charging ? state : read(Keys.batteryPlugged)!;
      return KeyState(false,
          sim: s.quality == SignalQuality.sim, source: s.source, why: 'plug');
    }
    final link = read(Keys.ctrlLink);
    if (link != null && link.value == 'connected') {
      final ksi = read(Keys.ctrlKsiVoltage);
      final v = ksi != null && ksi.isFresh ? ksi.asDouble : null;
      if (v != null) {
        return KeyState(v >= kKsiOnVolts,
            sim: ksi!.quality == SignalQuality.sim,
            source: ksi.source,
            why: 'ksi');
      }
      for (final k in const [Keys.speedMph, Keys.motorRpm]) {
        final s = read(k);
        if (s != null && s.isFresh && s.value != null) {
          return KeyState(true,
              sim: s.quality == SignalQuality.sim,
              source: s.source,
              why: 'link');
        }
      }
    }
    final acc = read(Keys.bodyAcc);
    if (acc != null && acc.isFresh && acc.asBool != null) {
      return KeyState(acc.asBool,
          sim: acc.quality == SignalQuality.sim,
          source: acc.source,
          why: 'acc');
    }
    return unknown;
  }
}

/// Distance of one trip, the same way live (detector) and afterwards
/// (analyzer): the controller's odometer when it has reported, else GPS.
///
/// - **Odometer:** accepted steps of `ctrl.odometer_km` (0.1 km). A step
///   backwards or faster than [maxKmh] since the last one is not believed
///   (re-anchored, not counted), as the trip meter does.
/// - **GPS:** straight lines between fixes at least [gpsStepM] apart (so
///   jitter while parked never adds up); a jump faster than [maxGpsMps] is
///   dropped and re-anchored.
class TripDistance {
  TripDistance({
    this.maxKmh = 65,
    this.gpsStepM = 10,
    this.maxGpsMps = 30,
  });

  final double maxKmh;
  final double gpsStepM;
  final double maxGpsMps;

  double? _odo;
  DateTime? _odoAt;
  double _odoKm = 0;
  int _odoReadings = 0;

  double? _lat, _lon;
  DateTime? _posAt;
  double _gpsM = 0;
  int _fixes = 0;

  void odometer(double km, DateTime at) {
    _odoReadings++;
    final a = _odo, aAt = _odoAt;
    if (a == null || aAt == null) {
      _odo = km;
      _odoAt = at;
      return;
    }
    if (km == a) return;
    final step = km - a;
    final hours = at.difference(aAt).inMicroseconds / 3.6e9;
    if (step > 0 && step <= maxKmh * hours + 0.25) _odoKm += step;
    _odo = km;
    _odoAt = at;
  }

  void position(double lat, double lon, DateTime at) {
    _fixes++;
    final a = _lat, b = _lon, aAt = _posAt;
    if (a == null || b == null || aAt == null) {
      _lat = lat;
      _lon = lon;
      _posAt = at;
      return;
    }
    final d = haversineM(a, b, lat, lon);
    if (d < gpsStepM) return;
    final s = at.difference(aAt).inMilliseconds / 1000;
    if (s > 0 && d / s <= maxGpsMps) _gpsM += d;
    _lat = lat;
    _lon = lon;
    _posAt = at;
  }

  /// The odometer has reported during the trip.
  bool get hasOdometer => _odoReadings > 0;
  bool get hasGps => _fixes > 0;

  double get odometerM => _odoKm * 1000;
  double get gpsM => _gpsM;

  /// Metres by the best source; null when neither has reported.
  double? get meters => hasOdometer ? odometerM : (hasGps ? gpsM : null);

  /// [TripMetrics.distanceSource] code: 1 odometer, 2 GPS, 0 none.
  int get source => hasOdometer ? 1 : (hasGps ? 2 : 0);

  /// Feeds stored samples (odometer and lat/lon, oldest first); lat and
  /// lon are recorded separately, each held until its next sample.
  ///
  /// Each part of a session (a run, a clock era) counts on its own: what
  /// happened between parts is not known, so no step spans two.
  void addSamples(Map<String, List<SamplePoint>> samples) {
    for (final part in byPart(samples).values) {
      breakPath();
      for (final p in part[Keys.ctrlOdometerKm] ?? const <SamplePoint>[]) {
        if (p.value != null) odometer(p.value!, p.at);
      }
      for (final (at, lat, lon) in pairLatLon(part)) {
        position(lat, lon, at);
      }
    }
  }

  /// The next reading starts a new path: no distance from the last one.
  void breakPath() {
    _odo = null;
    _odoAt = null;
    _lat = null;
    _lon = null;
    _posAt = null;
  }
}

/// Lat/lon fixes from separately recorded `gps.lat` / `gps.lon` samples:
/// one per sample time, each value held until its next sample.
List<(DateTime, double, double)> pairLatLon(
    Map<String, List<SamplePoint>> samples) {
  final la = [
    for (final p in samples[Keys.gpsLat] ?? const <SamplePoint>[])
      if (p.value != null) p
  ];
  final lo = [
    for (final p in samples[Keys.gpsLon] ?? const <SamplePoint>[])
      if (p.value != null) p
  ];
  final times = <DateTime>{for (final p in la) p.at, for (final p in lo) p.at}
      .toList()
    ..sort();
  final out = <(DateTime, double, double)>[];
  var i = 0, j = 0;
  double? lat, lon;
  for (final t in times) {
    while (i < la.length && !la[i].at.isAfter(t)) {
      lat = la[i++].value;
    }
    while (j < lo.length && !lo[j].at.isAfter(t)) {
      lon = lo[j++].value;
    }
    if (lat != null && lon != null) out.add((t, lat, lon));
  }
  return out;
}

/// Great-circle distance in metres.
double haversineM(double lat1, double lon1, double lat2, double lon2) {
  const r = 6371008.8, rad = math.pi / 180;
  final dLat = (lat2 - lat1) * rad, dLon = (lon2 - lon1) * rad;
  final a = math.pow(math.sin(dLat / 2), 2) +
      math.cos(lat1 * rad) *
          math.cos(lat2 * rad) *
          math.pow(math.sin(dLon / 2), 2);
  return 2 * r * math.asin(math.min(1, math.sqrt(a)));
}

/// Detects trips: key on to key off (the golf-cart definition).
///
/// - **Opens** at key on ([KeyState.of]: controller KSI / link first, the
///   head unit's ACC as a fallback). Recorded from the start, but only
///   **kept** once the cart has gone [keepMeters] ([TripDistance]:
///   odometer, else GPS); a shorter one is deleted when it ends
///   ([SessionDiscarded]).
/// - **Ends** at key off, seen for [closeDebounce] (ended when first seen
///   off). Parked with the key on stays in the trip.
/// - **Blips:** while nothing says on or off (controller link lost, no
///   fresh data) the trip is held open; key on again within [resumeGap] of
///   the last fresh data continues it. After that it ends where it was last
///   seen ([EndReasons.lost]). A key-powered controller just goes quiet at
///   key off, so that is how most trips end; the end time is still the last
///   data, not the close.
/// - **App restart:** a trip left open in the store resumes when the key is
///   on and it was last seen within [resumeGap] (its distance so far is
///   rebuilt from the stored samples); otherwise it ends where it was last
///   seen. At start-up, open trips older than that are ended (or discarded
///   when short).
/// - **Sim:** trips decided by simulated signals are `sim` sessions, kept
///   apart from real ones (as charges are).
class TripDetector implements SessionDetector {
  TripDetector(
    this.store, {
    this.keepMeters = kTripKeepMeters,
    this.closeDebounce = const Duration(seconds: 5),
    this.resumeGap = const Duration(minutes: 2),
    this.saveEvery = const Duration(seconds: 30),
  });

  final LogStore store;

  /// Metres a trip must cover to be kept (the owner's setting; changeable
  /// while running, read when a trip ends or is checked).
  double keepMeters;
  final Duration closeDebounce;
  final Duration resumeGap;
  final Duration saveEvery;

  @override
  String get type => SessionTypes.trip;

  @override
  List<String> get signals => const [
        Keys.speedMph,
        Keys.batteryVoltage,
        Keys.batteryCurrent,
        Keys.powerKw,
        Keys.batterySocPct,
        Keys.ctrlMotorTempC,
        Keys.ctrlIgbtTempC,
        Keys.ctrlBoardTempC,
        Keys.ctrlOdometerKm,
        Keys.gpsLat,
        Keys.gpsLon,
        // What held the cart back ("Voltage sag", "Speed cap 25", ...), so
        // a trip shows when and how often.
        Keys.ctrlLimitReason,
      ];

  SessionRecord? _current;
  bool? _loadedSim;
  bool _check = false;
  bool _sawOff = false;
  DateTime? _offSince;
  DateTime? _savedAt;
  TripDistance _distance = TripDistance();
  bool _kept = false;

  // The last odometer / fix fed, so a held value is not fed twice.
  DateTime? _odoFed, _latFed, _lonFed;

  @override
  SessionRecord? get current => _current;

  /// Metres so far of the open trip (null when no distance source).
  double? get distanceM => _current == null ? null : _distance.meters;

  /// 1 odometer, 2 GPS, 0 none (the open trip).
  int get distanceSource => _distance.source;

  /// The open trip has gone [keepMeters].
  bool get kept => _current != null && _kept;

  @override
  List<SessionEvent> start(DateTime now) {
    final events = <SessionEvent>[];
    for (final sim in [false, true]) {
      final open = store.openSession(type, sim: sim);
      if (open == null || open.id == _current?.id) continue;
      if (now.difference(open.lastSeenAt) > resumeGap) {
        _end(open, open.lastSeenAt, EndReasons.lost, _stored(open), events);
      }
    }
    return events;
  }

  @override
  void persist() {
    final c = _current;
    if (c != null) store.updateSession(c);
  }

  @override
  List<SessionEvent> update(BusRead read, DateTime now) {
    final events = <SessionEvent>[];
    final key = KeyState.of(read);
    final on = key.on;
    if (on == null) {
      // Link lost or no source: hold the trip, end it once it can no longer
      // be a blip.
      final open = _current;
      if (open != null &&
          !_check &&
          now.difference(open.lastSeenAt) > resumeGap) {
        _close(open.lastSeenAt, EndReasons.lost, events);
      }
      return events;
    }
    if (_loadedSim != key.sim) _load(key.sim, events);

    var open = _current;
    if (open != null && _check) {
      if (on && now.difference(open.lastSeenAt) <= resumeGap) {
        _check = false;
        _distance = _stored(open);
        _kept = (_distance.meters ?? 0) >= keepMeters;
        events.add(SessionResumed(open));
      } else {
        // Still unchecked here, so _close rebuilds the distance from the
        // stored samples (it clears _check); the in-memory distance is
        // empty after a restart and would discard a kept trip.
        _close(open.lastSeenAt, EndReasons.lost, events);
        open = null;
      }
    }

    if (open == null) {
      if (!on) {
        _sawOff = true;
        return events;
      }
      // The dash's own SOC (never a device's: the controller's BDI sits at
      // 87.5 for good on the owner's cart, 2026-11-06).
      final soc = read(Keys.batterySocPct);
      _current = store.insertSession(SessionRecord(
        type: type,
        sim: key.sim,
        source: key.source,
        startedAt: now,
        startKnown: _sawOff,
        lastSeenAt: now,
        startSoc: soc != null && soc.isFresh ? soc.asDouble : null,
      ));
      _distance = TripDistance();
      _kept = false;
      _odoFed = _latFed = _lonFed = null;
      _feed(read);
      _savedAt = now;
      _offSince = null;
      events.add(SessionOpened(_current!));
      return events;
    }

    if (!on) {
      _offSince ??= now;
      if (now.difference(_offSince!) >= closeDebounce) {
        _close(_offSince!, EndReasons.keyOff, events);
        _sawOff = true;
      }
      return events;
    }
    _offSince = null;
    _feed(read);
    final next = open.copyWith(lastSeenAt: now);
    _current = next;
    final keptNow = (_distance.meters ?? 0) >= keepMeters;
    final saved = _savedAt;
    if (keptNow != _kept ||
        saved == null ||
        now.difference(saved) >= saveEvery) {
      _kept = keptNow;
      store.updateSession(next);
      _savedAt = now;
      events.add(SessionUpdated(next));
    }
    return events;
  }

  /// Fresh odometer and GPS readings into the distance (each measurement
  /// once).
  void _feed(BusRead read) {
    final odo = read(Keys.ctrlOdometerKm);
    final km = odo != null && odo.isFresh ? odo.asDouble : null;
    if (km != null && odo!.timestamp != _odoFed) {
      _odoFed = odo.timestamp;
      _distance.odometer(km, odo.timestamp);
    }
    final fix = read(Keys.gpsFix);
    final lat = read(Keys.gpsLat), lon = read(Keys.gpsLon);
    if (fix?.asBool == false ||
        lat == null ||
        lon == null ||
        !lat.isFresh ||
        !lon.isFresh) {
      return;
    }
    final a = lat.asDouble, b = lon.asDouble;
    if (a == null || b == null) return;
    if (lat.timestamp == _latFed && lon.timestamp == _lonFed) return;
    _latFed = lat.timestamp;
    _lonFed = lon.timestamp;
    final at =
        lat.timestamp.isAfter(lon.timestamp) ? lat.timestamp : lon.timestamp;
    _distance.position(a, b, at);
  }

  /// The distance of [s] from its stored samples.
  TripDistance _stored(SessionRecord s) => TripDistance()
    ..addSamples(store.sessionSamples(
        s, const [Keys.ctrlOdometerKm, Keys.gpsLat, Keys.gpsLon]).byKey);

  void _load(bool sim, List<SessionEvent> events) {
    final other = _current;
    if (other != null) _close(other.lastSeenAt, EndReasons.lost, events);
    _loadedSim = sim;
    _sawOff = false;
    _current = store.openSession(type, sim: sim);
    _check = _current != null;
  }

  void _close(DateTime end, String reason, List<SessionEvent> events) {
    final open = _current!;
    // A trip resumed from the store but never checked: rebuild its distance.
    final d = _check ? _stored(open) : _distance;
    _end(open, end, reason, d, events);
    _current = null;
    _offSince = null;
    _check = false;
    _kept = false;
  }

  /// Closes [open] at [end], or deletes it when it is shorter than
  /// [keepMeters].
  void _end(SessionRecord open, DateTime end, String reason, TripDistance d,
      List<SessionEvent> events) {
    final at = end.isBefore(open.startedAt) ? open.startedAt : end;
    final closed = open.copyWith(endedAt: at, endReason: reason);
    if ((d.meters ?? 0) < keepMeters) {
      store.deleteSession(open.id!);
      events.add(SessionDiscarded(closed));
      return;
    }
    store.updateSession(closed);
    events.add(SessionClosed(closed));
  }
}
