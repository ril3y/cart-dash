import 'package:lester_protocol/lester_protocol.dart';

/// Charging stage shown on the dash.
enum ChargeStage { idle, bulk, absorb, equalize, done }

/// One instant of the scripted charge.
class ChargeFrame {
  const ChargeFrame({
    required this.stage,
    required this.phase,
    required this.volts,
    required this.amps,
    required this.soc,
    required this.ampHours,
    required this.minutesCharging,
    required this.minutesRemaining,
    required this.postChargeState,
  });

  final ChargeStage stage;

  /// Raw charger phase (-1 = not charging).
  final int phase;
  final double volts;
  final double amps;
  final int soc;
  final double ampHours;
  final int minutesCharging;
  final int minutesRemaining;

  /// Status 11: bit 0 = equalize.
  final int postChargeState;
}

/// A time-compressed charge of a 48 V flooded pack, played on a
/// [SimulatedCharger] by setting its public state, so the values reach the
/// bus through the real protocol path (ChargerSession -> status polls and
/// heartbeats):
///
/// | fraction  | stage    | phase | volts        | amps       | SOC       |
/// |-----------|----------|-------|--------------|------------|-----------|
/// | 0.00-0.45 | bulk     | 0     | 48.0 -> 57.6 | 18         | 35 -> 80  |
/// | 0.45-0.80 | absorb   | 1     | 57.6 -> 58.8 | 18 -> 3    | 80 -> 97  |
/// | 0.80-1.00 | equalize | 2 + post-charge bit 0 | 62.4 | 3 -> 2.5 | 97 -> 100 |
/// | 1.00-1.25 | done     | -1    | 52.4         | 0          | 100       |
///
/// then it starts over. The "real" charge it compresses is
/// [realMinutes] long (times shown on the dash use that scale).
class ChargingScript {
  ChargingScript(this.charger,
      {this.length = const Duration(minutes: 3),
      this.realMinutes = 480,
      this.startSoc = 35,
      Duration Function()? elapsed})
      : _elapsed = elapsed ?? (Stopwatch()..start()).elapsedGetter;

  final SimulatedCharger charger;

  /// Wall-clock length of one scripted charge.
  final Duration length;
  final int realMinutes;
  final int startSoc;
  final Duration Function() _elapsed;

  static const double _bulkEnd = 0.45, _absorbEnd = 0.80;

  static double _lerp(double a, double b, double x) =>
      a + (b - a) * x.clamp(0.0, 1.0);

  /// Pure: the frame at [fraction] of one cycle (wraps after 1.25).
  ChargeFrame at(double fraction) {
    final p = fraction % 1.25;
    final minutes = (p.clamp(0.0, 1.0) * realMinutes).round();
    final left = p >= 1 ? 0 : ((1 - p) * realMinutes).round();
    final s0 = startSoc.toDouble();
    if (p < _bulkEnd) {
      final x = p / _bulkEnd;
      return ChargeFrame(
          stage: ChargeStage.bulk,
          phase: 0,
          volts: _lerp(48.0, 57.6, x),
          amps: 18,
          soc: _lerp(s0, 80, x).round(),
          ampHours: _lerp(0, 40, x),
          minutesCharging: minutes,
          minutesRemaining: left,
          postChargeState: 0);
    }
    if (p < _absorbEnd) {
      final x = (p - _bulkEnd) / (_absorbEnd - _bulkEnd);
      return ChargeFrame(
          stage: ChargeStage.absorb,
          phase: 1,
          volts: _lerp(57.6, 58.8, x),
          amps: _lerp(18, 3, x),
          soc: _lerp(80, 97, x).round(),
          ampHours: _lerp(40, 58, x),
          minutesCharging: minutes,
          minutesRemaining: left,
          postChargeState: 0);
    }
    if (p < 1) {
      final x = (p - _absorbEnd) / (1 - _absorbEnd);
      return ChargeFrame(
          stage: ChargeStage.equalize,
          phase: 2,
          volts: 62.4,
          amps: _lerp(3, 2.5, x),
          soc: _lerp(97, 100, x).round(),
          ampHours: _lerp(58, 62, x),
          minutesCharging: minutes,
          minutesRemaining: left,
          postChargeState: 1);
    }
    return const ChargeFrame(
        stage: ChargeStage.done,
        phase: -1,
        volts: 52.4,
        amps: 0,
        soc: 100,
        ampHours: 0,
        minutesCharging: 0,
        minutesRemaining: 0,
        postChargeState: 0);
  }

  double get fraction => _elapsed().inMicroseconds / length.inMicroseconds;

  /// Writes the current frame into the simulator.
  ChargeFrame apply() {
    final f = at(fraction);
    charger
      ..mainFirmware = '1.1.6' // owner's firmware: post-charge state is read
      ..acPresent = true
      ..chargePhase = f.phase
      ..volts = f.volts
      ..amps = f.amps
      ..soc = f.soc
      ..ampHoursInCharge = f.ampHours
      ..chargeMinutes = f.minutesCharging
      ..minutesRemaining = f.minutesRemaining
      ..postChargeState = f.postChargeState;
    return f;
  }

  /// Unplugged and idle (the drive scenario).
  static void parkUnplugged(SimulatedCharger c) {
    c
      ..mainFirmware = '1.1.6'
      ..acPresent = false
      ..chargePhase = -1
      ..amps = 0
      ..volts = 50.4
      ..soc = 96
      ..ampHoursInCharge = 0
      ..chargeMinutes = 0
      ..minutesRemaining = 0
      ..postChargeState = 0;
  }
}

extension on Stopwatch {
  Duration Function() get elapsedGetter => () => elapsed;
}
