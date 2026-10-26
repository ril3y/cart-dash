import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../head_unit.dart';
import 'head_unit_audio.dart';
import 'sound_profile.dart';

/// How the QF Sound app (`com.qf.soundeffect`) shapes sound on a unit
/// (docs/specs/head-unit-audio-eq.md, section 3): one APK, branching on the
/// client and the DSP type.
enum QfAudioBranch {
  /// DSP type 0 or 1: MCU command frames only (the K706). Cart Dash drives it.
  mcuGeneric,

  /// AKM AK7738 / AK7604: MCU frames plus DSP register writes over JNI. Not
  /// driven by Cart Dash yet (`audio()` is null).
  akm7738,
  akm7604,

  /// The "M18" client's old bass/mid/treble UI (audiofx). Null.
  legacyEq,

  /// Not enough to tell (no `mcu_service`, no MCU version). Null.
  unknown,
}

/// The DSP type the Sound app reads: the 2nd character of the last dotted
/// field of `persist.sys.qf.mcu.version` (digits as is, letters a = 10 …);
/// a field shorter than 6 is type 0, as in the vendor code. Null when the
/// property is missing (the vendor would say 0; Cart Dash won't guess).
int? qfDspType(HeadUnitIdentity id) {
  final v = id.prop('persist.sys.qf.mcu.version');
  if (v == null) return null;
  final last = v.split('.').last;
  if (last.length < 6) return 0;
  final c = last[1];
  final d = int.tryParse(c);
  return d ?? (c.codeUnitAt(0) + 10 - 97);
}

/// The "M18" client: `ro.qf.platform` 7862 (the vendor's default when
/// unset) and client product `zhuotaida_1440x720`.
bool isQfM18Client(HeadUnitIdentity id) =>
    (id.prop('ro.qf.platform') ?? '7862').contains('7862') &&
    (id.prop('persist.sys.qf.product.name') ?? '')
        .startsWith('zhuotaida_1440x720');

QfAudioBranch qfAudioBranch(HeadUnitIdentity id) {
  if (!id.services.contains('mcu_service')) return QfAudioBranch.unknown;
  if (isQfM18Client(id)) return QfAudioBranch.legacyEq;
  return switch (qfDspType(id)) {
    null => QfAudioBranch.unknown,
    2 => QfAudioBranch.akm7738,
    3 => QfAudioBranch.akm7604,
    _ => QfAudioBranch.mcuGeneric,
  };
}

// ---- the MCU frames (docs/head-units/k706.md, "Sound settings on the
//      generic path"); byte 0 is the MCU command ----

const int kQfCmdEq = 0x80, kQfCmdBalance = 0x81;

/// The 16 EQ nibbles' nominal centres: the middle of the three vendor bar
/// labels each nibble covers (20/23.5/27 Hz … 17k/18.5k/20k). These are UI
/// labels in the vendor app, not measured filter centres.
const List<double> kQfEqCentresHz = [
  23.5, 37, 60, 95, 150, 235, 375, 600, //
  950, 1500, 2350, 3750, 6000, 9500, 14000, 18500,
];

/// The MCU's EQ step: nibble 0..12, 6 = flat, about 2 dB a step.
const int kQfNibbleFlat = 6, kQfNibbleMax = 12;
const double kQfStepDb = 2;

/// The balance scale on DSP types 0 and 1: 0..24, centre 12.
const int kQfBalanceMax = 24;

/// One neutral dB value as an MCU nibble.
int qfNibbleForDb(double db) =>
    (kQfNibbleFlat + (db / kQfStepDb)).round().clamp(0, kQfNibbleMax);

/// The neutral curve resampled onto the 16 bands and quantised.
List<int> qfEqNibbles(List<double> curveDb) =>
    [for (final hz in kQfEqCentresHz) qfNibbleForDb(curveDbAt(curveDb, hz))];

/// The dB the unit plays per band for [curveDb] (for the editor preview).
List<double> qfEqFit(List<double> curveDb) => [
      for (final n in qfEqNibbles(curveDb)) (n - kQfNibbleFlat) * kQfStepDb,
    ];

/// The EQ frame: `80`, 8 bytes of nibbles (band 2k low, 2k+1 high), two
/// bytes of "narrow Q" bits, the preset index (0 = User).
Uint8List qfEqFrame(List<int> nibbles, {int preset = 0, int qBits = 0}) {
  assert(nibbles.length == 16);
  final f = Uint8List(12)..[0] = kQfCmdEq;
  for (var n = 0; n < 16; n++) {
    final v = nibbles[n].clamp(0, kQfNibbleMax);
    f[1 + n ~/ 2] |= n.isEven ? v : v << 4;
  }
  f[9] = qBits & 0xFF;
  f[10] = (qBits >> 8) & 0xFF;
  f[11] = preset;
  return f;
}

