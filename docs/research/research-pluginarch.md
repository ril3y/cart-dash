# Plugin architecture for a Flutter Android HOME launcher (cart dash)

Date: 2026-10-17. Research only, no product code written.

## TL;DR recommendation

Use a **hybrid of two tiers, with one hard boundary** in the middle:

1. **Tier 0, the trusted core (compile-time Dart, option e).** This holds the launcher shell, the EXCAR telemetry driver, the Lester BLE driver (reused from `packages/lester_*`), the "Vehicle Bus" capability broker, and first-party "built-in apps" (Drive, Charging, Battery, Media). These live in a monorepo as Dart packages and are enabled or disabled through a manifest/registry. It is fast, AOT-compiled, and has full Flutter.
2. **Tier 1, drop-in mini apps.** Each one is a **folder or zip with `manifest.json` + an `.rfw` UI blob (+ optional sandboxed script)** that renders inside the launcher via **Remote Flutter Widgets (option b)**. It is backed by a host-defined widget catalog (Tesla-style tiles, gauges, cards) and a **read-only, permission-checked capability API**. Logic beyond declarative UI comes later from an interpreter that has no I/O by default: **dart_eval** (its default permissions deny fs/net/process) or a **QuickJS** context (flutter_js) where the host defines every function the script can call.
3. **Escape hatch for "real" third-party/heavy apps:** ordinary **APKs (option a)** that the launcher discovers through a custom intent action plus `<meta-data>`, launches full-screen, and optionally shows as **AppWidgets** on the home grid. They get **no** vehicle access except through a signature-protected, read-only `ContentProvider`/bound service if we choose to publish one.

**WebView mini apps (option c)** stay a possible later addition for things like a web radio UI. They are not the primary path, because system WebView memory and startup cost hurts on a 2-4 GB Unisoc head unit, and the "Tesla feel" is harder to keep consistent there.

**The non-negotiable boundary.** No mini app in any tier ever gets a handle to `ChargerClient`, `ChargerTransport`, the FreeMASTER client, or any write path. Tier 1 and Tier 2 code can only see a `VehicleReadApi` facade whose surface has *no* methods that write. The write-capable charger actions (start/stop/equalize, clock, ID label) stay inside Tier 0 first-party screens with explicit confirmation. The EXCAR side has no writes at all.

Why this split: Flutter release builds are AOT and cannot load new Dart machine code at runtime. Deferred components only load code that was built into the same AAB (see below). So "drop a folder in and it appears" has to mean **data + interpreted logic**, not new compiled Dart. RFW is first-party (flutter.dev), pure Dart, and runs identically on macOS and Android. That gives the drop-in story the best Mac dev ergonomics and the cleanest sandbox.

---

## 0. Ground truth that constrains every option

