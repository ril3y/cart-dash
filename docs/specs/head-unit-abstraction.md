# Head unit abstraction (HeadUnit master class + selection)

> **Status: partly built.** Last checked against code: 2026-12-14, `feature/live-data` at `b3c5d7c`.
> Slice 1 is built (see "Slice 1 built" at the end). The built `HeadUnit` class and its capability list differ from the sketch below: the code in `apps/cart_dash/lib/src/head_unit/` is the reference.

**Original status:** DESIGN, 2026-10-26. Produced by a multi-agent design pass (3 competing designs, scored and synthesized). Unit facts it relies on are in `docs/head-units/k706.md`.

## Scores

| Design | Score | Verdict |
|---|---|---|
| Design 1 — data-driven descriptors + thin resolver (strategy kinds) | 8 | Best-in-class for adding UNITS as data and for drift-tolerant detection, but the resolver's switch(kind) is the honest 'core' that still grows per new capability kind, and the enum/config sprawl hurts simplicity; fit=9, incremental-unit=10, incremental-feature=6, degradation=8, risk=8, simplicity=6. |
| Design 2 — polymorphic HeadUnit base with nullable capability sub-objects | 9 | Cleanest fit with the inject-the-chosen-connector architecture and the most honest degradation (null sub-object = absent, exactly how wifi() reads today); new unit = one file, new capability = one nullable accessor defaulting null; only real weakness is subclass-explosion for data-only variants, fixed by giving each unit a config struct; fit=10, incremental-unit=8, incremental-feature=9, degradation=10, risk=8, simplicity=9. |
| Design 3 — capability<T>() type-keyed registry | 7 | Most orthogonal and the UI self-gating is elegant, but capability<T>()->T? pushes a null check (and a register-by-interface footgun) to every call site for only ~10 capabilities — more indirection than the problem needs, and nothing cart_core-facing benefits over plain nullable getters; fit=9, incremental-unit=8, incremental-feature=9, degradation=8, risk=8, simplicity=6. |

## Recommendation

Build Design 2 as the spine, folding in Design 1's identification and the data-ish config, and borrow nothing structural from Design 3. Concretely: (a) an abstract `HeadUnit` base class with nullable capability accessors that default to absent (Design 2) — this is the most honest match for how the app already treats `wifi: ... ?? null` and `media() ?? NoMediaSource()`, keeps absent as first-class, and needs no `capability<T>()` indirection; concrete subclasses `K706HeadUnit`, `GenericAndroidHeadUnit`, `MacDevHeadUnit`. (b) From Design 1: identification is PURE DATA — an `IdentitySnapshot` (Build.* + a fixed getprop allowlist) scored against a `List<UnitMatcher>` by summed weight, so detection is unit-testable with synthetic snapshots and tolerates the 2022-vs-2024 firmware drift; and the data-ish per-unit facts (DisplayMetrics, FTDI VID/PID + baud, factory-code table, launcher prop/broadcast strings, unverified boot/audio prop names) live in small immutable config/`*Spec` value objects a unit holds, NOT as duplicated method bodies — so a QF005 sibling can be `K706HeadUnit` parameterized by a different config rather than a copy-pasted class. (c) Reject Design 3's type-keyed registry: for ~10 capabilities the register-by-interface footgun and the silent-no-op-on-missed-null-check cost more than the orthogonality buys; plain `audio()`/`launcher()` nullable getters are more discoverable and let the analyzer see the whole surface. Net: 'ask the resolved unit' replaces every `Platform.isAndroid` ternary; adding a unit is one subclass (often just a new config literal); adding a capability is one nullable accessor defaulting null + an impl on the one or two units that have it; cart_core never changes because the unit only ever CHOOSES which existing opaque `SerialConnector` / `LocationSource` factory to pass through `makeBackend`/`CoreBackend.create`.

## Master class (Dart sketch)

