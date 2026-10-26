import 'dart:math' as math;

import 'sun.dart';

double _rad(double d) => d * math.pi / 180;

/// Mean length of a lunation (new moon to new moon), days.
const double kSynodicMonthDays = 29.530588853;

/// The moon's phase at one instant.
class MoonPhase {
  const MoonPhase({required this.phase, required this.illumination});

  /// 0 new, 0.25 first quarter, 0.5 full, 0.75 last quarter (the moon's
  /// elongation from the sun in ecliptic longitude, as a fraction of a
  /// turn).
  final double phase;

  /// Fraction of the disc that is lit, 0..1.
  final double illumination;

  /// Growing toward full.
  bool get waxing => phase < .5;

  /// Days since the last new moon (mean lunation).
  double get ageDays => phase * kSynodicMonthDays;

  MoonPhaseName get name => MoonPhaseName.of(phase);

  @override
  String toString() => 'MoonPhase(${phase.toStringAsFixed(3)}, '
      '${(illumination * 100).toStringAsFixed(1)}% lit, ${name.label})';
}

/// The eight names. New, the quarters and full are named within a day
/// either side of their instant (as almanacs name the day it falls on); the
/// crescents and gibbous phases fill in between.
enum MoonPhaseName {
  newMoon('New moon'),
  waxingCrescent('Waxing crescent'),
  firstQuarter('First quarter'),
  waxingGibbous('Waxing gibbous'),
  fullMoon('Full moon'),
  waningGibbous('Waning gibbous'),
  lastQuarter('Last quarter'),
  waningCrescent('Waning crescent');

  const MoonPhaseName(this.label);
  final String label;

  /// A day either side of a principal phase, as a fraction of a lunation.
  static const double principal = 1 / kSynodicMonthDays;

  static MoonPhaseName of(double phase) {
    final p = phase % 1;
    final q = (p * 4).round(); // nearest principal phase, 0..4
    if ((p - q / 4).abs() <= principal) return values[(q * 2) % 8];
    return values[(p * 4).floor() * 2 + 1];
  }
}

/// The moon's phase at [utc]. Low precision (Meeus, Astronomical
/// Algorithms 2nd ed.: ch. 47's main longitude terms, ch. 48's phase
/// angle): the elongation is good to a few tenths of a degree, so a phase
/// instant to within about half an hour.
MoonPhase moonPhase(DateTime utc) {
  final t = (julianDay(utc) - 2451545) / 36525;
  // Meeus 47.1-47.5 (degrees).
  final lp = 218.3164477 + 481267.88123421 * t;
  final d = _rad(297.8501921 + 445267.1114034 * t);
  final m = _rad(357.5291092 + 35999.0502909 * t);
  final mp = _rad(134.9633964 + 477198.8675055 * t);
  final f = _rad(93.2720950 + 483202.0175233 * t);
  // The largest periodic terms of the moon's longitude (table 47.A).
  final lon = lp +
      6.288774 * math.sin(mp) +
      1.274027 * math.sin(2 * d - mp) +
      0.658314 * math.sin(2 * d) +
      0.213618 * math.sin(2 * mp) -
      0.185116 * math.sin(m) -
      0.114332 * math.sin(2 * f) +
      0.058793 * math.sin(2 * d - 2 * mp) +
      0.057066 * math.sin(2 * d - m - mp) +
      0.053322 * math.sin(2 * d + mp) +
      0.045758 * math.sin(2 * d - m) -
      0.040923 * math.sin(m - mp) -
      0.034720 * math.sin(d) -
      0.030383 * math.sin(m + mp);
  final phase = ((lon - sunLongitudeDeg(utc)) % 360) / 360;
  // Phase angle (Meeus 48.4) and the lit fraction (48.1).
  final i = 180 -
      d * 180 / math.pi -
      6.289 * math.sin(mp) +
      2.100 * math.sin(m) -
      1.274 * math.sin(2 * d - mp) -
      0.658 * math.sin(2 * d) -
      0.214 * math.sin(2 * mp) -
      0.110 * math.sin(d);
  final k = (1 + math.cos(_rad(i))) / 2;
  return MoonPhase(phase: phase, illumination: k.clamp(0.0, 1.0));
}
