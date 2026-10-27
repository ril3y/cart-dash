// Pure Dart (no Flutter): the trip accounting, testable on its own.
import 'dart:math' as math;

const double _kmPerMile = 1.609344;

/// One look at the bus, for [TripMeter.add]. Every value is null when it is
/// missing or stale: a stale value is never integrated.
class TripSample {
  const TripSample({
    required this.at,
    this.speedMph,
    this.odometerKm,
    this.packVolts,
    this.packAmps,
    this.socPct,
    this.charging,
    this.pluggedIn,
  });

  final DateTime at;

  /// `drive.speed_mph` (reverse is negative; the magnitude counts).
  final double? speedMph;

  /// `ctrl.odometer_km` (the controller's TotalMeater, 0.1 km steps).
  final double? odometerKm;

  /// `pack.voltage`.
  final double? packVolts;

  /// `pack.current` as shown (after `CartProfile.packSign`): draw positive,
  /// regen negative.
  final double? packAmps;

  /// The dash's one SOC (`BusModel.displaySoc`): the charger's estimate
  /// while charging or plugged in, the controller's otherwise.
  final double? socPct;

  /// `charger.charging` / `charger.ac_present`; null = unknown (no charger
  /// link, or stale). Only a fresh true stops the integration: after an
  /// unplug the charger's BLE goes quiet and its last values go stale.
  final bool? charging;
  final bool? pluggedIn;
}

/// Pack and range numbers from the cart profile (`battery` in
/// `cart_profile.json`), plus the meter's rules.
class TripConfig {
  const TripConfig({
    required this.usableWh,
    required this.defaultWhPerMile,
    this.rangeWindowMiles = 10,
    this.maxGap = const Duration(seconds: 2),
    this.keyOffReset = const Duration(minutes: 30),
    this.fullSocPct = 95,
    this.socJumpPct = 15,
    this.minAmps = -500,
    this.maxAmps = 700,
    this.maxKmh = 65,
  });

  /// Energy between 100 % and 0 % on the dash's SOC.
  final double usableWh;

  /// Range basis until [TripMeter.learnedMiles] reaches 1 mile.
  final double defaultWhPerMile;

  /// The recent Wh/mi is an average over about this many miles.
  final double rangeWindowMiles;

  /// Samples further apart than this are not integrated across.
  final Duration maxGap;

  /// No controller data for longer than this (key off) ends "This drive".
  final Duration keyOffReset;

  /// A charge counts as completed when it reached this SOC.
  final double fullSocPct;

  /// After a key-off gap, an SOC this much higher (and >= [fullSocPct])
  /// means the cart was charged while the dash was off.
  final double socJumpPct;

  /// The controller's DCCurrent plausibility range (excar_driver).
  final double minAmps, maxAmps;

  /// Odometer steps faster than this are not believed.
  final double maxKmh;
}

/// Running sums (lifetime of the meter). A trip is the difference between
/// [TripMeter.total] now and its baseline snapshot.
class TripTotals {
  TripTotals({
    this.km = 0,
    this.ahOut = 0,
    this.ahIn = 0,
    this.whOut = 0,
    this.whIn = 0,
    this.movingSeconds = 0,
  });

  double km, ahOut, ahIn, whOut, whIn, movingSeconds;

  TripTotals copy() => TripTotals(
      km: km,
      ahOut: ahOut,
      ahIn: ahIn,
      whOut: whOut,
      whIn: whIn,
      movingSeconds: movingSeconds);

  Map<String, Object?> toJson() => {
        'km': km,
        'ahOut': ahOut,
        'ahIn': ahIn,
        'whOut': whOut,
        'whIn': whIn,
        'movingSeconds': movingSeconds,
      };

  factory TripTotals.fromJson(Map<String, Object?> j) {
    double d(String k) => (j[k] as num?)?.toDouble() ?? 0;
    return TripTotals(
        km: d('km'),
        ahOut: d('ahOut'),
        ahIn: d('ahIn'),
        whOut: d('whOut'),
        whIn: d('whIn'),
        movingSeconds: d('movingSeconds'));
  }
}