```dart
// apps/cart_dash/lib/src/head_unit/head_unit.dart
// PURE DART (Flutter + dart:ui only; NO Android imports, NO cart_core-internal
// imports beyond the opaque SerialConnector type). All Android/reflection lives
// behind MethodChannels (HeadUnitChannel, later AudioChannel), exactly like
// qf_media.dart / android_wifi.dart do today.
import 'dart:ui' show Size;
import 'package:flutter/widgets.dart' show EdgeInsets;
import 'package:cart_core/cart_core.dart' show SerialConnector; // opaque only
import 'package:location_source/location_source.dart' show LocationSource;
import 'package:media_source/media_source.dart' show MediaSource;
import '../wifi/wifi_source.dart' show WifiSource;

// ---- identity: read once from the native side, pure data ----
class HeadUnitIdentity {
  const HeadUnitIdentity({
    required this.host,            // android | macOS | web
    this.model, this.manufacturer, this.fingerprint, this.sdkInt,
    this.props = const {},         // ro.qf.* / persist.sys.qf.* / ro.board.platform allowlist
  });
  final HostPlatform host;
  final String? model, manufacturer, fingerprint;
  final int? sdkInt;
  final Map<String, String> props;    // also fuels the Settings 'About this unit' page
  String? prop(String k) => props[k];
}
enum HostPlatform { android, macOS, web }

// ---- display is CONFIG (a profile of numbers), not yes/no ----
class DisplayMetrics {
  const DisplayMetrics({
    required this.logicalSize,        // K706: Size(1280,720)
    this.devicePixelRatio = 1.0,      // K706: 1.0 (density 160)
    this.refreshHz, this.hwRotation = 0,
    this.safeInsets = EdgeInsets.zero,
    this.letterboxToCanvas = true,    // drives HeadUnitFrame + the Mac window size
  });
  final Size logicalSize; final double devicePixelRatio;
  final int? refreshHz; final int hwRotation;
  final EdgeInsets safeInsets; final bool letterboxToCanvas;
}

// ---- THE master class. Nullable accessors default to 'absent'; a new unit
//      overrides only what it supports, and the UI/wiring gates on null. ----
abstract class HeadUnit {
  const HeadUnit(this.identity);
  final HeadUnitIdentity identity;
  String get id;               // stable: 'k706' | 'generic-android' | 'mac-dev' (Settings override key)
  String get displayName;      // 'ROCO K706 (QF/Unisoc UIS7862)'

  // display / immersive -----------------------------------------------------
  DisplayMetrics get display;                    // every unit has one (Mac mirrors the selected unit)
  bool get drawsOwnStatusBar => false;           // was main.dart:53 (K706 true)
  Future<void> applyImmersive() async {}         // default no-op; K706 -> SystemUiMode.immersiveSticky

  // 'is a real cart wired up?' (was Platform.isAndroid at main.dart:83/100) --
  bool get expectsLiveController => false;        // Generic tablet + Mac: false => no FTDI probe, sim defaults
  bool get expectsLiveCharger => false;
  bool get expectsGnss => false;

  // cart_core-bound: the unit CHOOSES which opaque connector to hand in; the
  // core signature is unchanged and no Android import crosses the boundary.
  SerialConnector? controllerTransport() => null;             // K706: usbSerialConnector (FTDI VID/PID)
  LocationSource Function()? locationSourceFactory() => null; // K706/Generic: AndroidLocationSource.new

  // app/UI-facing capabilities (null = unsupported; UI hides the control) ----
  MediaSource? mediaSource() => null;    // K706: QfMediaSource; Generic: MediaSession impl; Mac: null->NoMediaSource
  WifiSource?  wifi()        => null;    // K706: AndroidWifiSource (targetSdk28 legacy); else null
  AudioCapability?  audio()  => null;    // K706 (later): QfAudio over mcu_service; else null  <-- owner's interest
  LauncherTakeover? launcher() => null;  // K706: QfLauncherTakeover; Generic: AndroidHomeTakeover; Mac: null
  BootArtwork?  bootArtwork() => null;   // K706 only, root-gated, default OFF
  HiddenMenu?   hiddenMenu()  => null;   // K706 only; destructive codes quarantined
}

// ======== capability contracts (each its own file) ========
// WRITE PATHS to the head unit's OWN firmware (launcher/boot/audio) are a
// DIFFERENT trust boundary from the read-only controller/charger transports —
// they never share a path with SerialConnector/ChargerConnector.

abstract class LauncherTakeover {
  Future<bool> isCurrentHome();
  Future<void> takeOver();      // SET_LAUNCHER broadcast FIRST (no root); setprop / `cmd package set-home-activity` fallbacks
  Future<void> restoreStock();  // MANDATORY escape hatch (recovery is wireless ADB :9876 only)
  // crash-loop guard (restore stock after 3 crashes/60s) lives in Kotlin MainActivity, not here.
}
abstract class BootArtwork {    // root-gated, UNVERIFIED RE, default OFF
  bool get requiresRoot => true;
  Size get requiredArtworkSize; // 720x1280 BMP rotated 90 (only in-repo-corroborated fact)
  Future<void> setBootAnimation(String zipPath); // /great/bootanimation.zip + ctl.start=update_bootlogo (unverified)
}
abstract class HiddenMenu {
  List<FactoryCode> get codes;    // per-unit, firmware-revision-specific lookup table
  bool get hasDestructiveCodes;   // 22558800 wipe — never surfaced without a hard confirm, never auto-run
}
class FactoryCode { const FactoryCode(this.label, this.code, {this.destructive = false});
  final String label, code; final bool destructive; }

// ---- AUDIO: the ONLY write path in an otherwise read-only app. Sub-features
//      are nullable so partial reverse-engineering ships incrementally. ----
abstract class AudioCapability {
  Stream<AudioState> get state;                 // listen-first posture
  bool get writesAllowed;                       // DEFAULT false until confirmed on-device
  int get channelFm => 2; int get channelAndroidMedia => 4; // mcu_service RPC_SetChannel
  Future<void> setChannel(AudioChannel c);      // RPC_SetChannel (corroborated)
  Future<void> setVolume(int v);                // RPC_SetVolume (0..maxVolume)
  Future<void> setMuted(bool m);                // RPC_SetVolumeMute ('one harmless command' first)
  AmpControl?  get amp  => null;                // external amp TDA7851 enable/standby
  Equalizer?   get eq   => null;                // com.qf.soundeffect / wDSP: bands + presets
  FaderBalance? get fader => null;              // front/rear + L/R
  TunerControl? get tuner => null;              // TDA7708 FM/AM/RDS, only when channel is fm/am
}
enum AudioChannel { fm, am, androidMedia, aux, bluetooth }
abstract class AmpControl    { Future<void> setEnabled(bool on); bool get isExternal; }
abstract class Equalizer     { List<int> get bandCentersHz; Future<void> setBand(int i, double gainDb);
                               List<String> get presets; Future<void> applyPreset(String name); }
abstract class FaderBalance  { Future<void> setFader(double frontRear); Future<void> setBalance(double leftRight); }
abstract class TunerControl  { Future<void> seek({required bool up}); Future<void> tuneKhz(int khz); }

// ======== concrete units (apps/cart_dash/lib/src/head_unit/units/*.dart) ========
// K706HeadUnit takes a small config struct for the DATA-ish bits so a QF005
// sibling is a different config literal, not a copy-pasted class:
//   const K706Config({ display, ftdiVid, ftdiPid, baud, launcherProp,
//     launcherBroadcast, homeActivity, factoryCodes, audioChannelMap, ... });
// It overrides: display, drawsOwnStatusBar=>true, applyImmersive, expectsLive*,
//   controllerTransport()=>usbSerialConnector, locationSourceFactory()=>AndroidLocationSource.new,
//   mediaSource()=>QfMediaSource, wifi()=>AndroidWifiSource, launcher()=>QfLauncherTakeover,
//   hiddenMenu()=>K706FactoryMenu; audio()/bootArtwork() stay null until their RE lands.
// GenericAndroidHeadUnit: drawsOwnStatusBar=>false, display from runtime MediaQuery,
//   locationSourceFactory()=>AndroidLocationSource.new, mediaSource()=>AndroidMediaSessionSource,
//   controllerTransport() ONLY if an FTDI cable is actually present (probe), NO qf launcher/boot/audio/wifi.
// MacDevHeadUnit: display=kHeadUnitSize mirror, everything else null/no-op, expectsLive*=false => sim everywhere.
```

