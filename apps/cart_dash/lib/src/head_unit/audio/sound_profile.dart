import 'dart:math' as math;

import 'package:flutter/foundation.dart';

/// The reference frequencies of the hardware-neutral EQ curve: the ISO
/// octave centres (docs/specs/head-unit-audio-eq.md, "Model vs. hardware").
/// Every unit resamples this curve onto its own bands; nothing saved or
/// shown uses a unit's encoding.
const List<double> kIsoOctaveHz = [
  31.5, 63, 125, 250, 500, 1000, 2000, 4000, 8000, 16000, //
];

/// The curve's range in dB (each unit quantises it to its own steps).
const double kCurveMinDb = -12, kCurveMaxDb = 12;

/// Short labels for [kIsoOctaveHz] (31, 63, 125, …, 16k).
String hzLabel(double hz) {
  if (hz >= 1000) {
    final k = hz / 1000;
    return '${k == k.roundToDouble() ? k.round() : k.toStringAsFixed(1)}k';
  }
  return '${hz.floor()}';
}

/// Cart Dash's own named curves. Values are dB at [kIsoOctaveHz].
/// - Flat: no change.
/// - Bass+: the lowest three octaves lifted, tapering off by 500 Hz.
/// - Treble+: the top three octaves lifted.
/// - Voice: lows trimmed, 1–4 kHz lifted (speech and podcasts in an open
///   cart).
/// - Outdoor: a loudness-style "smile" for low volume in the open air
///   (bass and top lifted, mids left alone); not the unit's loudness switch.
class SoundPreset {
  const SoundPreset(this.name, this.curveDb);
  final String name;
  final List<double> curveDb;
}

const kSoundPresets = <SoundPreset>[
  SoundPreset('Flat', [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
  SoundPreset('Bass+', [6, 6, 4, 2, 0, 0, 0, 0, 0, 0]),
  SoundPreset('Treble+', [0, 0, 0, 0, 0, 0, 1, 3, 5, 6]),
  SoundPreset('Voice', [-4, -3, -2, 0, 1, 2, 3, 2, 0, -1]),
  SoundPreset('Outdoor', [5, 4, 2, 0, 0, 0, 1, 2, 3, 3]),
];

/// The preset name a hand-edited curve gets.
const kCustomPreset = 'Custom';

/// What Cart Dash wants the head unit to do with sound: hardware-neutral
/// (curve in dB at [kIsoOctaveHz]; balance and fader −1..+1, right and
/// front positive). Saved in DashSettings, never in a vendor's prefs.
@immutable
class SoundProfile {
  SoundProfile(
      {List<double>? curveDb,
      this.preset = 'Flat',
      double balance = 0,
      double fader = 0,
      this.loudness = false})
      : curveDb = List.unmodifiable(_fitCurve(curveDb)),
        balance = _unit(balance),
        fader = _unit(fader);

  static final flat = SoundProfile();

  /// dB at each of [kIsoOctaveHz], clamped to [kCurveMinDb]..[kCurveMaxDb].
  final List<double> curveDb;

  /// A [kSoundPresets] name, or [kCustomPreset].
  final String preset;

  /// −1 (left) .. +1 (right).
  final double balance;

  /// −1 (rear) .. +1 (front).
  final double fader;
  final bool loudness;

  /// The curve's dB at [hz]: linear in log-frequency between the reference
  /// points, held flat beyond the ends.
  double dbAt(double hz) => curveDbAt(curveDb, hz);

  SoundProfile copyWith(
          {List<double>? curveDb,
          String? preset,
          double? balance,
          double? fader,
          bool? loudness}) =>
      SoundProfile(
          curveDb: curveDb ?? this.curveDb,
          preset: preset ?? this.preset,
          balance: balance ?? this.balance,
          fader: fader ?? this.fader,
          loudness: loudness ?? this.loudness);

  /// [preset]'s curve, named after it.
  SoundProfile withPreset(SoundPreset p) =>
      copyWith(curveDb: p.curveDb, preset: p.name);

  /// One reference point moved by hand: the preset becomes Custom (or the
  /// preset the new curve happens to match).
  SoundProfile withBand(int i, double db) {
    final c = [...curveDb]..[i] = db;
    return copyWith(curveDb: c, preset: presetNameFor(c));
  }

  Map<String, Object?> toJson() => {
        'curveDb': curveDb,
        'preset': preset,
        'balance': balance,
        'fader': fader,
        'loudness': loudness,
      };

  /// Anything unreadable falls back to flat / centre / off.
  static SoundProfile fromJson(Object? j) {
    if (j is! Map) return flat;
    final c = j['curveDb'];
    return SoundProfile(
      curveDb:
          c is List ? [for (final v in c) v is num ? v.toDouble() : 0] : null,
      preset: j['preset'] is String ? j['preset'] as String : 'Flat',
      balance: j['balance'] is num ? (j['balance'] as num).toDouble() : 0,
      fader: j['fader'] is num ? (j['fader'] as num).toDouble() : 0,
      loudness: j['loudness'] == true,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is SoundProfile &&
      listEquals(other.curveDb, curveDb) &&
      other.preset == preset &&
      other.balance == balance &&
      other.fader == fader &&
      other.loudness == loudness;

  @override
  int get hashCode =>
      Object.hash(Object.hashAll(curveDb), preset, balance, fader, loudness);

  @override
  String toString() => 'SoundProfile($preset $curveDb, balance $balance, '
      'fader $fader, loudness $loudness)';

  static List<double> _fitCurve(List<double>? c) => [
        for (var i = 0; i < kIsoOctaveHz.length; i++)
          (c != null && i < c.length && c[i].isFinite ? c[i] : 0.0)
              .clamp(kCurveMinDb, kCurveMaxDb)
              .toDouble(),
      ];

  static double _unit(double v) => v.isFinite ? v.clamp(-1.0, 1.0) : 0;
}

/// The name of the preset whose curve is [curve], else [kCustomPreset].
String presetNameFor(List<double> curve) {
  for (final p in kSoundPresets) {
    if (listEquals(p.curveDb, curve)) return p.name;
  }
  return kCustomPreset;
}

/// [curve] (dB at [kIsoOctaveHz]) at [hz]: linear in log2(frequency)
/// between neighbours, the end value beyond either end.
double curveDbAt(List<double> curve, double hz) {
  final f = kIsoOctaveHz;
  if (hz <= f.first) return curve.first;
  if (hz >= f.last) return curve.last;
  final x = math.log(hz) / math.ln2;
  for (var i = 0; i < f.length - 1; i++) {
    if (hz <= f[i + 1]) {
      final x0 = math.log(f[i]) / math.ln2, x1 = math.log(f[i + 1]) / math.ln2;
      final t = (x - x0) / (x1 - x0);
      return curve[i] + (curve[i + 1] - curve[i]) * t;
    }
  }
  return curve.last;
}