/// One trip as shown: totals since [startedAt], and what follows from them.
class Trip {
  Trip({required this.startedAt, required TripTotals now, TripTotals? base})
      : _b = base ?? TripTotals(),
        _n = now;

  final DateTime startedAt;
  final TripTotals _b, _n;

  /// Miles; never below zero (an odometer step can correct the speed
  /// estimate by a few metres right after a reset).
  double get miles => math.max(0, (_n.km - _b.km) / _kmPerMile);
  double get ahOut => _n.ahOut - _b.ahOut;
  double get ahIn => _n.ahIn - _b.ahIn;
  double get whOut => _n.whOut - _b.whOut;
  double get whIn => _n.whIn - _b.whIn;
  double get whNet => whOut - whIn;
  double get ahNet => ahOut - ahIn;
  Duration get movingTime =>
      Duration(seconds: (_n.movingSeconds - _b.movingSeconds).round());

  /// Per mile (net of regen); null under 0.1 mi, where it means nothing.
  double? get whPerMile => miles < 0.1 ? null : whNet / miles;
  double? get ahPerMile => miles < 0.1 ? null : ahNet / miles;

  /// Share of the energy drawn that regen put back, in %.
  double? get regenPct => whOut < 1 ? null : whIn / whOut * 100;

  /// Average speed while moving; null under a minute of moving.
  double? get avgMph {
    final s = _n.movingSeconds - _b.movingSeconds;
    return s < 60 ? null : miles / (s / 3600);
  }

  Map<String, Object?> toJson() =>
      {'startedAt': startedAt.toIso8601String(), 'base': _b.toJson()};
}

/// Trip accounting from bus samples: distance, energy out and energy back
/// from regen (Ah and Wh separately), for "This drive" and "Since charge",
/// plus a recent Wh/mi for the range estimate. Display only.
///
/// **Distance.** The controller's odometer is preferred: it is what the cart
/// itself counts (so trip miles agree with the ODO on the stage), and it
/// keeps counting through dropped samples, where integrating speed loses
/// distance (gaps are not integrated) and inherits any speed-calibration
/// error. But it moves in 0.1 km steps and is read once a second, so speed
/// is integrated between steps; each odometer step replaces the speed
/// estimate since the previous step with the step itself. If the odometer
/// is missing, stale or stuck, the speed estimate simply keeps running (the
/// fallback); a step that is backwards or faster than [TripConfig.maxKmh]
/// since the last one is not believed (the speed estimate stands and the
/// odometer is re-anchored).
///
/// **Energy.** V x A x dt per sample (zero-order hold, the newest value over
/// the time since the previous sample), split by the sign of the current:
/// draw counts as out, regen as in. Not integrated: stale or missing values,
/// gaps longer than [TripConfig.maxGap], currents outside the controller's
/// plausibility range, and anything while the charger reports charging or
/// AC present (charging energy is not trip energy).
///
/// **Resets.** "This drive" starts over after [TripConfig.keyOffReset]
/// without controller data (key off), on [resetDrive], and when a charge
/// completes. "Since charge" starts over when a charge completes: the
/// charger reported charging and then not charging, having reached
/// [TripConfig.fullSocPct]; or, when the dash was off during the charge,
/// the first SOC after a key-off gap is >= [TripConfig.fullSocPct] and at
/// least [TripConfig.socJumpPct] above the last SOC before it. (The bus has
/// no "charge complete" phase: `charger.phase` is -1 idle or the stage
/// index.) Partial charges do not reset anything.
class TripMeter {
  TripMeter(this.config, {DateTime? startedAt}) {
    final t = startedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
    _drive = Trip(startedAt: t, now: total, base: total.copy());
    _charge = Trip(startedAt: t, now: total, base: total.copy());
  }

  final TripConfig config;
  final TripTotals total = TripTotals();
  late Trip _drive, _charge;

  DateTime? _lastAt, _lastDataAt;
  double? _odoKm;
  DateTime? _odoAt;

