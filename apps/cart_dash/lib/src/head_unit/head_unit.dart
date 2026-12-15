import 'package:cart_core/cart_core.dart'
    show
        AccInput,
        LightsInput,
        LocationSource,
        RelayMode,
        SerialConnector,
        SourceConfig,
        SourceMode;
import 'package:cart_setup/cart_setup.dart';
import 'package:media_source/media_source.dart';

import '../bluetooth/phone_bluetooth.dart';
import '../control/panel_brightness.dart';
import '../control/shade_guard.dart';
import '../control/system_bars.dart';
import '../display/screen_brightness.dart';
import '../media/head_unit_volume.dart';
import '../system/adb_keeper.dart';
import '../system/launcher_setup.dart';
import '../time/system_time.dart';
import '../wifi/wifi_source.dart';
import 'audio/head_unit_audio.dart';

/// What Cart Dash runs on (docs/specs/head-unit-abstraction.md). Resolved
/// once at start-up by `resolveHeadUnit` (resolver.dart) from the unit's own
/// identity, never set by the owner; everything hardware-specific in main()
/// comes from here instead of a `Platform.isAndroid` check.
///
/// Capabilities are nullable and default to absent: a unit overrides only
/// what it has, and the app falls back (simulator, NoMediaSource, no Wi-Fi
/// page) on null. The connectors handed to cart_core are the same opaque
/// ones it always took; the unit only chooses which.
abstract class HeadUnit {
  const HeadUnit(this.identity);

  /// What the unit reported about itself (empty off-device).
  final HeadUnitIdentity identity;

  /// Stable platform id: `qf`, `generic-android` or `mac-dev` (also the
  /// `--dart-define=HEAD_UNIT=<id>` bench override).
  String get id;

  /// For Settings › About.
  String get displayName;

  /// What the owner's volume limit is kept under: the platform and the
  /// model, since another unit's amp clips at another level.
  String get volumeKey => '$id:${identity.model ?? 'unknown'}';

  /// For Settings › About (the reversing notes): what the unit reports
  /// about itself — model, firmware build, [platformIdentity], SDK; null
  /// when it reports none of them.
  String? get identityLine {
    final parts = [
      identity.model,
      identity.prop('ro.build.display.id'),
      ...platformIdentity,
      if (identity.sdkInt case final sdk?) 'SDK $sdk',
    ].whereType<String>();
    return parts.isEmpty ? null : parts.join(' · ');
  }

  /// The platform's own entries in [identityLine] (QF: its platform
  /// number). Default none.
  List<String> get platformIdentity => const [];

  /// Makes Cart Dash the whole screen before the first frame (Android:
  /// immersive, the app's own status bar replaces the firmware's; the Mac:
  /// a fixed 1280x720 window). Default: nothing.
  Future<void> takeScreen() async {}

  /// Source defaults when neither Settings nor a `--dart-define` chose: live
  /// where a real cart is wired to this unit, the simulator elsewhere.
  bool get expectsLiveController => false;
  bool get expectsLiveCharger => false;

  SourceConfig get defaultSources => SourceConfig(
      excar: expectsLiveController ? SourceMode.live : SourceMode.sim,
      charger: expectsLiveCharger ? SourceMode.live : SourceMode.sim,
      // The relay box rides the same USB host as the controller cable:
      // live on a wired cart (never the sim there), off elsewhere.
      relay: expectsLiveController ? RelayMode.live : RelayMode.off);

  /// The controller cable (`excar: live`); null = the unit has none.
  SerialConnector? controllerTransport(
          [CableChoice match = const AutoCable(),
          void Function(String?)? onSelectionIssue]) =>
      null;

  /// The unit's GPS receiver; null = none (the demo loop instead). Live by
  /// default where present (`GPS_SOURCE` overrides).
  LocationSource Function()? locationSourceFactory() => null;

  /// The unit's headlight input (its ILL wire), offered in Lighting
  /// settings as a headlight indicator source; null = the unit has none.
  /// Take it once (main.dart hands it to SensedLights).
  LightsInput? headlightInput() => null;

  /// Default wiring declaration for an installation without an owner choice.
  AccWiring get defaultAccWiring => AccWiring.unknown;

