import 'package:cart_core/cart_core.dart'
    show AccInput, LightsInput, LocationSource, SerialConnector;
import 'package:cart_setup/cart_setup.dart';
import 'package:flutter/services.dart';
import 'package:media_source/media_source.dart';

import '../../bluetooth/phone_bluetooth.dart';
import '../../controller/usb_serial_link.dart' show usbSerialConnectorFor;
import '../../head_unit_frame.dart' show kHeadUnitSize;
import '../../map/android_location.dart';
import '../../wifi/android_wifi.dart';
import '../../wifi/wifi_source.dart';
import '../audio/head_unit_audio.dart';
import '../audio/qf_audio.dart';
import '../head_unit.dart';
import 'android_system.dart';
import 'qf/qf_acc.dart';
import 'qf/qf_headlight.dart';
import 'qf/qf_media.dart';
import 'qf/qf_phone_bluetooth.dart';
import 'qf/qf_volume.dart';

/// One head-unit model on the QF platform: only what differs between
/// models (name, screen, harness), never the platform behaviour itself.
class QfModel {
  const QfModel(
      {required this.id,
      required this.name,
      this.screenSize,
      required this.matches});

  /// Stable model id (`k706`; `unknown` for a QF unit no entry matched).
  final String id;
  final String name;

  /// Logical screen size; null = take it from the display at run time.
  final Size? screenSize;

  /// Whether a QF unit's identity is this model.
  final bool Function(HeadUnitIdentity id) matches;
}

/// The QF models Cart Dash knows. A QF unit none of them matches still
/// gets the whole platform, as [kQfUnknownModel].
final List<QfModel> kQfModels = [
  // ROCO K706 (docs/head-units/k706.md; harness pinout in
  // docs/head-units/k706-harness.json). Manufacturer reads "mid", ROCO is
  // only the brand, so it matches on the model.
  QfModel(
      id: 'k706',
      name: 'ROCO K706',
      screenSize: kHeadUnitSize,
      matches: (id) =>
          id.model == 'K706' || (id.fingerprint ?? '').contains('/K706')),
];

final kQfUnknownModel =
    QfModel(id: 'unknown', name: 'QF head unit', matches: (_) => false);

/// The model entry for a QF unit's [identity].
QfModel qfModelFor(HeadUnitIdentity identity) => kQfModels
    .firstWhere((m) => m.matches(identity), orElse: () => kQfUnknownModel);

/// The QF head-unit platform: an Android firmware (com.qf.* system apps,
/// `mcu_service`, `ro.qf.*` / `persist.sys.qf.*` props, typically on a
/// Unisoc UMS512 / UIS7862) that ships under many brands. Everything
/// QF-generic lives here — the firmware's Bluetooth music and volume,
/// Wi-Fi, the Unisoc location service's GPS quirk; a [model] only adds
/// model data. The cart is wired to the unit, so sources default to live.
class QfHeadUnit extends HeadUnit with AndroidSystem {
  QfHeadUnit(super.identity, {QfModel? model})
      : model = model ?? qfModelFor(identity);

  final QfModel model;

  /// The Unisoc LocationManagerService on this platform drops app GPS
  /// requests, so the request is made again after this long without a fix
  /// and on every resume (docs/head-units/k706.md, "GPS").
  static const gpsRerequestAfter = Duration(seconds: 10);

  @override
  String get id => 'qf';

  @override
  AccWiring get defaultAccWiring => AccWiring.followsKey;

  @override
  String get displayName {
    final platform = identity.prop('ro.qf.platform');
    return '${model.name} (QF platform${platform == null ? '' : ' $platform'})';
  }

  /// Cart Dash is the whole screen: its own 56 px status bar replaces the
  /// firmware's, which a swipe from the edge brings back for a moment.
  @override
  List<String> get platformIdentity => [
        if (identity.prop('ro.qf.platform') case final p?) 'QF $p',
      ];

  @override
  Future<void> takeScreen() =>
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);

  @override
  bool get expectsLiveController => true;

  @override
  bool get expectsLiveCharger => true;

  /// The FTDI cable on the unit's USB host port.
  @override
  SerialConnector? controllerTransport(
          [CableChoice match = const AutoCable(),
          void Function(String?)? onSelectionIssue]) =>
      usbSerialConnectorFor(match, onSelectionIssue: onSelectionIssue);

  @override
  LocationSource Function()? locationSourceFactory() =>
      () => AndroidLocationSource(rerequestAfter: gpsRerequestAfter);

  /// The ILL wire, as the firmware reports it.
  @override
  LightsInput? headlightInput() => QfHeadlightInput();

  @override
  AccInput? accInput() => QfAccInput();

  /// One reader for the external module, shared by the media source (for
  /// the connected phone's name) and Settings › Bluetooth.
  late final QfPhoneBluetooth _phoneBt = QfPhoneBluetooth();

  /// The phone is on the firmware's own Bluetooth app, not a MediaSession.
  @override
  MediaSource? mediaSource(
      {HeadUnitVolume Function(HeadUnitVolume)? wrapVolume}) {
    final v = volume();
    return QfMediaSource(
        volume: v == null ? null : (wrapVolume?.call(v) ?? v),
        phoneName: _phoneBt.state);
  }

  @override
  HeadUnitVolume? volume() => QfVolume();

  /// The phone is on the external module the vendor app runs: its name,
  /// PIN and link from that app's props and logs.
  @override
  PhoneBluetooth? phoneBluetooth() => _phoneBt;

  /// WifiManager joins: the APK targets API 28 for this (a build-time
  /// constraint, not something the unit can switch).
  @override
  WifiSource? wifi() => AndroidWifiSource();

  /// Which way the vendor Sound app shapes sound on this unit.
  QfAudioBranch get audioBranch => qfAudioBranch(identity);

  /// Sound settings on the generic MCU path (DSP type 0/1, the K706); the
  /// AKM DSP types and the M18 client are not driven yet
  /// (docs/specs/head-unit-audio-eq.md, section 3.3).
  @override
  HeadUnitAudio? audio() => switch (audioBranch) {
        QfAudioBranch.mcuGeneric =>
          QfHeadUnitAudio(dspType: qfDspType(identity)!),
        _ => null,
      };
}
