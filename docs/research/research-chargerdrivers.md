# Charger drivers: what the head-unit dashboard can reuse from chargerconnect

Repo: `/Volumes/External/projects/binextool/chargerconnect` (branch `feature/battery-checkup`, clean, HEAD cc30471). Read-only inventory; nothing was modified. Tests were run once to check the state: `packages/lester_protocol` passed 106 tests, `packages/charger_health` passed 140.

## 1. Summary

- The repo already has the layout we need: three packages and one app, joined by `path:` deps (`app/pubspec.yaml`, `packages/*/pubspec.yaml`). All `publish_to: none`.
- **`lester_protocol` (pure Dart, depends only on `meta`)** is the driver to reuse. It holds `ChargerSession` (auto-reconnect, polling, streams), `ChargerClient` (typed reads and commands), the models, the history reader and a `SimulatedCharger` for Mac development without hardware.
- **`lester_ble`** is the BLE transport. It is a thin `flutter_reactive_ble` ^5.4.2 adapter (`ReactiveBleTransport`, `ReactiveBleScanner`). It needs no custom platform channel; the plugin brings its own.
- **`charger_health` (pure Dart)** is the battery-health and watering engine (`HealthEngine.evaluate(HealthInputs) -> HealthReport`, history review, maintenance, pack markers).
- **`app/lib/services`** is app glue. It is reusable in idea but tied to Flutter, sqflite, notifications and the foreground service. `history_sync.dart`, `cycle_recorder.dart`, `health_service.dart` and `chemistry.dart` are good candidates to move into a new shared package. `app_services.dart`, `alerts.dart`, `background_keeper.dart` and `settings.dart` belong to Charger Link.
- **Android status:** Android is set up but has not been verified on a device. A Gradle build ran on 2026-10-06 (`app/android/.gradle/8.14`, `app/android/build/reports/problems/problems-report.html`, which holds only 10 deprecation warnings). No APK is left in `app/build`, and `docs/appstore/checklist.md:47` still lists real-device tests on Android 11 and 12+ as TODO. Every on-device test so far has been on iOS (the iPhone install memory note).
- **Recommendation:** use a single monorepo with path deps (Dart pub workspaces). Do not publish to pub.dev. Details in section 7.

## 2. Package inventory and public APIs worth reusing