  /// Speed-estimated km since the last odometer step.
  double _sinceStepKm = 0;
  bool _charging = false;
  double _chargeSocMax = 0;
  double? _lastSoc;
  bool _checkSocJump = false;

  // Recent Wh/mi: a plain average over the first window, then an
  // exponential one (by distance), updated every 0.1 mi.
  double? _whPerMile;
  double _learnedMiles = 0;
  double _pendingWh = 0, _pendingKm = 0;
  int _resets = 0;
  bool _chargeSeen = false;

  /// True once a completed charge has restarted "Since charge" (false on a
  /// fresh meter, whose since-charge start is only the first run).
  bool get chargeSeen => _chargeSeen;

  Trip get drive => _drive;
  Trip get sinceCharge => _charge;

  /// Bumped on every reset (manual, key-off or charge), so the owner can
  /// save at once.
  int get resets => _resets;

  /// Miles that went into [recentWhPerMile] (persisted; never reset).
  double get learnedMiles => _learnedMiles;

  /// Net Wh per mile over about the last [TripConfig.rangeWindowMiles];
  /// null until a mile has been driven.
  double? get recentWhPerMile => _learnedMiles >= 1 ? _whPerMile : null;

  /// What the range estimate divides by.
  double get rangeWhPerMile => recentWhPerMile ?? config.defaultWhPerMile;

  /// Miles left: SOC x usable pack energy / recent Wh/mi. Null when the
  /// SOC is unknown or stale, or the profile gives no usable energy.
  double? rangeMiles(double? socPct) {
    final w = rangeWhPerMile;
    if (socPct == null || config.usableWh <= 0 || w <= 1) return null;
    return socPct.clamp(0, 100) / 100 * config.usableWh / w;
  }

  /// Starts "This drive" over (the pane's Reset).
  void resetDrive(DateTime at) {
    _drive = Trip(startedAt: at, now: total, base: total.copy());
    _resets++;
  }

  void _chargeCompleted(DateTime at) {
    _chargeSeen = true;
    _charge = Trip(startedAt: at, now: total, base: total.copy());
    resetDrive(at);
  }

  void add(TripSample s) {
    final c = config;
    final prev = _lastAt;
    _lastAt = s.at;
    final dt = prev == null ? 0.0 : s.at.difference(prev).inMicroseconds / 1e6;
    final gapOk = dt > 0 && dt <= c.maxGap.inMicroseconds / 1e6;

    // Key off: no controller data for keyOffReset.
    final data =
        s.speedMph != null || s.packAmps != null || s.odometerKm != null;
    if (data) {
      final last = _lastDataAt;
      if (last != null && s.at.difference(last) > c.keyOffReset) {
        resetDrive(s.at);
        _checkSocJump = true;
      }
      _lastDataAt = s.at;
    }

    // Charges.
    final soc = s.socPct;
    if (s.charging ?? false) {
      _charging = true;
      _chargeSocMax = math.max(_chargeSocMax, soc ?? 0);
    } else if (s.charging == false && _charging) {
      _charging = false;
      if (math.max(_chargeSocMax, soc ?? 0) >= c.fullSocPct) {
        _chargeCompleted(s.at);
      }
      _chargeSocMax = 0;
    }
    final excluded = (s.charging ?? false) || (s.pluggedIn ?? false);
    if (soc != null && !excluded) {
      final before = _lastSoc;
      if (_checkSocJump) {
        _checkSocJump = false;
        if (before != null &&
            soc >= c.fullSocPct &&
            soc - before >= c.socJumpPct) {
          _chargeCompleted(s.at);
        }
      }
      _lastSoc = soc;
    }

    if (!gapOk || excluded) {
      _sinceStepKm = 0;
      _odoKm = null;
    }
    if (excluded) return;
    final kmBefore = total.km;

    // Distance: speed between odometer steps ...
    final mph = s.speedMph;
    if (gapOk && mph != null) {
      final km = mph.abs() * _kmPerMile * dt / 3600;
      total.km += km;
      _sinceStepKm += km;
      if (mph.abs() >= 1.0) total.movingSeconds += dt;
    }
    // ... and each odometer step in place of the speed estimate.
    final odo = s.odometerKm;
    if (odo != null) {
      final anchor = _odoKm, anchorAt = _odoAt;
      if (anchor == null || anchorAt == null) {
        _odoKm = odo;
        _odoAt = s.at;
        _sinceStepKm = 0;
      } else if (odo != anchor) {
        final step = odo - anchor;
        final hours = s.at.difference(anchorAt).inMicroseconds / 3.6e9;
        if (step > 0 && step <= c.maxKmh * hours + 0.25) {
          total.km += step - _sinceStepKm;
        }
        _sinceStepKm = 0;
        _odoKm = odo;
        _odoAt = s.at;
      }
    }

    // Energy.
    final v = s.packVolts, a = s.packAmps;
    var wh = 0.0;
    if (gapOk &&
        v != null &&
        a != null &&
        v > 0 &&
        v < 100 &&
        a >= c.minAmps &&
        a <= c.maxAmps) {
      final ah = a * dt / 3600;
      wh = v * ah;
      if (a >= 0) {
        total.ahOut += ah;
        total.whOut += wh;
      } else {
        total.ahIn -= ah;
        total.whIn -= wh;
      }
    }

    // Recent Wh/mi, every 0.1 mi.
    _pendingWh += wh;
    _pendingKm += total.km - kmBefore;
    if (_pendingKm >= 0.1 * _kmPerMile) {
      final mi = _pendingKm / _kmPerMile;
      _learnedMiles += mi;
      final w = math.min(1.0, mi / math.min(_learnedMiles, c.rangeWindowMiles));
      final x = _pendingWh / mi;
      final old = _whPerMile;
      _whPerMile = old == null ? x : old + (x - old) * w;
      _pendingWh = 0;
      _pendingKm = 0;
    }
  }