## Selection

RESOLVE ONCE, near the top of main() immediately after DashSettings.load and BEFORE any backend/service is built, so a single resolved HeadUnit drives every decision that is a Platform.isAndroid ternary today (main.dart:49/53/83-95/100-104/126/129/154). Signature: `Future<HeadUnit> resolveHeadUnit({required String? overrideId, HeadUnitChannel? channel, List<UnitMatcherSet> registry = kUnitRegistry})`.

ORDER:
1. HOST SHORT-CIRCUIT: `if (kIsWeb || !Platform.isAndroid) return MacDevHeadUnit(...);` — no channel call, so NO reflection ever runs on Mac/web/test. This is the explicit 'Generic/none' dev unit, replacing the implicit isAndroid==false fall-through.
2. READ IDENTITY (Android only): a new `cartdash/headunit` MethodChannel `identity()` returns Build.MODEL/MANUFACTURER/FINGERPRINT/SDK_INT + a FIXED getprop allowlist (ro.build.fingerprint, ro.qf.platform, ro.board.platform, ro.boot.hardware.revision, persist.sys.qf.product.name, persist.sys.qf.launcher) read via the SAME android.os.SystemProperties.get reflection already proven in QfBluetoothChannel.kt:162-170. All read-only. Build it once into an IdentitySnapshot.
3. MANUAL OVERRIDE WINS: if `settings.headUnitId != null` and names a known unit, construct that subclass directly (mirrors how `settings.sources ?? fromEnv` already wins at main.dart:108). Lets the owner force 'k706' on a bench or 'generic-android' to disable the QF paths. An unknown/stale id is ignored and falls through to auto-detect (resilient like settings.sources) so a removed unit never bricks selection.
4. AUTO-DETECT by weighted matcher score (Design 1's data mechanism): each registry entry carries a List<UnitMatcher> scored by summed weight against the snapshot. K706 keys on the STRONGEST tells and tolerates 2022-vs-2024 firmware drift: presence of ANY ro.qf.* / persist.sys.qf.* prop OR ro.boot.hardware.revision=='QF001' (weight 3), ro.qf.platform=='7862' (3), fingerprint contains 'ROCO/K706' (2), ro.board.platform=='ums512' (1). DELIBERATELY NOT ro.product.manufacturer=='ROCO' (the real getprop dump shows 'mid'; ROCO is only the fingerprint brand slot). Highest score above a small threshold wins.
5. FALLBACK: no match above threshold -> GenericAndroidHeadUnit (never silently assume K706; an unknown tablet must not try the FTDI cable or com.qf broadcasts).

PERSISTENCE: add `String? _headUnitId` to DashSettings exactly like the existing nullable `SourceConfig? _sources` — getter/setter calling `_changed()`, serialized as `'headUnitId'` in _toJson/_fromJson (verified at settings.dart:43,145-187), null = auto-detect, same try/catch-ignore resilience (so an unreadable value degrades to auto). SETTINGS UI: a new 'Head unit' section in settings_app.dart following the _SourcesSection draft+Apply pattern (387-474): shows the auto-detected id, the raw identity (model/fingerprint/qf props) as an 'About this unit' panel for the reversing work, and a dropdown [Auto | ROCO K706 | Generic Android | Dev host]; on change it writes settings.headUnitId then prompts 'Restart to apply'. A restart re-runs resolveHeadUnit and rebuilds cleanly — far lower risk than live re-injection through DashController.applySources. The resolved unit is also held on DashController and exposed via DashScope/context.dash so panes can capability-gate themselves.

## Capabilities

- display: DisplayMetrics (logicalSize, devicePixelRatio, refreshHz, hwRotation, safeInsets, letterboxToCanvas) — config, every unit has one
- drawsOwnStatusBar + applyImmersive() — SystemUiMode.immersiveSticky takeover (was main.dart:53)
- expectsLiveController / expectsLiveCharger / expectsGnss — source-defaults policy (was the Platform.isAndroid onDeviceDefaults at main.dart:83,100)
- controllerTransport() -> SerialConnector? — K706 FTDI-over-USB-host (VID 0x0403/PID 0x6001, 38400 8N1); null => sim; read-only guarantee stays in the transport, not here
- locationSourceFactory() -> LocationSource Function()? — head unit GNSS via geolocator; null/sim otherwise
- mediaSource() -> MediaSource? — K706 QF broadcast stack; Generic a MediaSession impl; null -> NoMediaSource
- wifi() -> WifiSource? — K706 legacy WifiManager (requires targetSdk<=28); null when app-managed Wi-Fi unavailable
- launcher() -> LauncherTakeover? — SET_LAUNCHER broadcast first, setprop/set-home-activity fallbacks, restoreStock() mandatory
- audio() -> AudioCapability? — vendor DSP/amp/EQ/fader/tuner via mcu_service binder; the ONLY write path; nullable sub-features for incremental RE (owner's interest)
- bootArtwork() -> BootArtwork? — root-gated boot animation/splash, default OFF, unverified paths
- hiddenMenu() -> HiddenMenu? — per-unit factory-code table; destructive 22558800 quarantined
- identity (HeadUnitIdentity) — Build.* + getprop snapshot for detection and the Settings 'About this unit' panel

## Layering and purity

cart_core stays PURE Dart and untouched — its purity is both test-enforced (packages/cart_core/test/import_boundary_test.dart) and convention-enforced (no Flutter; CartAssets fed via a read() closure). The ENTIRE HeadUnit layer lives in the app at apps/cart_dash/lib/src/head_unit/ (head_unit.dart, resolver.dart, units/*.dart, capability contract files), mirroring the existing media/ wifi/ controller/ dirs. All Android/reflection/SystemChrome/getprop/setprop/broadcast/mcu_service code sits behind MethodChannels in the Kotlin app layer — HeadUnitChannel.kt now, AudioChannel.kt/qfplatform later — registered in MainActivity.configureFlutterEngine beside WifiChannel/QfBluetoothChannel, reusing the android.os.SystemProperties.get reflection helper. The ONLY things that cross into cart_core are the SAME opaque connectors it already accepts: controllerTransport() returns a cart_core SerialConnector (built in the app around the usb_serial plugin) and locationSourceFactory() returns a LocationSource factory — both flow through the existing CoreBackend.create(serialConnector:/location:) injection via makeBackend (verified at main.dart:142-156, cart_core.dart:157-174). The HeadUnit DECIDES which connector to pass; it is never itself a cart_core parameter type and adds no plugin import to core. Behavior capabilities (media, wifi, audio, immersive, launcher, boot, display, hidden-menu) never reach cart_core; they are injected into DashController (like media/wifi today) or applied in main()/app.dart. The HeadUnit interface types are pure (Size/EdgeInsets from dart:ui, as CartProfile already does) so it compiles on Mac/test, and MacDevHeadUnit resolves with NO channel call so reflection never runs off-device. HeadUnit is kept SEPARATE from CartProfile: CartProfile models the CART (data/JSON, body/pack/map) and HeadUnit models the HARDWARE (behavior/code); both are injected at main.dart but stay independent because a cart can move between units. If the layer ever needed cross-project reuse it would become a Flutter package like cart_ble, never part of cart_core — but 'BM2 is BM2' means no reuse driver exists, so it stays an app-layer directory with no shared package or descriptor format.

## First slice (no behaviour change on the K706)

1. Create apps/cart_dash/lib/src/head_unit/ mirroring media/ wifi/ controller/: head_unit.dart (the abstract HeadUnit base + DisplayMetrics + HeadUnitIdentity + the capability contract stubs), resolver.dart, and units/{k706,generic_android,mac_dev}.dart. Pure Dart (dart:ui + Flutter + the opaque SerialConnector type only) so it compiles on Mac/test.
2. Add the native identity read: HeadUnitChannel.kt registered in MainActivity.configureFlutterEngine beside WifiChannel/QfBluetoothChannel, exposing one read-only identity() method (Build.* + a FIXED getprop allowlist via the android.os.SystemProperties.get reflection copied from QfBluetoothChannel.kt:162-170). Dart wrapper HeadUnitChannel follows the qf_media.dart/android_wifi.dart MethodChannel shape. NO setprop/broadcast writes in this slice.
3. Write UnitMatcher + IdentitySnapshot (Design 1 data) and kUnitRegistry with K706/Generic/MacDev matcher sets; add a pure unit test that feeds synthetic snapshots (the real 2024 QF001 dump + a minimal ro.qf.* snapshot) and asserts K706 wins, an unknown Android snapshot -> Generic, and Mac host -> MacDev — no device needed.
4. Implement K706HeadUnit so each accessor returns EXACTLY what main.dart hardcodes today: display=kHeadUnitSize/dpr1.0, drawsOwnStatusBar=true, applyImmersive()=>SystemChrome.setEnabledSystemUIMode(immersiveSticky), expectsLiveController/Charger/Gnss=true, controllerTransport()=>usbSerialConnector (the existing const, unchanged), locationSourceFactory()=>AndroidLocationSource.new, mediaSource()=>QfMediaSource(), wifi()=>AndroidWifiSource(). launcher()/audio()/bootArtwork()/hiddenMenu() stay null for now. Give it a K706Config struct holding the data-ish bits (display, VID/PID, baud) even though they are not yet parameterized elsewhere.
5. Implement MacDevHeadUnit (display=kHeadUnitSize mirror, everything else null/no-op, expectsLive*=false) and GenericAndroidHeadUnit (drawsOwnStatusBar=false, runtime display, AndroidLocationSource, MediaSession media deferred to null initially, NO qf paths, controllerTransport() probe-gated) — Generic can return null/standard-only where its real impls don't exist yet.
6. Add resolveHeadUnit(overrideId, channel) with the 5-step order (host short-circuit -> identity -> override -> weighted match -> Generic fallback). MacDev/web short-circuit before any channel call.
7. Add String? _headUnitId to DashSettings (getter/setter -> _changed(), serialize 'headUnitId' in _toJson/_fromJson at settings.dart:145-187, null=auto, try/catch-ignore like _sources). No UI yet — just the field.
8. Rewire main(): after DashSettings.load, `final unit = await resolveHeadUnit(overrideId: settings.headUnitId, channel: ...);`. Replace the ternaries with unit calls: immersive via `await unit.applyImmersive()` (L53-55); liveGps via `unit.expectsGnss` (L83-85); location via `unit.locationSourceFactory()` into makeBackend (L95); onDeviceDefaults gated on `unit.expectsLiveController/Charger` instead of Platform.isAndroid (L100-104); media `unit.mediaSource() ?? NoMediaSource()` (L126); wifi `unit.wifi()` (L129). makeBackend takes `serialConnector: unit.controllerTransport()` instead of the hardcoded const (L154). Net behavior on the K706 is byte-for-byte identical because K706HeadUnit returns the same objects; on Mac it resolves to MacDev which reproduces today's else-branch.
9. Feed display from the unit: HeadUnitFrame reads unit.display.logicalSize/dpr instead of the kHeadUnitSize const, and kHeadUnitWindow (the Mac window) is built from the resolved unit's display rather than the const. Keep kHeadUnitSize as the K706/MacDev default value so the rendered result is unchanged.
10. Hold the resolved unit on DashController (constructor param + getter) and expose via DashScope/context.dash, so later panes and the Settings 'Head unit' page can read it. Run the full existing test suite + import_boundary_test (must stay green: cart_core untouched) and launch on Mac to confirm identical framing; this closes the no-behavior-change slice.

## Roadmap

- Settings 'Head unit' page: the Auto/K706/Generic/Dev override dropdown + 'About this unit' raw-identity panel (model/fingerprint/ro.qf.* props) for the reversing work, draft+Apply + 'Restart to apply' prompt, modeled on _SourcesSection (settings_app.dart:387-474).
- Launcher takeover: QfLauncherTakeover behind a cartdash/qfplatform channel — SET_LAUNCHER broadcast first (no root), setprop persist.sys.qf.launcher / `cmd package set-home-activity` fallbacks; takeOver() saves the current vendor launcher (cmd package resolve-activity) BEFORE changing anything; Kotlin-side crash-loop guard (restore stock after 3 crashes/60s); Settings 'Restore stock launcher' button -> launcher().restoreStock(); add the app to the factory sleep whitelist. Ship behind an explicit toggle, OFF by default.
- Audio/EQ (owner's interest): QfAudio AudioCapability behind an AudioChannel.kt over the mcu_service binder (android.qf.mcu.IMcuManager via ServiceManager.getService + reflection) — land listen-first + setMuted/setVolume/setChannel (channel 2=FM, 4=Android media) with writesAllowed defaulting false; add amp()/eq()/fader()/tuner() sub-objects incrementally as each is confirmed on-device (com.qf.soundeffect / wDSP for EQ, TDA7851 amp enable, TDA7708 tuner). Register an 'Audio' AppEntry in builtInApps() only when unit.audio()!=null; each pane section gates on the matching sub-object being non-null.
- Generic Android MediaSession MediaProvider so a non-QF Android unit gets real media instead of null; and FTDI-cable probe for GenericAndroidUnit.controllerTransport().
- More units as config/subclasses: QF005 sibling (ro.qf.platform '8581', different display + FTDI/launcher/audio config) as a K706Config variant or thin subclass; add one registry matcher set + one dropdown entry, no core change.
- Boot artwork: BootArtwork behind cartdash/qfplatform, root-gated, default OFF, verified on-device first (720x1280 BMP rotated 90; /great/bootanimation.zip + ctl.start=update_bootlogo treated as unverified until confirmed). Register a boot-art AppEntry only when unit.bootArtwork()!=null.
- Hidden/factory-menu helper: HiddenMenu service page from the per-unit code table; destructive 22558800 omitted or behind a hard double-confirm, never in an auto-run path.
- Per-unit DisplayMetrics refinement (refreshHz, safeInsets, vendor-navbar handling where immersiveSticky is ignored) once measured on the physical unit.

## Constraints

READ-ONLY toward controller/charger: unchanged. controllerTransport() only selects WHICH opaque SerialConnector to pass; the read-only guarantee (assertReadOnlyFrame in usb_serial_link.dart:113, and ChargerCommandGate behind ConfirmedIntent) stays IN the transport and is never routed through a unit capability. The HeadUnit's write capabilities (launcher setprop/broadcast, boot-art partition, audio mcu_service) target the head unit's OWN firmware — a deliberately separate trust boundary — and are physically distinct objects from the controller/charger transports; audio is additionally gated by writesAllowed=false + listen-first-then-one-harmless-command (mute/volume) before any EQ/amp write. BM2 INDEPENDENCE: the whole layer is self-contained in apps/cart_dash/lib/src/head_unit/ with zero shared cross-project package or descriptor format; no BattleMesh coupling is introduced, and any future packaging would be a Flutter package (like cart_ble), never cart_core. MAC/DEV DEGRADATION: MacDevHeadUnit is a first-class explicit unit (not an isAndroid==false fall-through) returning everything null/no-op with sim source defaults and a display the Mac window mirrors; resolveHeadUnit short-circuits to it before any channel call so no reflection runs on Mac/web/test. GenericAndroidHeadUnit is the explicit fallback so an unknown tablet never opens the FTDI cable or fires com.qf broadcasts (fixing today's latent bug). targetSdk-28/Wi-Fi CAVEAT: documented as a BUILD-time, whole-APK constraint the runtime abstraction cannot toggle — wifi() only GATES whether the Wi-Fi pane is shown; the legacy WifiManager join silently stops working if the APK is ever retargeted, so a true Generic build is a separate build variant, not a runtime capability. Unverified external RE (persist.sys.new_set_launcher, sys.qf.sound.channel/sound_channel_gain, /great boot paths) is held as inert config/null capabilities until confirmed on this physical unit.

## Open questions

- Restart-to-apply vs live re-resolve on a manual unit override: is prompting for an app restart acceptable UX, or do you want DashController.applySources extended to hot-swap media/wifi/sources when the unit changes? (Restart is far lower risk and is my recommendation.)
- The physical eBay unit is a 2022 S6 build (System Version QF001_20220803) but the authoritative getprop dump is a 2024 QF001 — can you run `adb shell getprop` on YOUR unit so we tune the matcher weights/threshold and the getprop allowlist to what actually exists on it?
- Launcher takeover is the single biggest operational risk (only recovery is wireless ADB :9876). Confirm you want it OFF by default behind an explicit opt-in with the Kotlin crash-loop guard + 'Restore stock launcher' before it ships, and that we save the vendor launcher via resolve-activity first.
- Audio is the only write path: do you want the first audio slice limited strictly to listen + mute/volume (writesAllowed gated) until EQ/amp/fader are each confirmed, and should the Audio pane appear at all before any control is verified?
- Confirm the mcu_service binder (android.qf.mcu.IMcuManager, RPC_SetChannel 2=FM/4=Android, RPC_SetVolume, RPC_SetVolumeMute) resolves on your unit, and whether com.qf.soundeffect is the right surface for EQ vs the wDSP FOSS replacement.
- Boot artwork needs root+remount and writes a boot-time partition; do you have root/adb-remount on this unit, and do you want it in scope at all or deferred indefinitely?
- Factory-code tables differ between sources (only 22558800 wipe is common). Do you want a HiddenMenu helper at all, and if so, should 22558800 be omitted entirely or kept behind a hard double-confirm?
- Generic Android media: should GenericAndroidHeadUnit ship a real Android MediaSession source now, or return null (NoMediaSource) until a non-K706 unit actually exists?
- Should the 'About this unit' raw-identity panel (full getprop snapshot) be always visible in Settings, or behind the existing developer/5-tap gesture, given it exposes firmware internals?

### Answered on the unit (2026-10-26)

- getprop on the actual unit: `ro.product.manufacturer=mid`, `ro.product.brand=ROCO`, `ro.product.model=K706`, `ro.board.platform=ums512`, `ro.boot.hardware.revision=QF001`, `persist.sys.qf.product.name=jitu2`, `ro.qf.platform=7862`, `ro.build.display.id=QF001.20260720.114610`. So match on ro.qf.* / QF001 / platform, not manufacturer.
- `service check mcu_service` → found.
- Root: the adb shell is already root (`u:r:su:s0`).

## Owner decisions (2026-10-26)

- **The head unit is auto-detected and NOT user-settable.** Drop the Settings override from the
  design above; show the detected unit read-only (an "About this unit" panel). A developer-only
  override (e.g. a `--dart-define`) is fine for bench testing, never in the UI.
- **Three layers:** head unit profile (auto-detected; ILL, radio/tuner, amp/EQ, USB-host serial
  support, BT/media, launcher, boot art, reverse cam, sleep whitelist, display) · controller model
  data (`excar_tables`, chosen by the controller's GETINFO identity) · **cart profile**
  (`assets/cart/cart_profile.json`, extended with expected controller identity, input map, light
  sources, relay channels, charger). The wizard writes the cart profile's input map.
- Hardware choices like Data sources become developer-only; normal operation derives from the
  detected hardware and the cart profile.

## Slice 1 built (2026-10-26)

Built in `apps/cart_dash/lib/src/head_unit/` (`head_unit.dart`, `resolver.dart`,
`units/{qf,generic_android,mac_dev}.dart`) and `HeadUnitChannel.kt`. main.dart has no
`Platform.isAndroid` check left: `final unit = await resolveHeadUnit();` then
`unit.takeScreen()`, `unit.defaultSources`, `unit.controllerTransport()` (into
`makeBackend(serial:)`), `unit.locationSourceFactory()`, `unit.mediaSource()`, `unit.wifi()`.
The unit is held on `DashController.headUnit` and shown read-only in Settings › About.

How it differs from the slice above:

- **Platform family, not one-off units** (owner, 2026-10-26): the QF firmware (com.qf.* apps,
  `mcu_service`, `ro.qf.*` / `persist.sys.qf.*`, QF00x revisions, usually Unisoc UMS512 /
  `ro.qf.platform` 7862) ships under many brands. So the unit is `QfHeadUnit` (platform id
  `qf`), detected by QF signals only (any QF prop, `mcu_service`, `com.qf.framework`, a
  `QF…` hardware revision; threshold 3), and it owns everything QF-generic: QF media and
  volume, Wi-Fi, immersive, live source defaults, the FTDI cable, and the GPS re-request quirk
  of the Unisoc location service. A `QfModel` entry adds only model data (name, screen size,
  later harness/pinout); `k706` is the one entry today, matched on `ro.product.model` /
  fingerprint. An unknown QF unit gets the whole platform as model `unknown` with a run-time
  display. There is no `K706HeadUnit` class; nothing QF-generic is named K706.
- **No override in Settings / DashSettings** (owner decision): step 7 is skipped. The only
  override is developer-only, `--dart-define=HEAD_UNIT=qf|generic-android|mac-dev`, honoured
  on Android.
- **Identity** also reports which of a fixed list of services (`mcu_service`, via
  `ServiceManager.checkService`) and packages (`com.qf.framework`) exist. Still read-only.
- **GPS re-request is a unit setting:** `AndroidLocationSource(rerequestAfter:)` sends
  `{rerequestAfterMs: n}` as the `cartdash/location` listen argument; LocationChannel.kt runs
  its watchdog and the on-resume re-request only when it is set. QF: 10 s. Generic Android:
  none (one plain request).
- **Volume:** `HeadUnitVolume` / `VolumeReading` moved to `media/head_unit_volume.dart`;
  `HeadUnit.volume()` is the capability, and `QfMediaSource` no longer creates a `QfVolume`
  itself (the QF unit passes one in).
- **Generic Android** defaults to the simulator (spec), keeps immersive and the plain GPS
  request, and offers the FTDI cable only if the live controller is chosen in Data sources.
  The Mac dev host has no controller transport, so `excar: live` there is a readable error.
- **Not done in this slice:** step 9 (`HeadUnitFrame`/Mac window from the unit's display;
  `QfModel.screenSize` is recorded but not yet consumed), the capability stubs (launcher,
  audio, boot art, hidden menu), and the other `Platform.isAndroid` checks outside main.dart
  (`adb_keeper.dart`, `system_time.dart`, `screen_brightness.dart`, `input_mapping_page.dart`,
  `recorder_page.dart`).

