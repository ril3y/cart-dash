import 'sound_profile.dart';

/// What a unit's sound settings reach.
enum AudioScope {
  /// Every source the unit plays (QF: the MCU's audio path).
  allSources,

  /// Only audio Android itself plays (android.media.audiofx).
  androidMediaOnly,
}

/// The head unit's sound shaping (`HeadUnit.audio()`;
/// docs/specs/head-unit-audio-eq.md). Volume and mute are not here
/// (`HeadUnit.volume()`).
///
/// The UI and the saved [SoundProfile] are hardware-neutral; a unit says
/// what it can do through the nullable descriptors and translates the
/// profile itself in [apply]. A null descriptor = the unit has no such
/// control and the UI hides it.
abstract class HeadUnitAudio {
  /// Shown in the Sound page header.
  AudioScope get scope;

  /// Which implementation this is (`mcuGeneric`, `sim`, …), for About and
  /// reports.
  String get branch;

  EqBands? get eq => null;
  BalanceFader? get balance => null;

  /// The unit has a loudness switch.
  bool get hasLoudness => false;

  /// Sends [profile] to the unit. Parts the unit already has from the last
  /// call are skipped unless [force] (re-apply after a vendor replay).
  Future<AudioApplyResult> apply(SoundProfile profile, {bool force = false});
}

/// A unit's EQ as the UI shows it: its own bands and steps, so the band
/// count shown is the unit's, honestly.
class EqBands {
  const EqBands(
      {required this.centresHz,
      required this.labels,
      required this.minDb,
      required this.maxDb,
      required this.stepDb,
      this.approximateCentres = false,
      required this.fit});

  /// One per band, ascending.
  final List<double> centresHz;
  final List<String> labels;
  final double minDb, maxDb, stepDb;

  /// The centres are the vendor's UI labels, not measured filter centres.
  final bool approximateCentres;

  /// What the unit will actually play for a neutral curve: dB per band
  /// after resampling and quantising.
  final List<double> Function(List<double> curveDb) fit;

  int get count => centresHz.length;
}

/// Balance (left/right) and fader (front/rear), [stepsPerSide] steps each
/// way from centre.
class BalanceFader {
  const BalanceFader({required this.stepsPerSide, this.hasFader = true});
  final int stepsPerSide;
  final bool hasFader;
}

/// The outcome of [HeadUnitAudio.apply]: [sent] parts went out; [error]
/// says why something did not.
class AudioApplyResult {
  const AudioApplyResult({this.sent = 0, this.error});
  final int sent;
  final String? error;
  bool get ok => error == null;

  @override
  String toString() => ok ? 'sent $sent' : 'error: $error';
}