  static const int version = 1;

  Map<String, Object?> toJson() => {
        'v': version,
        'total': total.toJson(),
        'drive': _drive.toJson(),
        'sinceCharge': _charge.toJson(),
        if (_lastDataAt != null) 'lastDataAt': _lastDataAt!.toIso8601String(),
        if (_lastSoc != null) 'lastSoc': _lastSoc,
        'charging': _charging,
        'chargeSocMax': _chargeSocMax,
        if (_whPerMile != null) 'whPerMile': _whPerMile,
        'learnedMiles': _learnedMiles,
        'chargeSeen': _chargeSeen,
      };

  /// Restores a saved meter. The odometer anchor and the last sample time
  /// are not restored: the first samples after a restart re-anchor.
  factory TripMeter.fromJson(TripConfig config, Map<String, Object?> j) {
    final m = TripMeter(config);
    final t = TripTotals.fromJson((j['total'] as Map).cast());
    m.total
      ..km = t.km
      ..ahOut = t.ahOut
      ..ahIn = t.ahIn
      ..whOut = t.whOut
      ..whIn = t.whIn
      ..movingSeconds = t.movingSeconds;
    Trip trip(Object? raw) {
      final r = (raw as Map).cast<String, Object?>();
      return Trip(
          startedAt: DateTime.parse(r['startedAt'] as String),
          now: m.total,
          base: TripTotals.fromJson((r['base'] as Map).cast()));
    }

    m._drive = trip(j['drive']);
    m._charge = trip(j['sinceCharge']);
    final last = j['lastDataAt'] as String?;
    m._lastDataAt = last == null ? null : DateTime.parse(last);
    m._lastSoc = (j['lastSoc'] as num?)?.toDouble();
    m._charging = j['charging'] as bool? ?? false;
    m._chargeSocMax = (j['chargeSocMax'] as num?)?.toDouble() ?? 0;
    m._whPerMile = (j['whPerMile'] as num?)?.toDouble();
    m._learnedMiles = (j['learnedMiles'] as num?)?.toDouble() ?? 0;
    m._chargeSeen = j['chargeSeen'] as bool? ?? false;
    return m;
  }
}
