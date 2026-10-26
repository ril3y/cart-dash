import 'head_unit_audio.dart';
import 'qf_audio.dart';
import 'sound_profile.dart';

/// Sound settings on the development host: shaped like the QF generic path
/// (16 bands, 2 dB steps, balance/fader, loudness) so the page can be built
/// and tested off the head unit, but nothing leaves the app. Every profile
/// [apply] gets is kept in [applied].
class SimHeadUnitAudio extends HeadUnitAudio {
  SimHeadUnitAudio({this.hasLoudness = true, this.failWith});

  @override
  final bool hasLoudness;

  /// When set, [apply] reports this error instead of "sending".
  String? failWith;

  final applied = <(SoundProfile, bool)>[];

  @override
  AudioScope get scope => AudioScope.allSources;

  @override
  String get branch => 'sim';

  @override
  final EqBands eq = EqBands(
      centresHz: kQfEqCentresHz,
      labels: [for (final hz in kQfEqCentresHz) hzLabel(hz)],
      minDb: -12,
      maxDb: 12,
      stepDb: kQfStepDb,
      approximateCentres: true,
      fit: qfEqFit);

  @override
  BalanceFader get balance =>
      const BalanceFader(stepsPerSide: kQfBalanceMax ~/ 2);

  @override
  Future<AudioApplyResult> apply(SoundProfile profile,
      {bool force = false}) async {
    if (failWith != null) return AudioApplyResult(error: failWith);
    applied.add((profile, force));
    return const AudioApplyResult(sent: 2);
  }
}