/// The balance frame: `81`, X (0 left .. 24 right), front/rear (24 front ..
/// 0 rear), loudness 0/1.
Uint8List qfBalanceFrame(
    {required double balance, required double fader, required bool loudness}) {
  int step(double v) =>
      (kQfBalanceMax ~/ 2 + (v * (kQfBalanceMax ~/ 2)).round())
          .clamp(0, kQfBalanceMax);
  return Uint8List.fromList(
      [kQfCmdBalance, step(balance), step(fader), loudness ? 1 : 0]);
}

/// Why [frame] may not be sent, or null if it may. Only Cart Dash's own
/// two frames pass, with their exact lengths and value ranges; the native
/// channel (QfAudioChannel.kt) applies the same rule again.
String? qfAudioFrameProblem(List<int> frame) {
  if (frame.isEmpty) return 'empty frame';
  final cmd = frame[0];
  if (cmd == kQfCmdEq) {
    if (frame.length != 12) return 'EQ frame must be 12 bytes';
    for (var i = 1; i <= 8; i++) {
      final b = frame[i];
      if (b < 0 ||
          b > 0xFF ||
          (b & 0x0F) > kQfNibbleMax ||
          (b >> 4) > kQfNibbleMax) {
        return 'EQ gain out of range at byte $i';
      }
    }
    if (frame[9] != 0 || frame[10] != 0) return 'Q bits must be 0';
    if (frame[11] != 0) return 'preset byte must be 0 (User)';
    return null;
  }
  if (cmd == kQfCmdBalance) {
    if (frame.length != 4) return 'balance frame must be 4 bytes';
    if (frame[1] < 0 || frame[1] > kQfBalanceMax) return 'balance out of range';
    if (frame[2] < 0 || frame[2] > kQfBalanceMax) return 'fader out of range';
    if (frame[3] != 0 && frame[3] != 1) return 'loudness must be 0 or 1';
    return null;
  }
  return 'command 0x${cmd.toRadixString(16)} is not allowed';
}

/// Sends one frame to `mcu_service` RPC_SetEQData; true when it went out.
typedef QfFrameSender = Future<bool> Function(Uint8List frame);

const _channel = MethodChannel('cartdash/qfaudio');

Future<bool> _sendOverChannel(Uint8List frame) async =>
    await _channel.invokeMethod<bool>('sendFrame', {'frame': frame}) ?? false;

/// The QF platform's sound settings on the generic MCU path (DSP type 0/1):
/// the EQ frame (0x80) and the balance/fader/loudness frame (0x81), sent
/// with `mcu_service` RPC_SetEQData like the vendor Sound app does. The
/// other vendor frames (bass, surround, subwoofer, delay) stay the vendor
/// app's.
class QfHeadUnitAudio extends HeadUnitAudio {
  QfHeadUnitAudio({required this.dspType, QfFrameSender? send})
      : _send = send ?? _sendOverChannel;

  final int dspType;
  final QfFrameSender _send;
  final _last = <int, Uint8List>{};

  @override
  AudioScope get scope => AudioScope.allSources;

  @override
  String get branch => 'mcuGeneric (DSP type $dspType)';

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

  /// Type 1 hides the vendor's loudness switch.
  @override
  bool get hasLoudness => dspType != 1;

  /// The frames [profile] becomes, in send order.
  List<Uint8List> framesFor(SoundProfile profile) => [
        qfEqFrame(qfEqNibbles(profile.curveDb)),
        qfBalanceFrame(
            balance: profile.balance,
            fader: profile.fader,
            loudness: hasLoudness && profile.loudness),
      ];

  @override
  Future<AudioApplyResult> apply(SoundProfile profile,
      {bool force = false}) async {
    var sent = 0;
    for (final f in framesFor(profile)) {
      final problem = qfAudioFrameProblem(f);
      if (problem != null) return AudioApplyResult(sent: sent, error: problem);
      if (!force && listEquals(_last[f[0]], f)) continue;
      try {
        if (!await _send(f)) {
          return AudioApplyResult(
              sent: sent, error: 'the head unit\'s MCU service is unavailable');
        }
      } on PlatformException catch (e) {
        return AudioApplyResult(sent: sent, error: e.message ?? e.code);
      } on MissingPluginException {
        return AudioApplyResult(sent: sent, error: 'no sound channel');
      }
      _last[f[0]] = f;
      sent++;
    }
    return AudioApplyResult(sent: sent);
  }
}