  /// Physical accessory-power input, when this platform can observe one.
  AccInput? accInput() => null;

  /// The phone's music; null = none (NoMediaSource).
  /// [wrapVolume] puts the owner's limit over the unit's volume
  /// (LimitedVolume) before the source uses it.
  MediaSource? mediaSource(
          {HeadUnitVolume Function(HeadUnitVolume)? wrapVolume}) =>
      null;

  /// The unit's own volume and mute; each call is a new one, owned by
  /// whoever takes it (the K706's media source takes it).
  HeadUnitVolume? volume() => null;

  /// Wi-Fi Cart Dash can manage; null = no Wi-Fi page.
  WifiSource? wifi() => null;

  /// The phone's Bluetooth as Settings › Bluetooth and the Add phone guide
  /// read it (the unit's name, the PIN, the connected phone); null = those
  /// pages say the unit does not share it.
  PhoneBluetooth? phoneBluetooth() => null;

  /// Sound shaping (EQ, balance/fader, loudness); null = no Sound page.
  /// One instance per call, so take it once (main.dart hands it to
  /// SoundSync).
  HeadUnitAudio? audio() => null;

  /// The unit's clock settings (Settings › Time & date); null = Cart Dash
  /// cannot see or change them here.
  SystemTime? systemTime() => null;

  /// This window's backlight for the idle dimmer; default a no-op (the dim
  /// overlay then does all the dimming).
  ScreenBrightness screenBrightness() => const NoScreenBrightness();

  /// The Control Center's brightness slider; null = the slider is hidden.
  /// Each call is a new one, owned (and disposed) by the caller.
  PanelBrightness? panelBrightness() => null;

  /// Keeps the system's notification shade collapsed behind the Control
  /// Center; null = there is no system shade.
  ShadeGuard? shadeGuard() => null;

  /// Moves the system status bar off the glass (Settings › Display);
  /// null = there is none to move.
  SystemBars? systemBars() => null;

  /// Developer: keeps adb on (Settings › Data sources); null = hidden.
  AdbKeeper? adbKeeper() => null;

  /// Lets the owner make Cart Dash the home screen — the firmware's own
  /// launcher picker on QF, the Home-role prompt on stock Android (Settings ›
  /// Data sources); null off Android, where there is no launcher to set.
  LauncherSetup? launcherSetup() => null;

  @override
  String toString() => 'HeadUnit($id)';
}

/// Where the app runs.
enum HostPlatform { android, macOS, web, other }

/// A head unit's identity as read once at start-up (HeadUnitChannel.kt on
/// Android: SDK level, a fixed list of system properties, and which of a
/// fixed list of vendor services and packages exist). Pure data, so
/// detection is testable with made-up snapshots.
class HeadUnitIdentity {
  const HeadUnitIdentity(
      {required this.host,
      this.sdkInt,
      this.props = const {},
      this.services = const {},
      this.packages = const {}});

  /// From the `identity` channel reply; anything unreadable is dropped.
  factory HeadUnitIdentity.fromChannel(Object? reply) {
    if (reply is! Map) {
      return const HeadUnitIdentity(host: HostPlatform.android);
    }
    final props = <String, String>{};
    final raw = reply['props'];
    if (raw is Map) {
      for (final e in raw.entries) {
        final k = e.key, v = e.value;
        if (k is String && v is String && v.isNotEmpty) props[k] = v;
      }
    }
    Set<String> names(Object? list) =>
        list is List ? list.whereType<String>().toSet() : const {};
    return HeadUnitIdentity(
        host: HostPlatform.android,
        sdkInt: (reply['sdkInt'] as num?)?.toInt(),
        props: props,
        services: names(reply['services']),
        packages: names(reply['packages']));
  }

  final HostPlatform host;
  final int? sdkInt;

  /// `ro.product.model`, `ro.qf.platform`, … (unset ones are absent).
  final Map<String, String> props;

  /// System services that exist (`mcu_service`, …).
  final Set<String> services;

  /// Vendor packages that are installed (`com.qf.framework`, …).
  final Set<String> packages;

  String? prop(String key) => props[key];
  String? get model => props['ro.product.model'];
  String? get fingerprint => props['ro.build.fingerprint'];
}
