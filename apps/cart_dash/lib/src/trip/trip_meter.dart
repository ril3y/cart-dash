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
    this.chargeCompletedAt,
  });

  final DateTime at;

  /// `drive.speed_mph` (reverse is negative; the magnitude counts).
  final double? speedMph;

  /// `ctrl.odometer_km` (the controller's TotalMeater, 0.1 km steps).
  final double? odometerKm;

  /// `pack.voltage`.
  final double? packVolts;

  /// The pack current as shown (sign already applied by cart_core): draw positive,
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

  /// When the latest charge ended `complete` (`battery.charge_outcome`,
  /// from the device that ran it); null when the latest charge did not, or
  /// none was seen.
  final DateTime? chargeCompletedAt;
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
    this.meteredKm = 0,
    this.meteredWh = 0,
    this.unknownKm = 0,
  });

  double km, ahOut, ahIn, whOut, whIn, movingSeconds;

  /// Distance over which energy was measured too (speed and pack volts and
  /// amps all fresh), and the net Wh over that same distance: Wh/mi comes
  /// from these two only, so a stretch without pack data neither adds free
  /// miles nor uncounted energy.
  double meteredKm, meteredWh;

  /// Distance from before metered distance was kept (a meter saved by an
  /// older build): whether its energy was measured is unknown, so it is in
  /// neither the metered nor the unmetered share.
  double unknownKm;

  TripTotals copy() => TripTotals(
      km: km,
      ahOut: ahOut,
      ahIn: ahIn,
      whOut: whOut,
      whIn: whIn,
      movingSeconds: movingSeconds,
      meteredKm: meteredKm,
      meteredWh: meteredWh,
      unknownKm: unknownKm);

  Map<String, Object?> toJson() => {
        'km': km,
        'ahOut': ahOut,
        'ahIn': ahIn,
        'whOut': whOut,
        'whIn': whIn,
        'movingSeconds': movingSeconds,
        'meteredKm': meteredKm,
        'meteredWh': meteredWh,
        'unknownKm': unknownKm,
      };

  /// Saved before metered distance was kept ([legacy]): all its distance
  /// is of unknown coverage, none of it metered.
  static bool legacy(Map<String, Object?> j) => !j.containsKey('meteredKm');

  factory TripTotals.fromJson(Map<String, Object?> j) {
    double d(String k) => (j[k] as num?)?.toDouble() ?? 0;
    return TripTotals(
        km: d('km'),
        ahOut: d('ahOut'),
        ahIn: d('ahIn'),
        whOut: d('whOut'),
        whIn: d('whIn'),
        movingSeconds: d('movingSeconds'),
        meteredKm: d('meteredKm'),
        meteredWh: d('meteredWh'),
        unknownKm: legacy(j) ? d('km') : d('unknownKm'));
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

  /// Miles over which energy was measured as well.
  double get meteredMiles =>
      math.max(0, (_n.meteredKm - _b.meteredKm) / _kmPerMile);

  /// Miles from before metered distance was kept (coverage unknown).
  double get unknownMiles =>
      math.max(0, (_n.unknownKm - _b.unknownKm) / _kmPerMile);

  /// Share of the distance with energy measured (0..1), over the miles
  /// whose coverage is known; null under 0.1 such miles. Below 1, the
  /// energy totals miss the unmeasured stretches.
  double? get energyCoverage {
    final known = miles - unknownMiles;
    return known < 0.1 ? null : (meteredMiles / known).clamp(0.0, 1.0);
  }

  /// Per mile (net of regen), over the metered distance only; null under
  /// 0.1 metered mi, where it means nothing.
  double? get whPerMile =>
      meteredMiles < 0.1 ? null : (_n.meteredWh - _b.meteredWh) / meteredMiles;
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
/// **Wh/mi and range.** Only from distance and energy measured over the
/// same intervals (speed, pack volts and pack amps all fresh): miles driven
/// while the pack data is missing are counted as distance but neither
/// lower the Wh/mi nor feed the recent Wh/mi, so they cannot inflate the
/// range (2026-12-14: 1 metered mile then 4 without pack data took it from
/// 20 to 98 mi). [Trip.energyCoverage] says how much of a trip was metered.
///
/// **Resets.** "This drive" starts over after [TripConfig.keyOffReset]
/// without controller data (key off), on [resetDrive], and when a charge
/// completes. "Since charge" starts over when a charge completes: its
/// device says so ([TripSample.chargeCompletedAt], the shared charge
/// outcome, each once); or, when the dash was off during the charge and
/// saw none of it, the first SOC after a key-off gap is >=
/// [TripConfig.fullSocPct] and at least [TripConfig.socJumpPct] above the
/// last SOC before it (the one inference left, for want of any charge
/// evidence). Partial and interrupted charges do not reset anything.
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

  /// Speed-estimated km since the last odometer step, and the part of it
  /// with energy measured (an odometer step's correction is shared out in
  /// that proportion).
  double _sinceStepKm = 0, _sinceStepMeteredKm = 0;
  DateTime? _completionTaken;

  /// What a restored meter had already counted up to (its last data): a
  /// completion at or before it is history, already in the totals.
  DateTime? _restoredThrough;
  double? _lastSoc;
  bool _checkSocJump = false;

  /// The key-off gap the SOC-jump check is for (last data before it), and
  /// the gap an inferred charge was placed in: a device completion inside
  /// it, arriving after the inference, confirms that same charge.
  DateTime? _gapFrom;
  (DateTime, DateTime)? _inferredGap;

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

  /// The last "Since charge" reset was inferred (an SOC jump after the
  /// dash was off), not a charge its device reported complete.
  bool get chargeInferred => _chargeInferred;
  bool _chargeInferred = false;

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

  void _chargeCompleted(DateTime at, {bool inferred = false}) {
    _chargeSeen = true;
    _chargeInferred = inferred;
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
        _gapFrom = last;
      }
      _lastDataAt = s.at;
    }

    // Charges: a completed one, as its device reported it.
    final soc = s.socPct;
    final done = s.chargeCompletedAt;
    if (done != null) {
      // Each once, and never one from before "Since charge" began (a saved
      // meter from before completions were kept has only that boundary).
      final taken = _completionTaken;
      final through = _restoredThrough;
      final fresh = (taken == null || done.isAfter(taken)) &&
          done.isAfter(_charge.startedAt) &&
          (through == null || done.isAfter(through));
      final gap = _inferredGap;
      final confirms = _chargeInferred &&
          gap != null &&
          done.isAfter(gap.$1) &&
          !done.isAfter(gap.$2) &&
          (taken == null || done.isAfter(taken));
      if (confirms) {
        // The device's word for the charge inferred at wake: same charge,
        // now confirmed; miles since wake stay counted.
        _completionTaken = done;
        _chargeInferred = false;
        _inferredGap = null;
        _charge = Trip(startedAt: done, now: total, base: _charge._b);
        _resets++;
      } else if (fresh) {
        _completionTaken = done;
        _inferredGap = null;
        _chargeCompleted(done);
        // The device's word settles this charge: no SOC-jump inference
        // from the SOC before it (now or after a later unplug).
        _checkSocJump = false;
        _lastSoc = null;
      }
    }
    final excluded = (s.charging ?? false) || (s.pluggedIn ?? false);
    if (soc != null && !excluded) {
      final before = _lastSoc;
      if (_checkSocJump) {
        _checkSocJump = false;
        if (before != null &&
            soc >= c.fullSocPct &&
            soc - before >= c.socJumpPct) {
          _chargeCompleted(s.at, inferred: true);
          final from = _gapFrom;
          if (from != null) _inferredGap = (from, s.at);
        }
      }
      _lastSoc = soc;
    }

    if (!gapOk || excluded) {
      _sinceStepKm = 0;
      _sinceStepMeteredKm = 0;
      _odoKm = null;
    }
    if (excluded) return;

    // Energy over this interval, when it can be measured.
    final v = s.packVolts, a = s.packAmps;
    final metered = gapOk &&
        v != null &&
        a != null &&
        v > 0 &&
        v < 100 &&
        a >= c.minAmps &&
        a <= c.maxAmps;
    final mph = s.speedMph;
    // Both distance and energy known: what Wh/mi and the range learn from.
    final paired = metered && mph != null;
    var meteredKm = 0.0;

    // Distance: speed between odometer steps ...
    if (gapOk && mph != null) {
      final km = mph.abs() * _kmPerMile * dt / 3600;
      total.km += km;
      _sinceStepKm += km;
      if (paired) {
        _sinceStepMeteredKm += km;
        meteredKm += km;
      }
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
        _sinceStepMeteredKm = 0;
      } else if (odo != anchor) {
        final step = odo - anchor;
        final hours = s.at.difference(anchorAt).inMicroseconds / 3.6e9;
        if (step > 0 && step <= c.maxKmh * hours + 0.25) {
          final fix = step - _sinceStepKm;
          total.km += fix;
          // Metered in the same share as the speed estimate it corrects.
          if (_sinceStepKm > 0) {
            meteredKm += fix * (_sinceStepMeteredKm / _sinceStepKm);
          }
        }
        _sinceStepKm = 0;
        _sinceStepMeteredKm = 0;
        _odoKm = odo;
        _odoAt = s.at;
      }
    }

    // Energy.
    var wh = 0.0;
    if (metered) {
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

    // Metered distance and its energy; the recent Wh/mi, every 0.1 metered
    // mi (a stretch without pack data is not learned from: the basis stays
    // what it was).
    // Never more than the distance itself (a share of a correction is at
    // most the correction).
    total.meteredKm = (total.meteredKm + meteredKm)
        .clamp(0.0, math.max(0.0, total.km - total.unknownKm));
    if (paired) total.meteredWh += wh;
    _pendingWh += paired ? wh : 0;
    _pendingKm += meteredKm;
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
        if (_completionTaken != null)
          'completionTaken': _completionTaken!.toIso8601String(),
        if (_whPerMile != null) 'whPerMile': _whPerMile,
        'learnedMiles': _learnedMiles,
        'chargeSeen': _chargeSeen,
        'chargeInferred': _chargeInferred,
      };

  /// Restores a saved meter. The odometer anchor and the last sample time
  /// are not restored: the first samples after a restart re-anchor.
  factory TripMeter.fromJson(TripConfig config, Map<String, Object?> j) {
    final m = TripMeter(config);
    final rawTotal = (j['total'] as Map).cast<String, Object?>();
    final t = TripTotals.fromJson(rawTotal);
    m.total
      ..km = t.km
      ..ahOut = t.ahOut
      ..ahIn = t.ahIn
      ..whOut = t.whOut
      ..whIn = t.whIn
      ..movingSeconds = t.movingSeconds
      ..meteredKm = t.meteredKm
      ..meteredWh = t.meteredWh
      ..unknownKm = t.unknownKm;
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
    m._restoredThrough = m._lastDataAt;
    final taken = j['completionTaken'] as String?;
    m._completionTaken = taken == null ? null : DateTime.tryParse(taken);
    // An older build learned from miles without pack data too (2026-12-14):
    // its Wh/mi cannot be trusted, so the range starts again from the
    // profile default until metered miles qualify.
    if (!TripTotals.legacy(rawTotal)) {
      m._whPerMile = (j['whPerMile'] as num?)?.toDouble();
      m._learnedMiles = (j['learnedMiles'] as num?)?.toDouble() ?? 0;
    }
    m._chargeSeen = j['chargeSeen'] as bool? ?? false;
    m._chargeInferred = j['chargeInferred'] as bool? ?? false;
    return m;
  }
}