### 2.1 `packages/lester_protocol` (pure Dart, `sdk ^3.5.0`, dep: `meta`)
Barrel: `packages/lester_protocol/lib/lester_protocol.dart`. It exports bytes/hex, catalog, charge_cycle, charger_client, charger_session, codec, connect_progress, describe, framing, gatt, models/*, packet_log, storage_fix, sim/simulated_charger, transaction_engine and transport.

**Transport seam** (`lib/src/transport.dart`). This is the only part that touches the radio:
- `abstract interface class ChargerTransport { deviceId; linkState; Stream<LinkState> linkStates; connect({Duration? timeout}); disconnect(); write(Uint8List); Stream<Uint8List> responses; Stream<Uint8List> heartbeats; }`
- `abstract interface class ChargerScanner { Stream<List<DiscoveredCharger>> scan({Duration timeout}); stopScan(); ChargerTransport transportFor(String deviceId); }`
- GATT UUIDs are in `LesterGatt` (`lib/src/gatt.dart`): service `832ae7fe-...`, request `737bea54-...`, response `93c7a770-...`, heartbeat `c73f5580-...`.

**Session** (`lib/src/charger_session.dart`). This is the main reuse point for a dashboard:
- `ChargerSession(transport, {policy, pollInterval = 6 s, connectTimeout = 12 s, syncClockOnConnect = true, maxConsecutivePollFailures = 3, cachedInfo, log, packetTimeout})`
- `start()` and `stop()`. It reconnects forever with a 1/2/4/8/15 s backoff (`ReconnectPolicy`). `pollInterval` can be changed while it runs. `presenceMode` exists for iOS backgrounding.
- Streams: `states` (`SessionState` with phase idle/connecting/ready/reconnecting and `info`), `statuses` (`ChargerStatus`), `heartbeats` (`Heartbeat`), `connectEvents`, and `otherClientSuspectedChanges`.
- Snapshots: `info`, `lastStatus`, `lastHeartbeat`, `state`.
- `withClient(action, {lowPriority})` runs requests only when the link is ready. Low-priority work (history) queues behind status polls through a zone key (`TransactionEngine.runLowPriority`).
- `rereadIds()` and `retryNow()`/`restartConnect()`.

**Client** (`lib/src/charger_client.dart`):
- Reads: `readInfo()` -> `ChargerInfo` (serial, model, charger/vehicle IDs, firmware, battery type, max current, storage/equalize flags); `readStatus()` -> `ChargerStatus`; `heartbeats`; `firmware()`; `getField`/`getStatus`/`getCtrl`; `historyLength()`, `historyRecord(i)`, `history({...})` stream -> `HistoryRecord`; `activeBatteryProfile()` (fn 36 index 0 only); `batteryProfile(slot)` (number and name only, through fn 32 `get P#`/`PN`); `profileCount()`; `systemProfile()`.
- Writes. The class exposes all of these, but only some are allowed (see section 6): `startCharge()`, `stopCharge()`, `equalize()`, `setClock()`, `setField()` + `save()`, `resetCharger()`, `writeBatteryProfileRaw()`, `writeSystemProfileRaw()`, `command()`.

**Models**:
- `ChargerStatus` (`models/charger_models.dart:224`): `chargePhase` (-1 means not charging), `stateOfCharge`, `minutesRemaining`, `ampHoursInCharge`, `acVoltage`, `batteryTempC`, `activeProfileNumber`, `minutesSinceLastCharge`, `postChargeState`, `minutesCharging`, `charging`, `impliedChargeStart`.
- `Heartbeat` (`models/heartbeat.dart`): `voltage` and `current` (u16/10), `acPresent`, LED states, and `LedFault` decoded the same way as Lester's app. This is the fast, unsolicited stream, which makes it the best source for a live charging card.
- `HistoryRecord`, `BatteryProfile`, `SystemProfile` (includes the `onBoard` flag), `FirmwareVersions`.

**Other modules**:
- `charge_cycle.dart`: charge-cycle identity and `sameChargeCycle`.
- `connect_progress.dart`: typed `ConnectEvent`s for a progress UI.
- `packet_log.dart`: `PacketLog`, a raw console feed.
- `describe.dart`: human-readable labels.
- `storage_fix.dart`: only evaluates the storage-mode fix and never applies it.
- `sim/simulated_charger.dart` (550 lines): a full fake charger that implements `ChargerTransport`. The app uses it with `--dart-define=DEMO=true` (`app/lib/main.dart:13`, `app_services.dart:202`). This is the way to build the head-unit UI on the Mac with no BLE at all.

### 2.2 `packages/lester_ble` (Flutter, dep: `flutter_reactive_ble ^5.4.2`)
- `ReactiveBleTransport implements ChargerTransport, ConnectEventSource` (`lib/src/reactive_ble_transport.dart`, 427 lines). It handles prescan before connect, a presence connect (no timeout) versus a foreground connect, and the Android scan throttle: `ConnectRules.prescanBudget = 4` per 30 s because Android silently blocks more than 5 scans in 30 s (line 21).
- `ReactiveBleScanner implements ChargerScanner` (`lib/src/reactive_ble_scanner.dart`). It accepts devices named "OTA Update" and scans without demanding location on Android 12+ (line 86).
- No platform channels of its own. The only native code is the plugin (`reactive_ble_mobile`, Android package `com.signify.hue.flutterreactiveble`). `app/android/.../MainActivity.kt` is a bare `FlutterActivity`. A grep for MethodChannel/EventChannel in app/lib, packages and ios/Runner found nothing.
- **macOS:** `reactive_ble_mobile-5.4.2` declares a macOS implementation (`sharedDarwinSource`). The `flutter_reactive_ble-5.4.2` umbrella endorses only android and ios, so a macOS build would have to depend on `reactive_ble_mobile` directly and add the Bluetooth entitlement and usage string. This is unverified, and `app/` has no `macos/` folder. For Mac development the simulator is the simpler route.

### 2.3 `packages/charger_health` (pure Dart, deps: `lester_protocol`, `meta`)
Barrel: `lib/charger_health.dart`.
- `HealthEngine([HealthThresholds]).evaluate(HealthInputs) -> HealthReport`. It is a pure function. It filters by pack marker and by active profile.
- `HealthInputs` holds now, pack, profile, history, maintenance, policy, totalChargeCycles and marker. Findings come back as `Finding` objects, with rules under `rules/` (charge, condition, profile, water, before/after).
- `review/history_review.dart` (969 lines) holds the classifier and segments. `maintenance.dart` covers watering and equalize schedules. `pack_marker.dart` parses the Charger-ID battery marker (`ECO 1 10/12 194`). `history_stats.dart` and `equalize_stats.dart` compute statistics. `tracker.dart` tracks findings. Rules are documented in `docs/history-review-rules.md`.
- For the dashboard this gives a ready-made "Battery health" tile (findings, watering due, equalize due, pack age) without any new reverse engineering.

### 2.4 `app/lib/services` (Charger Link app, Flutter)

| File | Lines | Depends on | Reuse verdict |
|---|---|---|---|
| `history_sync.dart` | 260 | `flutter/foundation`, `lester_protocol` | **Reusable.** Incremental and backfill history pull against the `HistoryStoreApi` interface. Move to a shared package. |
| `cycle_recorder.dart` | 168 | `lester_protocol` only | **Reusable.** Records charge curves against the `CycleStore` interface. Move as is. |
| `health_service.dart` | 689 | `charger_health`, `flutter/foundation`, history_sync, pack_store | **Mostly reusable** (a ChangeNotifier around the engine). It also does the marker write (`:591-592` `setField` + `save(systemControls)`). A dashboard should take a **read-only** version or keep that write behind the same confirmations. |
| `chemistry.dart` | 23 | `lester_protocol` | Reusable (equalize/balance naming, lithium detection). |
| `connect_progress.dart` | 110 | `flutter/foundation` | Reusable `ConnectProgressController` (an observer only). |
| `charge_log.dart` | 354 | sqflite, path_provider | Reusable on Android (implements `HistoryStoreApi` and `CycleStore`). Its DB location is per app, so the launcher would keep its own copy. |
| `pack_store.dart` | 335 | sqflite | Reusable, and `MemoryPackStore` is useful for tests. |
| `app_services.dart` | 401 | everything | App-specific composition root (prewarm connect, lifecycle, notifications). Use it as a pattern only. |
| `alerts.dart` | 282 | flutter_local_notifications, timezone | App-specific (phone notifications). |
| `background_keeper.dart` | 77 | flutter_foreground_task | App-specific. A launcher is the HOME activity and is rarely backgrounded, so it may not need this. |
| `settings.dart` | 132 | shared_preferences | App-specific. |

Everything under `app/lib/ui/*` belongs to Charger Link. Some widgets (`charge_graph.dart`, `telemetry_chart.dart` using fl_chart, `charge_hero.dart`) could serve as references for a Tesla-style charging card, but they follow the phone's design language.

## 3. Dependencies

- Pure Dart packages: `meta` only. Dev: `test`, `lints`.
- BLE: `flutter_reactive_ble 5.4.2`, `reactive_ble_mobile 5.4.2`, `reactive_ble_platform_interface 5.6.0` (from `~/.pub-cache`).
- App: `sqflite ^2.4.2+1`, `flutter_foreground_task ^10.0.0`, `flutter_local_notifications ^22.3.1`, `permission_handler ^12.0.3` (pinned below 13 because "13.x needs AGP 9", `app/pubspec.yaml`), `fl_chart ^1.2.0`, `shared_preferences`, `path_provider`, `share_plus`, `device_info_plus`, `package_info_plus`, `timezone`, `url_launcher`.
- The app SDK constraint is `^3.10.8`. The packages are `^3.5.0`. The head-unit app should match the app's toolchain.
- Platform channels: none custom. Plugin channels only.

## 4. Android support status

- **Config exists** (`app/android/app/src/main/AndroidManifest.xml`):
  - `BLUETOOTH_SCAN` (`neverForLocation`) and `BLUETOOTH_CONNECT`
  - legacy `BLUETOOTH`/`BLUETOOTH_ADMIN`/`ACCESS_FINE_LOCATION` with `maxSdkVersion=30`
  - `FOREGROUND_SERVICE` + `FOREGROUND_SERVICE_CONNECTED_DEVICE`, `WAKE_LOCK`, `POST_NOTIFICATIONS`, `RECEIVE_BOOT_COMPLETED`
  - `uses-feature bluetooth_le required=true`
  - the flutter_foreground_task service (`connectedDevice`) and the notification boot receivers

  Runtime location is requested only on SDK 30 or lower (commit 41da6d1, `needsLocationForBleScan`).
- **Gradle** (`app/android/app/build.gradle.kts`): minSdk 24, Java 17, core-library desugaring, applicationId `com.rileyporter.charger_link`. The release build is signed with the debug key, which is a Play blocker (`docs/appstore/checklist.md:16`) but does not matter for sideloading onto a head unit.
- **Verification:**
  - A Gradle run happened on 2026-10-06 between 12:26 and 12:46. The problems report has only 10 deprecations.
  - No APK artifact is left. There is no record of an install on an Android device, and the checklist still lists real-device testing on Android 11 and 12+ as TODO.
  - The Android SDK is installed on the Mac (`~/Library/Android/sdk`: android-36 system image, AVD `Medium_Phone_API_36`, adb).
  - Conclusion: Android **builds** (as of Oct 6) but **has not been verified on hardware**. The BLE path on Android (permissions, scan throttle, auto-connect behaviour) has never touched a real charger.
- **Head-unit specifics** (open):
  - Cheap Android head units often run older AOSP with a spoofed version number and vendor BT stacks. BLE central support has to be tested.
  - A launcher needs a HOME `intent-filter` in its own manifest, which the current app does not have.
  - The Android emulator cannot pass through the Mac's Bluetooth radio (the AVD has no real BLE), so the emulator only works with `SimulatedCharger` / DEMO mode.

## 5. What is reusable and what is app-specific (short form)

- **Reuse as is:** `lester_protocol` (entire), `lester_ble` (entire), `charger_health` (entire).
- **Move to a new shared package, then reuse:** `history_sync.dart`, `cycle_recorder.dart`, `chemistry.dart`, `connect_progress.dart`, a read-only version of `health_service.dart`, and possibly `charge_log.dart`/`pack_store.dart` (sqflite) as `lester_store`.
- **App-specific:** `app_services.dart`, `alerts.dart`, `background_keeper.dart`, `settings.dart`, all of `ui/`.

## 6. Safety rules that must carry over (non-negotiable)

1. **Never send fn 36 `getProfile` with index 1 or higher.** On fw 1.1.6 that read selects the slot as the active profile; it was confirmed on the owner's charger on 2026-10-06, when 22202 was changed to 22210 (Gel). The guard is enforced twice: `ChargerClient.batteryProfileRaw` (`charger_client.dart:279-294`) and `TransactionEngine` (`transaction_engine.dart:64-69,126`), and `test/profile_guard_test.dart` pins it. **Never fork or patch these files in the dashboard; depend on them.** List profiles only through `batteryProfile(slot)` (fn 32 `P#`/`PN`). No profile scans at all.
2. **Add no new charger commands.** Allowed writes are limited to:
   - confirmed Start, Stop and Equalize (`live_screen.dart:297-326`)
   - the clock sync (`charger_session.dart:405`)
   - the Charger-ID battery marker and the Vehicle-ID label: padded to 20 characters, read back to verify, original saved and restorable, blocked while charging (`health_service.dart:591-592`).
3. `ChargerClient` still exposes `writeBatteryProfileRaw`, `writeSystemProfileRaw`, `resetCharger`, raw `setField`/`save` and `command()`. **The dashboard should only see a narrow facade** (e.g. a `ReadOnlyCharger` with `info`/`status`/`heartbeat`/`history` plus the three confirmed commands). Better still, add a lint or a test that greps the dashboard for those method names.
4. `StorageFixCheck` only evaluates the fix and never applies it (`storage_fix.dart:13`). Keep it that way.
5. The console stays read-only, and no raw request composer ships.
6. **One BLE client at a time.** The session flags `otherClientSuspected` when responses arrive for requests it never sent (`charger_session.dart`, `foreignWindow` 60 s / threshold 3). If the phone app (Charger Link) and the head unit both hold the link, both get timeouts and drops. Decide which device owns the charger link, or have the head unit back off while it sees the other client.
7. The same rules (read-only, writes blocked) apply to the EXCAR controller driver in the other repo. Keep both "drivers" behind read-only facades in the launcher.

## 7. Sharing proposal

**Options:**
- **A. Path deps from a separate dashboard repo** (`path: ../../chargerconnect/packages/lester_protocol`). Quick, but it couples two repos by relative path, and CI and other machines break.
- **B. Monorepo (recommended).** Put the dashboard into this repo, or into a new parent repo that holds both. Use Dart **pub workspaces** (Dart 3.6+: root `pubspec.yaml` with `workspace: [app, packages/*, dash]`, and each member sets `resolution: workspace`). This gives one lockfile and one analysis. The packages already use `path:` deps, so the move is only a matter of adding the root pubspec. Suggested layout:
  ```
  chargerconnect/            (or rename: bintelli/)
    packages/lester_protocol   (as is)
    packages/lester_ble        (as is)
    packages/charger_health    (as is)
    packages/lester_services   (NEW: history_sync, cycle_recorder, chemistry, connect_progress, read-only health_service, ChargerFacade)
    packages/excar_protocol    (LATER: Dart port of the python/excar read-only FreeMASTER READMEM_EX client)
    apps/charger_link          (current app/)
    apps/dash                  (head-unit launcher)
  ```
- **C. Git deps** (`git: url, path: packages/lester_protocol, ref: <tag>`). Workable if the repos stay separate, but every change needs a tag or push. Use it only if the dashboard must live in its own repo.
- **D. Publishing to pub.dev: no.** It would make the Lester reverse engineering and the write paths public, and `publish_to: none` is already set.

**Concrete next steps** (no code yet):
1. Create `packages/lester_services` and move the four pure-ish services into it, changing only imports. The Charger Link app keeps working.
2. Add a `ChargerFacade` (read-only plus the confirmed commands) to that package and have both apps use it. Add a test that fails if the dashboard calls the raw write APIs.
3. Make `SimulatedCharger` the default backend for `flutter run -d macos` of the dashboard. Use the real `lester_ble` only on Android.
4. Do a first real Android BLE smoke test on a phone before the head unit arrives, to separate app bugs from head-unit BT-stack problems.

## 8. Open questions

- Is the Summit II **on-board** or **off-board** on this cart? `SystemProfile.onBoard` (`system_profile.dart:69`) answers it, and the value is probably already in a dump. If it is off-board (wall-mounted), the head unit sees the charger only when parked near it, so the dashboard shows "last charge / health" while driving and live charging only when parked with the head unit powered.
- Is the head unit powered (ACC) while the cart charges? If the key must be off to charge, there is no live charging view on the head unit at all. Show the cached/last-known state instead, and maybe use the phone as the live view.
- Which device owns the BLE link when both the phone and the head unit are present (see rule 6)?
- Does the head unit's BT stack support BLE central with notifications reliably, and which Android API level does it really run (`getprop ro.build.version.sdk`)?
- `flutter_reactive_ble` is maintained by Philips Hue (Signify) and releases slowly. If the head unit misbehaves, `ChargerTransport` makes it cheap to add a `flutter_blue_plus` transport (the doc comment in `transport.dart` even names it) without touching the protocol.
- Should Charger Link and the dashboard share one history DB? They cannot share one directly on Android (separate app sandboxes). Each app syncing from the charger is the simplest answer.

## Evidence index
- `packages/*/pubspec.yaml`, `app/pubspec.yaml`
- `packages/lester_protocol/lib/src/{transport,gatt,charger_session,charger_client,transaction_engine,storage_fix}.dart`, `models/{charger_models,heartbeat,system_profile}.dart`, `sim/simulated_charger.dart`
- `packages/lester_protocol/test/profile_guard_test.dart`
- `packages/lester_ble/lib/src/{reactive_ble_transport,reactive_ble_scanner}.dart`
- `packages/charger_health/lib/charger_health.dart`, `lib/src/engine.dart`
- `app/lib/services/*.dart`, `app/lib/main.dart:13`, `app/lib/ui/screens/live_screen.dart:297-326`
- `app/android/app/src/main/AndroidManifest.xml`, `app/android/app/build.gradle.kts`, `app/android/build/reports/problems/problems-report.html`, `app/android/.gradle/8.14`
- `docs/appstore/checklist.md` (lines 16, 47, 56-57), commit 41da6d1
- `~/.pub-cache/hosted/pub.dev/reactive_ble_mobile-5.4.2/pubspec.yaml` (macOS platform) and `flutter_reactive_ble-5.4.2/pubspec.yaml` (android/ios only)
- Memory: `project-chargerconnect.md`, `fn36-changes-active-profile.md`