| Constraint | Evidence |
|---|---|
| Release Flutter = AOT; no runtime Dart loading | Deferred components "must build the entire app and upload that app as a single Android App Bundle"; "Flutter doesn't support dispatching partial updates without re-uploading new Android App Bundles" ([docs.flutter.dev/perf/deferred-components](https://docs.flutter.dev/perf/deferred-components)). Loading units come from `gen_snapshot` at build time. The default delivery path is Play Feature Delivery (`PlayStoreDeferredComponentManager`); a custom `DeferredComponentManager` is possible but undocumented. **Verdict: not a plugin mechanism.** |
| Existing charger code is transport-abstracted and pure Dart | `packages/lester_protocol/lib/src/transport.dart:12` `abstract interface class ChargerTransport` (connect / write / responses / heartbeats); `lester_protocol/lib/src/sim/simulated_charger.dart` exists. This makes a Mac build with a simulator or replay transport straightforward. |
| `ChargerClient` exposes dangerous methods | `packages/lester_protocol/lib/src/charger_client.dart`: `raw()` (:39), `setField` (:63), `save` (:82), `batteryProfile(int slot)` (:311, so fn 36 index>=1 is reachable), `writeBatteryProfileRaw` (:333), `writeSystemProfileRaw` (:339), `resetCharger` (:361), `command()` (:376). **Mini apps must never be handed this object, nor anything that can reach it.** |
| BLE plugin is mobile-only | `app/pubspec.yaml` uses `flutter_reactive_ble: ^5.4.2` (Android/iOS only, no macOS). There is no `app/macos/` runner today. On the Mac you need either a sim/replay `ChargerTransport` or a second transport on a macOS-capable plugin (e.g. flutter_blue_plus / universal_ble). That is an open question, see below. |
| Head unit specs unknown | The eBay listing 364588508619 returned HTTP 403 to fetch, so I could not confirm SoC, RAM, resolution or Android version. Typical units in this class are Unisoc UIS7862/UIS8581 (FYT/TS10 family), 2-8 GB RAM, Android 10-13, 1024x600 / 1280x720 / 1280x800 / 2000x1200 panels ([android-headunits.com](https://android-headunits.com/the-fastest-android-headunit_2022/)). **Action:** read `adb shell getprop`, `wm size`, `wm density` on the unit, then pin the Mac window to the same logical size. |

---

## 1. Option-by-option comparison

### (a) Mini apps as separate APKs (intent filters + metadata)

**Mechanism**
- Each mini app is a normal APK with an activity carrying a custom action, e.g. `<action android:name="dev.cartdash.action.MINI_APP"/>` plus `<meta-data android:name="dev.cartdash.miniapp" android:resource="@xml/miniapp"/>` (icon, tile size, required capabilities).
- The launcher finds them with `PackageManager.queryIntentActivities(...)`. On Android 11+ it must declare visibility: `<queries><intent><action android:name="dev.cartdash.action.MINI_APP"/></intent></queries>` ([package visibility](https://developer.android.com/training/package-visibility/declaring)). This is narrower than `QUERY_ALL_PACKAGES`.
- For the general app drawer (Spotify, Maps, vendor radio), the standard `MAIN`/`LAUNCHER` query works. In Flutter, [`installed_apps`](https://pub.dev/documentation/installed_apps/latest/) has `startApp(packageName)`, and [`flutter_device_apps`](https://pub.dev/documentation/flutter_device_apps/latest/) covers listing.
- **Embedding:** Android does not let a normal app embed another app's Activity. `ActivityView`/`TaskView` are hidden/system-only. The realistic embed is an **AppWidget**: the launcher acts as an `AppWidgetHost` and shows `AppWidgetHostView` through a Flutter PlatformView. This is exactly how stock launchers show third-party tiles (Android `AppWidgetHost` API). The UI is RemoteViews, so it is limited and not "Tesla-styled".

**Install from folder.** Drop `.apk` files in `/sdcard/CartDash/apps/`. The launcher installs them via `PackageInstaller` sessions, which need `REQUEST_INSTALL_PACKAGES` plus the user enabling "Install unknown apps" for the launcher. Each install shows a system confirmation (`STATUS_PENDING_USER_ACTION`). Silent *updates* (`USER_ACTION_NOT_REQUIRED`, API 31+) are possible only when we are the installer of record and no new permissions are added ([PackageInstaller](https://developer.android.com/reference/android/content/pm/PackageInstaller)). Silent first installs need system/priv-app or device owner.

**App store.** This is the most "real". The store is a list of APK URLs plus SHA-256 and signer cert, and the launcher downloads, verifies and calls `PackageInstaller`. Enable/disable is a launcher-side hide list. True `setApplicationEnabledSetting` on another package needs system privilege.

**Sandboxing.** It has the strongest OS isolation (separate UID). The vehicle API would be a `ContentProvider` or bound `Service` in the launcher, guarded by a custom permission with `protectionLevel="signature"`, so only APKs signed with *our* key can bind. The interface exposes read-only streams only, so a mini app physically cannot write to the controller or charger. BLE is the catch: any APK with `BLUETOOTH_CONNECT` could talk to the Lester charger directly and bypass us. The OS sandbox does not protect the *vehicle*; only code review of what we install does.

**Performance.** Each mini app is a full process. If each one is Flutter, every APK carries its own ~5-10 MB engine plus a Dart heap, and a cold start takes 1-2 s on a UIS7862. Switching between apps is task switching, not an in-dash card. This is the worst fit for "everything is a tile on one Tesla-like screen".

**Mac ergonomics.** Poor. It cannot run on macOS at all and needs an emulator or the unit. There are N Gradle builds and a signing story.

**Verdict.** Keep this for third-party/vendor apps and the occasional heavy app (nav, a camera viewer). It is not the drop-in mini-app format.

### (b) Remote Flutter Widgets (rfw) / server-driven UI + capability API

**Mechanism.** [`rfw` 1.1.4](https://pub.dev/packages/rfw) (publisher flutter.dev).
- Remote widget libraries ship as `.rfw` binary (or `.rfwtxt` text for dev) and compose **local widget libraries** that the host registers in Dart. That means our catalog: `TeslaTile`, `ArcGauge`, `BatteryBar`, `MapCard`, `ImageAsset`, `Sparkline`, and the core/material widgets.
- Data flows in through `DynamicContent`. Interactions come back as named **events** via `RemoteWidget.onEvent`, and the host decides what to do with them.
- Limits: rfw "cannot create new widgets", and it is not suited to custom painters or page transitions (so gauges must be host widgets). It has no code execution of its own; the page suggests pairing with an interpreter/wasm for logic. The authors consider it "relatively stable" with best-effort format compatibility.

**Install from folder.** This is a natural fit. Example folder:

```
apps/
  tire-pressure/
    manifest.json        # id, name, version, icon, entry, capabilities: ["vehicle.speed.read","battery.read"]
    ui.rfw               # compiled with encodeLibraryBlob (or ui.rfwtxt in dev)
    assets/*.webp        # ComfyUI-generated art
    logic.evc|logic.js   # optional, see (d)
```

The launcher watches the directory (app-private `getExternalFilesDir()/apps`, or a USB stick imported via SAF). It validates the manifest and renders the app. Hot reload on Mac is trivial: watch the `.rfwtxt`, re-parse, re-render.

**App store.** A static JSON index (GitHub Pages / a NAS) lists zip URL + sha256 + signature (ed25519). The launcher downloads, verifies the signature against a pinned public key, unzips into `apps/`, and records `enabled: true/false` in local storage. No Android installer and no "unknown sources" prompt are involved, because it is data, not an APK.

**Sandboxing.** This is the strongest *vehicle* safety of all options. A mini app can only:
- read keys that the host puts into its `DynamicContent`, filtered by granted capabilities, and
- emit events that the host maps through an allowlist (`navigate`, `openApp`, `setPref`, `media.playPause`, ...).

No event name maps to a charger or controller write, because the mapping table is compiled Dart in Tier 0. The mini app has no network, file or BLE access unless the host exposes it.

**Performance.** The rfw runtime is a widget-tree interpreter in the same isolate. Decoding the binary is fast, and render cost ≈ the equivalent native widgets plus argument decoding. The page admits "some known theoretical performance limitations" with no production reports. For telemetry at 10-20 Hz, update only the changed `DynamicContent` keys. Heavy animated gauges should be host widgets (CustomPainter), which rfw instantiates by name.

**Mac ergonomics.** This is the best option. It is pure Dart and identical on macOS and Android, and authors only need a text editor.

**Verdict.** **Primary drop-in format.** It is the right shape for Tesla-style "cards": a strong first-party visual language through the host widget catalog, with community or user tiles that cannot break the look or the cart.

### (c) WebView / HTML+JS mini apps with a JS bridge

**Mechanism.** [`webview_flutter`](https://pub.dev/packages/webview_flutter) uses the system `android.webkit.WebView` (min SDK 24) and WKWebView on macOS. `addJavaScriptChannel` gives a postMessage-style bridge, and the host answers with `runJavaScript`. Alternatives are `flutter_inappwebview`, or a local `HttpServer` + `file://` assets.

**Install from folder.** Easy. Each folder holds `index.html` + `manifest.json`.

**App store.** Same zip+signature model as (b).

**Sandboxing.** It is reasonable when done carefully:
- Load from a custom scheme or `file://` with network blocked (intercept navigation, and use no `INTERNET` unless the manifest declares it).
- Expose only a JSON-RPC bridge with a per-app capability check in Dart.

Risks are the larger attack surface (a full browser engine), apps fetching remote JS, and the fact that the bridge must validate every message. The vehicle safety guarantee is the same as (b) if the bridge has no write verbs.

**Performance.** This is the weak spot on a head unit. Each WebView is a Chromium renderer, roughly tens of MB of RSS and hundreds of ms to first paint. Android WebView is a hybrid-composed PlatformView in Flutter, which costs extra compositing and has historically had jank and input quirks. Several live tiles at once would be heavy, and Head-unit WebView versions are often stale (vendors rarely update `com.google.android.webview`).

**Mac ergonomics.** Good. Authors can use any web tooling and a browser for dev.

**Verdict.** Optional later tier for "web-native" apps (a radio stream UI, a weather page). Do not use it for the dashboard tiles.

### (d) Embedded scripting (Lua / hetu_script / dart_eval / JS)

These add logic to (b) rather than standing alone.

| Engine | Package | Notes |
|---|---|---|
| **dart_eval / flutter_eval** | [dart_eval 0.8.5](https://pub.dev/packages/dart_eval) | Compiles Dart to `.evc` bytecode, which the `Runtime` loads. It is "roughly 10-50x slower than native AOT", but UI time is mostly the framework. **Sandboxed by default: fs/network/process blocked until `runtime.grant(...)`**, and custom `Permission`s are supported. Missing language features include generators, extension methods, mixins, late, isolates and switch expressions. `flutter_eval` can even build widgets, but it is less mature than rfw. Same language as the rest of the codebase. |
| **QuickJS** | [flutter_js](https://pub.dev/documentation/flutter_js/latest/) | QuickJS via FFI on Android, JavaScriptCore on iOS/macOS, so the engine *differs* between Mac and Android, which is a test-gap risk. It is synchronous FFI with `onMessage` for Dart callbacks. The context has only what you inject. Disable its xhr/fetch shims for a no-network sandbox. [quickjs_engine](https://pub.dev/documentation/quickjs_engine/latest/) is a fork on QuickJS-NG. A memory limit and interrupt handler are available in QuickJS itself. Maintenance of flutter_js is slow. |
| **hetu_script** | [hetu_script](https://pub.dev/documentation/hetu_script/latest/) | A pure-Dart TS/Kotlin-like scripting language aimed at "hotfix and scripting" for Flutter apps and games, with easy Dart<->script binding. There is no permission model of its own (you only bind what you expose), and the pub listing and docs versions disagree (0.4.2 vs 0.6.4). The community is small. |
| **Lua** | [lua_dardo](https://pub.dev/documentation/lua_dardo/latest/) (pure-Dart Lua 5.3, ~100 downloads), [luavm](https://pub.dev/packages/luavm) (Lua 5.4.1 over platform channels), [flutter_embed_lua](https://pub.dev/documentation/flutter_embed_lua/latest/) (FFI, 0.0.2) | All are immature. Native Lua is fast and easy to sandbox (no `io`/`os` libs), but no package is production-grade. Platform-channel luavm adds latency per call. |

**Install/store** is the same as (b): the script ships in the app folder.

**Sandboxing.** Interpreters only see what the host binds. dart_eval adds an explicit permission system on top. That makes all of these as safe as (b) if the binding surface is read-only.

**Performance.** Fine for glue logic: formatting, thresholds, small state machines on 10 Hz data. Not fine for per-frame drawing.

**Mac ergonomics.** dart_eval, hetu and lua_dardo are pure Dart and identical everywhere. flutter_js has an engine split.

**Verdict.** Pair rfw with **dart_eval** (same language, built-in permissions, pure Dart) as the optional `logic.evc`. Keep QuickJS as the fallback if authoring in JS matters more.

### (e) Compile-time plugins in a monorepo with enable/disable

**Mechanism.** Each feature is a Dart package (`apps/drive`, `apps/charging`, `apps/battery_checkup`, `apps/media`) that implements a `CartApp` interface (id, manifest, `buildTile`, `buildPage`, `requiredCapabilities`). A generated registry (build_runner, or a hand-maintained `registry.dart`) lists them, and a settings screen persists enabled flags.

**Install from folder.** This option has none. A new app means a rebuild and reinstall of the launcher APK. That is fine for the owner, and a "store" can just be "flash a new launcher APK".

**Sandboxing.** It has the weakest technical enforcement, because any package can `import 'package:lester_protocol/...'` and call `writeBatteryProfileRaw`. Mitigations:
- Packages depend only on a `vehicle_api` package that exports a read-only facade.
- An `analysis_options` / `custom_lint` rule bans importing `lester_protocol`, `lester_ble` and the excar driver outside `core/`.
- A CI grep on the same imports.

This is enforced by convention plus review, not at runtime.

**Performance.** Best: everything is native AOT.

**Mac ergonomics.** Best for first-party work, with Flutter hot reload on a macOS desktop target.

**Verdict.** **Use for Tier 0** (core and first-party apps). It is the fastest path to a working dash and the place where safety-critical code lives.

### Summary matrix

| | (a) APKs | (b) rfw | (c) WebView | (d) scripting | (e) monorepo |
|---|---|---|---|---|---|
| Drop folder → appears | via installer prompt | **yes** | yes | yes (with b) | no (rebuild) |
| In-launcher store | yes (PackageInstaller, prompts) | **yes, data-only** | yes | yes | no |
| Can mini app reach motor/charger writes? | only if it bypasses us with own BLE perms | **no (host-defined events)** | no if bridge is read-only | no if bindings read-only | **yes unless lint-enforced** |
| Low-end SoC perf | poor for many (process each) | **good** | poor (Chromium per view) | ok for glue | best |
| Tesla look consistency | weak (RemoteViews/other UI) | **strong (host catalog)** | author-dependent | n/a | strong |
| Mac dev | none | **excellent** | good | good | excellent |
| Maturity | Android platform | first-party, 1.x | first-party | mixed / small | n/a |

---

## 2. Capability API design (applies to b/c/d, and to (a) via provider)

- **Capabilities** (manifest-declared, user-granted in the store UI):
  - `vehicle.speed.read`, `vehicle.motor.read` (rpm, current, temps), `vehicle.faults.read`
  - `battery.read` (pack V/A/SoC estimate), `charger.status.read`, `charger.history.read`
  - `media.control`, `nav.launch`, `app.launch`, `storage.app` (per-app KV), `net` (off by default)
- **No write capability for vehicle or charger exists in the schema.** Charger control actions (start/stop/equalize/clock/ID label) are not grantable. They only exist in the first-party Charging screen, which calls `ChargerClient` with the confirmation UX the Charger Link app already has.
- **Broker in Tier 0.**
  - A `VehicleBus` owns the single EXCAR serial session (READMEM_EX only) and the single Lester BLE session.
  - It publishes immutable snapshots on streams and throttles them per subscriber (e.g. 10 Hz to tiles, 1 Hz to background apps).
  - Mini apps never trigger reads directly. That prevents a mini app from flooding the noisy 38400-baud line or causing a charger poll storm. It also guarantees no fn 36 index>=1 request can ever be originated by a mini app.
- **Event allowlist.** `RemoteWidget.onEvent(name, args)` goes to `switch(name)` over known verbs. Unknown verbs are dropped and logged.

---

## 3. Making the Flutter app the Android HOME launcher

**Manifest** (on the `MainActivity` in `android/app/src/main/AndroidManifest.xml`):

```xml
<activity android:name=".MainActivity"
    android:launchMode="singleTask"
    android:stateNotNeeded="true"
    android:clearTaskOnLaunch="true"
    android:excludeFromRecents="true"
    android:resumeWhilePausing="true"
    android:screenOrientation="sensorLandscape"
    android:exported="true">
  <intent-filter>
    <action android:name="android.intent.action.MAIN"/>
    <category android:name="android.intent.category.HOME"/>
    <category android:name="android.intent.category.DEFAULT"/>
    <category android:name="android.intent.category.LAUNCHER"/>
  </intent-filter>
</activity>
<queries>
  <intent><action android:name="android.intent.action.MAIN"/><category android:name="android.intent.category.LAUNCHER"/></intent>
  <intent><action android:name="dev.cartdash.action.MINI_APP"/></intent>
</queries>
```

- `HOME` + `DEFAULT` make it eligible as home ([Intent categories](https://developer.android.com/reference/android/content/Intent)). Keeping `LAUNCHER` also gives it a drawer icon for escape and debugging.
- Pressing Home while already home delivers `onNewIntent`. Forward that over a MethodChannel to pop the Flutter navigator back to the dashboard.
- Override back on the root route (`PopScope(canPop:false)`) so Back never exits the launcher.
- Set the role on Android 10+ with `RoleManager.createRequestRoleIntent(RoleManager.ROLE_HOME)`, or `Settings.ACTION_HOME_SETTINGS`.

**Head-unit gotchas (FYT/TS10-class)**
- Vendor firmware often force-starts its own launcher at boot, ignoring the default (XDA report: "always when I start the car ... starts with the launcher stock" ([XDA](https://forum.xda-developers.com/t/car-launcher-pro.3295086/post-84951805))).
- Many units have a factory-menu "home launcher selection" (reported code 8086 on a clone FYT, with factory settings 3368; unverified for this unit) ([rrsport.co.uk](https://www.rrsport.co.uk/forum/post603548.html)).
- Fallbacks: a `BOOT_COMPLETED` receiver (and the vendor's ACC-on broadcast, to be RE'd) that starts our activity.
- The `adb shell cmd package set-home-activity <pkg>/.MainActivity` command works on Android 10+ if adb is available.
- Many head units "sleep" on ACC-off rather than reboot, so handle resume and also re-establish BLE/serial on wake.

**Kiosk-ish behavior**
- Immersive mode: `SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky)`. Head-unit SystemUI bars are often vendor-custom and may ignore it.
- Screen pinning via `startLockTask()` without device owner asks the user and is user-exitable. True lock task needs a DPC/device owner with `setLockTaskPackages` ([lock task mode](https://developer.android.com/work/dpc/dedicated-devices/lock-task-mode)). Device owner is usually set with `adb shell dpm set-device-owner ...` on a device with no accounts. **Do not** use lock task, because it blocks returning to vendor apps (radio, CarPlay/AA, settings), which the plan needs. Being HOME is enough.
- **Returning to vendor apps.** Launch them with their `getLaunchIntentForPackage` intent (or explicit component for the vendor radio, BT music, AA/CarPlay). Home brings the user back to us, because `singleTask` + HOME is the system's home task. Later: RE the vendor apps' broadcast/intents (FYT units use `com.syu.*` services) to control radio and media from our UI, which is a separate research item.
- **Overlay** for the "Tesla-style" persistent speed/battery strip while another app is foreground needs a `SYSTEM_ALERT_WINDOW` overlay service (separate Flutter engine via `FlutterEngineGroup`, about 180 kB incremental per extra engine sharing the GPU context and isolate group snapshot, [multiple flutters](https://docs.flutter.dev/add-to-app/multiple-flutters)).
- **Telemetry must not die when a vendor app is foreground.** Run the VehicleBus in a foreground service; the existing app already uses `flutter_foreground_task`. Do not tie it to the Activity lifecycle.

---

## 4. Mac dev loop

- Add a `macos` target to the new launcher app, and set the window to the unit's logical size (e.g. 1280x720 or 1024x600 at its density) in `macos/Runner/MainFlutterWindow.swift` or with `window_manager`.
- Data sources behind interfaces:
  - `ChargerTransport` → reuse `SimulatedCharger` from `lester_protocol/lib/src/sim/simulated_charger.dart`, or a replay of captured packet logs.
  - EXCAR → a replay of `bintelli-excar/captures/dumps/2026-10-17-full.json`.
  - Optionally on the Mac, the live FTDI cable via a Dart serial package, or the Python client over a local socket. That stays read-only and must stay off by default.
- Mini apps load from a `~/cartdash-apps/` folder, with rfwtxt re-parsed on file change, so there is no rebuild while designing tiles.
- The Android emulator is useful for HOME/launcher, intent, PackageInstaller and AppWidget behavior. It cannot pass BLE through easily; USB serial passthrough is unreliable. Use the real unit over `adb` (Wi-Fi adb on head units is common) for hardware paths.

---

## 5. Open questions

1. Exact head unit: SoC, RAM, Android version, resolution and density, plus whether it allows a third-party HOME at boot (eBay page blocked, 403). Check with `adb shell getprop ro.board.platform`, `ro.build.version.release`, `wm size`, `wm density`, and `pm list packages | grep -i -e syu -e fyt -e launcher`.
2. Does the unit have a USB-host FTDI driver in the kernel (`ftdi_sio`)? If not, the EXCAR link needs userspace USB (`usb_serial`-style plugin using Android USB Host API, which is fine without root).
3. BLE on the Mac: flutter_reactive_ble has no macOS support. Options are a second `ChargerTransport` impl on a macOS-capable plugin, or sim-only on the Mac.
4. rfw tile animation budget on a UIS7862 at 10-20 Hz updates. This needs a profile-mode spike with 6-8 live tiles.
5. Signing and trust for store packages: who holds the ed25519 key, and is a user-imported, unsigned folder allowed in a "developer mode"?
6. Whether to ever expose vehicle data to third-party APKs (signature-permission ContentProvider) at all, or keep APKs as pure launch targets.

## Sources

- rfw: https://pub.dev/packages/rfw
- dart_eval: https://pub.dev/packages/dart_eval
- flutter_js: https://pub.dev/documentation/flutter_js/latest/ ; quickjs_engine: https://pub.dev/documentation/quickjs_engine/latest/
- hetu_script: https://pub.dev/documentation/hetu_script/latest/
- Lua: https://pub.dev/documentation/lua_dardo/latest/ , https://pub.dev/packages/luavm , https://pub.dev/documentation/flutter_embed_lua/latest/
- webview_flutter: https://pub.dev/packages/webview_flutter
- Deferred components: https://docs.flutter.dev/perf/deferred-components
- FlutterEngineGroup: https://docs.flutter.dev/add-to-app/multiple-flutters
- Package visibility: https://developer.android.com/training/package-visibility/declaring
- PackageInstaller: https://developer.android.com/reference/android/content/pm/PackageInstaller
- Lock task mode: https://developer.android.com/work/dpc/dedicated-devices/lock-task-mode
- Intent categories: https://developer.android.com/reference/android/content/Intent
- installed_apps: https://pub.dev/documentation/installed_apps/latest/ ; flutter_device_apps: https://pub.dev/documentation/flutter_device_apps/latest/
- Head-unit launcher reports: https://forum.xda-developers.com/t/car-launcher-pro.3295086/post-84951805 , https://www.rrsport.co.uk/forum/post603548.html , https://android-headunits.com/android-head-unit-launcher/
- Local code: /Volumes/External/projects/binextool/chargerconnect/packages/lester_protocol/lib/src/{transport.dart,charger_client.dart,sim/simulated_charger.dart}, app/pubspec.yaml
