# Cart Dash: design draft for owner approval

> **Status: superseded (historical record).** Last checked against code: 2026-12-14, `feature/live-data` at `b3c5d7c`.
> This was the first design draft. Much of it was never built as written; do not use it as a map of the code.
> - The packages in its section 3 (`cart_platform`, `miniapp_host`, `serial_link`, `serial_link_android`, `lester_ble_fbp`, `lester_services`) do not exist. For the real packages see the root `README.md`.
> - "No writes to the motor controller, ever" no longer holds: a reviewed drive-mode write path exists, compiled in only with `CARTDASH_CONTROLLER_WRITES` (see `docs/specs/2026-11-26-drive-modes.md`, section 10).
> - Charger commands are Start and Stop only. There is no Equalize command and no clock sync (`packages/cart_core/lib/src/confirmed_intent.dart`).
> - The scope table in section 5.4 is not what was built; the real scopes are in `packages/vehicle_bus`.

**Status:** draft for your approval. No product code has been written, no repo created, no hardware touched.
**Base:** the "platform-first" proposal, which two of three judges ranked first. It has grafts from the "risk-first" proposal (hardware probe with measurable exits, risk register) and the "MVP" proposal (early real dash on the cart, `showWhileMoving`, two-step serial plan). The judges' fixes are applied: a single opcode whitelist, a single import-allowlist package, the crash-loop guard, and clock sync behind a setting.
**Inputs:** `research-{headunit,chargerdrivers,excardriver,pluginarch,comfyui,devenv,speed}.md`, `architecture-mvp.md`, `proposal-riskfirst.md`, all in this folder.

Path shorthand: `cc/` = `/Volumes/External/projects/binextool/chargerconnect`, `excar/` = `/Volumes/External/projects/binextool/bintelli-excar`.

---

## 0. Owner decisions (2026-10-17) — these override anything below

1. **Library, not monorepo.** Extract the charger code from Charger Link into its own **public** library repo; Charger Link and Cart Dash both depend on it. Contents: `lester_protocol`, `lester_ble` (+ the flutter_blue_plus transport), `charger_health`, and the read-only services (history sync, cycle recorder, chemistry). Safety guards ship inside the library (fn 36 index ≥ 1 refused; no profile scans; only the existing confirmed commands; ID writes padded/verified/blocked while charging). README carries the "not affiliated with or endorsed by Lester Electrical" notice. The §3 monorepo layout is replaced by: `charger-lib` (public) + `chargerconnect` (app, private for now) + `cart-dash` (private) + `bintelli-excar` (private workbench). The EXCAR driver packages live in `cart-dash` for now (private).
2. **Charger link ownership:** the head unit holds the charger link by default. A **"Release charger"** control on the head unit (and an automatic release while the cart's key is off, if the owner wants) lets the phone connect; the phone app explains "connected to another device" as it already does.
3. **Firmware update / system-app install:** yes, after full `.pac` + MCU backup (M4).
4. **Power while charging:** yes — constant 12 V via 48→12 V converter + switched ACC; measure standby draw in M1.
5. **Art:** separate `cart-gfx` MCP on zeus's ComfyUI; add BiRefNet there.
6. **Cart Dash and Charger Link stay private for now;** only the charger library is public.

## 1. Goals and non-goals

### Goals
1. **Replace the launcher** on the HIZPO 10.1" head unit (QF001 / ROCO K706) with our Flutter app. It starts at boot, Home returns to it, and it survives key-off sleep.
2. **Realtime drive telemetry** from the EXCAR controller over the FTDI cable: speed, pack volts and amps, kW, SOC, temperatures, faults, and which limit is active. 10 Hz for fast values, 1 Hz for slow ones.
3. **Charger and battery data** from the Lester Summit II over BLE, the way Tesla shows charging: phase, SOC, time left, live volts and amps, last charge, and battery health from `charger_health`.
4. **A Tesla-app look:** charcoal surfaces, a big hero render of the cart, overlay states (charging glow, fault tint), and generated art from ComfyUI instead of text-only screens.
5. **Modular mini apps:** drop a folder in and it appears. They can be enabled and disabled, and later an in-launcher store installs signed bundles. Built-in features use the same registry.
6. **Develop on the Mac mini** in a 1280x720 window with simulators, then deploy the same code to the unit.

### Non-goals (for this design)
- **No writes to the motor controller, ever.** That covers the speed cap, ramps and any parameter. The dash shows limits; it does not change them.
- **No new charger commands.** The only allowed writes are start, stop and equalize (each confirmed), clock sync, and the Charger ID / Vehicle ID labels with their existing guards. **Never fn 36 `getProfile` with index ≥ 1, and no profile scans.**
- No Android Auto or CarPlay replacement. ZLink stays and is launched as an app.
- No CAN or canbox integration. Nothing supports the Bintelli.
- No publishing of packages to pub.dev and no Play Store. The Lester reverse engineering and write paths stay private.
- Mini apps do not get arbitrary code in v1. `rfw` is data only; scripted logic is v2 and optional.

---

## 2. Head unit facts and constraints

Source: `research-headunit.md` (details and links there). Most property details come from **another owner's QF001 dump**, so every row marked "verify" must be checked on this unit in milestone M1.

| Fact | Value | Confidence | Design consequence |
|---|---|---|---|
| Platform | QF001 / ROCO K706 (Shenzhen Jitu), **not FYT** | High (listing screenshot `QF001_20220803.132640`, AnTuTu "ROCO K706") | Use QF001 community knowledge, not `com.syu.*` |
| SoC / RAM | UIS7862S (`ums512`), 2x A75 + 6x A55, Mali, 6 GB / 64 GB | High | Modest GPU: profile-mode gate on the real unit |
| Android | **Android 10, API 29** (box says 12) | Medium, **verify** with `getprop ro.build.version.sdk` | `minSdk` 24 is fine; BLE scans need `ACCESS_FINE_LOCATION` and location on |
| Screen | **1280x720 landscape, density 160 (1 dp = 1 px), ~58 Hz** | Medium, **verify** with `wm size`, `wm density` | Design at 1280x720 logical, pixel ratio 1.0. Frame budget ~17 ms |
| ADB | Wireless root ADB on **TCP 9876**, `ro.adb.secure=0` | Medium, **verify** | Dev deploy over Wi-Fi. **Must close 9876 before the unit lives in the cart**. USB-A ports are host-only, so wireless is the only way back in |
| Launcher | Firmware launches **`persist.sys.qf.launcher`**, set by broadcast **`com.qf.action.SET_LAUNCHER`** | Medium, **verify** (needs late-2022+ firmware) | A HOME intent filter alone is not enough. Crash-loop guard is mandatory |
| Sleep | Key-off = sleep, not reboot. `ACC_ON` / `ACC_OFF` / `READY_GO_SLEEP_PRE` broadcasts; factory sleep whitelist (code 8888) | Medium | Close and reopen links on key events; whitelist the app |
| USB | Host-only USB-A, 2 or 3 jacks, shared with ZLink/DVR | **Verify** count and which one ZLink uses | FTDI 0403:6001 via usb-serial-for-android with a device filter |
| Bluetooth | Calls and music on an external `sd8761` module (`gocsdk_zj`); Android's own stack on the SoC radio | **Main risk, untested** | BLE central probably works through the normal API; ESP32 bridge as fallback |
| Power | 12 V (10.8–14.5 V), up to 10 A | High | Needs a 48→12 V converter, a constant feed and a switched ACC feed |
| Signing | Possibly AOSP test keys | Unverified | Only matters for silent APK installs; not on the critical path |

### Must be verified on the device before building on it (milestone M1)
1. BLE scan, connect and notify to the Lester charger **while a phone is paired** to the vendor BT module, for 10 minutes.
2. The FT232R enumerates as 0403:6001 on a host port, 100 READMEM_EX replies in a row with round-trip time and checksum-failure rate measured, and whether the USB permission persists across reboot.
3. `SET_LAUNCHER` holds through 3 reboots and 3 key cycles, and the stock launcher can be restored.
4. Firmware version: is it new enough for `persist.sys.qf.launcher`? Update to current QF001 firmware **only after** a full `.pac` and controller-chip (MCU) backup.
5. Real `getprop`, `pm list packages`, `dumpsys display`, `dumpsys usb`, `wm size`, `wm density`, USB jack count.
6. Does the unit stay powered (and awake enough for BLE) with the key off on a constant feed? This decides whether a live charging view in the cart is possible.

---

## 3. Architecture

```
                         ┌───────────────────────── apps/cart_dash (Flutter: android + macos) ─────────────────────────┐
                         │                                                                                               │
  User ── touch/keys ──► │  Launcher shell (ShellScaffold 1280x720)                                                      │
                         │   StatusStrip · CarCard (always visible) · AppPane · Dock                                     │
                         │        │                         ▲                                                            │
                         │        ▼                         │ ValueListenable / Stream (read-only)                       │
                         │  ┌──────────────┐     ┌──────────┴───────────┐     ┌─────────────────────────────────────┐   │
                         │  │ Built-in apps│     │      vehicle_bus      │◄────│ miniapp_host (rfw runtime, registry, │   │
                         │  │ Drive/Charge/│────►│ Signal keys, quality, │     │ manifest, permissions, folder watch, │   │
                         │  │ Battery/Fault│     │ throttling, scopes    │     │ store client) — data + events only   │   │
                         │  │ /Media/Sett. │     └──────────▲───────────┘     └─────────────────────────────────────┘   │
                         │  └──────┬───────┘                │ BusWriter (only cart_core holds it)                        │
                         │         │ ConfirmedIntent        │                                                            │
                         │         ▼                        │                                                            │
                         │  ┌───────────────────────────────┴────────────────────────────────────────────────────────┐  │
                         │  │ cart_core  — the ONLY package allowed to import lester_* / excar_* / serial_link*       │  │
                         │  │  source modes (sim | replay | bridge | live, per bus) · drive recorder · key on/off     │  │
                         │  │  ChargerSession (one) ── ChargerReadFacade + confirmed start/stop/equalize             │  │
                         │  │  ExcarController (one) ── live lane 10 Hz / slow 1 Hz / bulk lane                      │  │
                         │  └──────┬──────────────────────────────┬───────────────────────────────┬──────────────────┘  │
                         └─────────┼──────────────────────────────┼───────────────────────────────┼─────────────────────┘
                                   │                              │                               │
                      lester_protocol (unchanged,       excar_protocol / excar_driver /     cart_platform (Kotlin):
                      fn 36 guard lives here)            excar_tables (pure Dart)            SET_LAUNCHER, ACC, keys,
                                   │                              │                          mcu_service audio, BT music
                      ChargerTransport                     SerialLink                         (macOS: no-op stub)
                      ├ lester_ble (reactive_ble, Android) ├ serial_link_android (usb-serial-for-android)
                      ├ lester_ble_fbp (flutter_blue_plus, ├ LibSerialPortLink (macOS)
                      │   macOS + Android fallback)        ├ TcpSerialLink (emulator/bench bridge)
                      ├ SimulatedCharger                   ├ SimulatedExcarLink (seeded from full dump)
                      └ PacketLog replay                   └ ReplayLink (.hex captures incl. bit flips)
                                   │                              │
                           Lester Summit II (BLE)        EXCAR controller (FT232R, 38400 8N1, READMEM_EX only)
```

### Repo layout (monorepo in `cc/`, Dart pub workspace, everything `publish_to: none`)

```
chargerconnect/
  pubspec.yaml                 workspace: [apps/*, packages/*]   (bump packages from sdk ^3.5.0 to ^3.6.0+)
  apps/
    charger_link/              current app/ moved here, behaviour unchanged
    cart_dash/                 the launcher (android/ with QF001 manifest + macos/)
  packages/
    lester_protocol/           UNCHANGED (fn 36 guard: charger_client.dart:279-294, transaction_engine.dart:64-69,126)
    lester_ble/                UNCHANGED (flutter_reactive_ble ^5.4.2)
    lester_ble_fbp/            NEW flutter_blue_plus ChargerTransport (real BLE on the Mac; Android fallback)
    charger_health/            UNCHANGED
    lester_services/           NEW, READ-ONLY: history_sync, cycle_recorder, chemistry, connect_progress,
                               read-only health service, ChargerReadFacade (no command methods)
    serial_link/               NEW: SerialLink interface + LibSerialPort / Tcp / Replay / Simulated links
    serial_link_android/       NEW Kotlin plugin over mik3y/usb-serial-for-android 3.11.0
    excar_protocol/            NEW pure Dart: framing, 0x2B stuffing, checksum, reply state machine, opcode whitelist
    excar_driver/              NEW pure Dart: connect, lanes, retries, block plan, plausibility, faults
    excar_tables/              NEW: slim TFW-P0300..P0304 JSON, faults JSON, dash_map.json, formula parser
    vehicle_bus/               NEW pure Dart: Signal model, keys, scopes, throttling (no driver imports)
    cart_core/                 NEW: sole driver importer; confirmed charger commands; source modes; recorder
    cart_platform/             NEW Kotlin plugin for QF001 vendor services; macOS stub
    miniapp_host/              NEW: manifest schema, loader, watcher, registry, rfw runtime, permission sheet, store
    cart_ui/                   NEW design system = the rfw widget catalog (tokens, gauges, tiles, hero stack)
  miniapps/                    sample bundles (also test fixtures)
  art/                         assets.yaml, workflows/*.api.json, comfy_render.py (masters kept outside the app)
  tools/
    excar_tcp_bridge.py        FTDI <-> TCP 5331, parses frames, forwards only the whitelist, logs .hex
    charger_ws_bridge.py       optional; rejects fn 36 index ≥ 1 and anything off the allow-list
    excar_tables_gen/          (or in excar/tools/) slims vendor var tables, records source path + sha256
```

`excar/` stays the reverse-engineering workbench (Python client, captures, FastAPI server). It feeds this repo only through generated table assets.

**Change from the platform proposal (judge fix):** the confirmed charger commands (start, stop, equalize, clock, labels) move out of `lester_services` into `cart_core`. `lester_services` becomes purely read-only, and the import allowlist for driver packages is exactly one package: `cart_core`.

---

## 4. Drivers

### 4.1 Charger over BLE (reuse, do not modify)

- **`ChargerSession`** (`cc/packages/lester_protocol`) already does reconnect with backoff (1/2/4/8/15 s), 6 s polls, priority lanes, and streams for status, heartbeat, connect progress and `otherClientSuspected`. `cart_core` runs exactly one session.
- **Models used:** `ChargerStatus` (phase, SOC, minutes left, Ah, AC volts, battery temp), `Heartbeat` (volts, amps, AC present, LED fault — the live charging feed), `HistoryRecord`, and `HealthEngine.evaluate()` from `charger_health`.
- **`ChargerReadFacade`** (in `lester_services`) exposes only: status, heartbeat, info, active profile (fn 36 **index 0 only**, through the existing guards), profile names (fn 32), history, health.
- **Commands** live in `cart_core` only: `start()`, `stop()`, `equalize()`, each requiring a `ConfirmedIntent` token that only the built-in Charging screen's **hold-to-confirm** dialog can mint, and each disabled while `drive.speed_mph > 0`. Clock sync and ID labels keep Charger Link's existing rules (20-char pad, read back, original saved, blocked while charging).
- **Clock sync (judge fix):** behind a setting, default **at most once per day** instead of every connect.
- **Never reachable from the facade** (`charger_client.dart`): `raw()` :39, `setField` :63, `save` :82, `batteryProfile(slot)` :311, `writeBatteryProfileRaw` :333, `writeSystemProfileRaw` :339, `resetCharger` :361, `command()` :376. A surface test asserts this; the existing `profile_guard_test.dart` stays.
- **Transports:**
  - Head unit: `lester_ble` (flutter_reactive_ble 5.4.2). The manifest already keeps location permissions up to `maxSdkVersion 30`, which covers API 29.
  - Mac: new `lester_ble_fbp` (flutter_blue_plus over CoreBluetooth) behind the same `ChargerTransport`. It is also the Android fallback if reactive_ble misbehaves on the Unisoc stack. No protocol code changes.
- **One client at a time:** the charger tolerates one BLE central. See open question 1 for who owns the link. On `otherClientSuspected` the dash shows a banner and backs off to last-known values instead of fighting.
- **Off-board charger:** if `SystemProfile.onBoard` is false, driving views show last charge plus health, and the Charging view only goes live when parked nearby.

### 4.2 EXCAR controller: Dart port of the FreeMASTER client (read-only by construction)

Source of truth: `excar/python/excar/protocol.py`, `excar/protocol/protocol.md`, `excar/reversing/reanalysis-2026-10-17.md`, `research-excardriver.md`.

**Framing (`excar_protocol`)**
```
host -> target   2B CMD [LEN] DATA CS   (LEN only when CMD < 0xC0)
target -> host   2B STS DATA CS
CS = (-sum(bytes after 2B)) & 0xFF;  every 0x2B after the start byte is doubled
STS >= 0x80 = error (no data); STS & 0x40 = length byte follows (parse defensively)
```
The reply parser is the byte-at-a-time state machine from Python's `ResponseReader`. Unit vectors from captures, including `tx 2b 04 05 0c c0 00 00 00 2b 2b` (`excar/captures/hw/2026-10-17-faults.hex` line 30) and GETINFO's stuffed `2b 2b`.

**Opcode whitelist (judge fix, single source of truth):**
- One constant, `kReadOnlyOpcodes = {0xC0 GETINFO, 0x01 READMEM, 0x04 READMEM_EX}`, defined once in `excar_protocol`. **C8 is not included.** No write opcode exists in the code.
- The encoder throws on anything else. `tools/excar_tcp_bridge.py` loads the same list from a shared JSON test vector, and one test checks both against that vector.
- For known firmware (**TFW-P0301**, and the cached `{desc, fwId, fwVer} → useEx` map) the driver goes **straight to READMEM_EX 04**. READMEM 01 is only sent for an unknown firmware, once, at connect.
- An INVCMD during that probe is accepted only if it repeats identically on a second try (read-twice rule), because two bit flips can forge a valid INVCMD. The read mode never changes mid-session.

**Connect sequence**
1. GETINFO `C0`. No reply → "Turn the key fully on". Reply gives protocol v3, buffer 43, "CM7 FreeMASTER".
2. Read mode: cached or known → `04`; else the guarded probe above.
3. Identity: READMEM_EX 18 bytes at 0x7A → FWID 3 / FWVer 1 → table **TFW-P0301**. Read twice, must match.
4. Scales (VoltageScale 100, CurrentScale 10, RpmScale 1, TorqueScale 10) and pointers (faults 0x12F0, alarms 0x12F8, histories 0x1300/0x1400, counters 0x1500/0x157C).

**Polling (lanes modelled on `transaction_engine.dart`)**

| Tier | Blocks (≤ 42 bytes each) | Rate | Lane |
|---|---|---|---|
| Fast | F1 0x0206–0x022F (volts, temps, currents, torque, rpm), F2 0x0246–0x0257 (brake, dir, throttle), F3 0x02F2 (VehSpeedKmh) | 10 Hz | live: 3 tries then stale |
| Slow | S1 inputs 0x01DA–0x01FB, S2 0x0234–0x0267, S3 key/car state + SOC 0x0334, S4 masks 0x12F0 | one per cycle, ~1 Hz each | live |
| Very slow | OperatingTime 0x0040, TotalMeater 0x005C | 10 s | bulk |
| Limit analysis | `SpeedRefRampOut`, `FinalTorqueRef`, `BatUNVDegradeCoeff`, `FinalDegradeCoeff`, `BatPwrOutTorqLimit`, `MotPwrMotTorqLimit`, `McuTorqLimit` | 2–5 Hz, added after M3's drive log | live |
| On demand | fault/alarm history and counters | user action | bulk: 15 tries, read twice |

**Noise rules:** clear input before each send; on bad checksum resend the identical frame, never repair; attempt deadline ~60–80 ms (wire time + latency timer + 30 ms); reconnect after > 3 consecutive failures. Plausibility after decode: reject outside table min/max; reject speed jumps > 8 km/h in 100 ms; cross-check `VehSpeedKmh` against `MotorSpeed / 14.2 × π × 0.58 × 60 / 1000`. Values older than 1 s (fast) or 5 s (slow) are marked stale and greyed.

**Fault history:** keep the raw 28-byte records; code, time, state and currents are trusted; history RPM and voltage (incl. the 0.87 V record) are `unverified` and never on the main dash. Order by ring slot (oldest → newest), times shown as approximate.

**Tables (`excar_tables`):** slim per-firmware JSON (P0301: 945 KB → 328 KB, ~27 KB gzipped), fault JSON (72 rows, English), and `dash_map.json` mapping semantic keys (`speed_rpm → MotorSpeed`, `pack_v → DCVoltage`, …). A ~60-line formula parser handles numbers, `U16<Name>`, `+ - * /`, unary minus, parentheses.

### 4.3 Serial transports

| Target | Transport | Notes |
|---|---|---|
| Head unit, step 1 | `usb_serial` 0.5.2 | No Kotlin; ~12–16 Hz with the default 16 ms FTDI latency. Wraps felHR85 (stale since 2023), so temporary. **Replaced 2026-10-28** by the app's own `cartdash/usb` channel (`packages/cart_usb`): felHR85's unbounded transfers froze the K706 (relay spec §4.4) |
| Head unit, step 2 | `serial_link_android`: ~150-line Kotlin plugin over usb-serial-for-android 3.11.0 | 38400 8N1, DTR on, `setLatencyTimer(1)` (~25 Hz possible), `USB_DEVICE_ATTACHED` filter for 0403:6001 so permission persists; USB ATTACHED/DETACHED drive the link lifecycle |
| Mac | `LibSerialPortLink` (flutter_libserialport 0.6.0) on `/dev/cu.usbserial-*` | Latency not settable (~16 ms). Owner-run sessions only, key on |
| Emulator / bench | `TcpSerialLink` to `tools/excar_tcp_bridge.py` on TCP 5331 (`10.0.2.2:5331` or `adb reverse`) | Bridge parses frames, forwards only the shared whitelist, answers anything else with INVCMD, logs `.hex`. **A plain serial redirect is banned** because it would pass writes through |

### 4.4 Simulators and replay

- **`SimulatedCharger`** (exists, `lester_protocol/lib/src/sim/simulated_charger.dart`) with sped-up cycles.
- **`SimulatedExcarLink`:** a FakeTarget answering READMEM_EX from the RAM in `excar/captures/dumps/2026-10-17-full.json`, plus scripted scenarios: 0→25 mph with the E-curve creep, a hill with sag into the 43.33 V cutback, regen, an injected alarm, and key off/on.
- **`ReplayLink`:** answers by matching request bytes against `excar/captures/hw/2026-10-17-*.hex`, including the bit-flipped replies, for golden tests.
- **Charger replay** from `PacketLog`.
- Source chosen **per bus** with `--dart-define=CHARGER_SOURCE=…` and `EXCAR_SOURCE=sim|replay|bridge|live`, overridable on a developer settings page (e.g. live BLE + simulated controller on the Mac).

### 4.5 Vendor platform (`cart_platform`, Kotlin; macOS no-op)
- Launcher: send `SET_LAUNCHER`; read `persist.sys.qf.launcher`.
- Power: `ACC_ON`, `ACC_OFF`, `READY_GO_SLEEP_PRE`, `sys.qf.is.acc.on`.
- Keys: `android.qf.util.IUtilEventManager` (incl. codes 290+).
- Audio: `android.qf.mcu.IMcuManager` (channel 2 = FM, 4 = Android; volume, mute, tuner `0xA0`/RDS `0xA2`).
- BT music: `com.qf.action.BT.MUSIC.INFO` / `BT.MUSIC.CONTROL` (1 prev, 2 next, 3 toggle, 4 play, 5 pause).
- Reverse camera: `BACKCAR_START` / `BACKCAR_STOP`.
- Approach: **listen first, then send one harmless command (volume)**. Interfaces taken from TheCarLauncher, Dashwheel, celica-dash, rguilbeau/CarLauncher and OpenRadioFM before any new reverse engineering.

---

## 5. Mini-app system and permissions

### 5.1 Why `rfw` (Remote Flutter Widgets 1.1.4)
Release Flutter builds cannot load new Dart code, so "drop a folder in" must mean data. rfw renders only widgets our `cart_ui` catalog defines (keeping the Tesla look), takes input only through `DynamicContent`, and returns only named events. Rejected: separate APKs (own BLE access around us, install prompts, one engine each), WebView (Chromium per view on a Unisoc chip), compile-time plugins (no drop-in). Optional v2 logic: `logic.evc` for dart_eval with read-only bindings; derived values in v1 come from a launcher-side `Formula` widget using the `excar_tables` parser.

### 5.2 Bundle format
```
com.riley.tripcomputer/
  manifest.json
  ui.rfw              (ui.rfwtxt accepted in developer mode, re-parsed on change)
  assets/tile.webp    (ComfyUI, 160 px at ratio 1.0)
  SIGNATURE           (ed25519 over sha256 of the other files; required outside developer mode)
```
```json
{
  "id": "com.riley.tripcomputer", "name": "Trip", "version": "1.0.0", "hostApi": 1,
  "surfaces": { "tile": "Tile", "card": "Card", "screen": "Main" },
  "permissions": ["vehicle.drive.read", "vehicle.pack.read"],
  "events": ["nav.open", "kv.set"],
  "maxRateHz": 2,
  "showWhileMoving": false,
  "art": { "tilePrompt": "trip odometer on charcoal, soft top light" }
}
```

### 5.3 Discovery, registry, lifecycle
- Roots: Android `files/apps/` (store) and `/sdcard/CartDash/apps/` (developer drop-in, `adb push`); macOS `~/CartDash/apps/`.
- `Directory.watch` with 500 ms debounce, plus a rescan when the app resumes.
- **Load pipeline** (any failure = disabled with a reason, never a crash): validate schema and `hostApi` → **reject unknown capabilities** → signature (or developer mode) → decode rfw → every referenced widget is in the catalog → every event used is declared and allowed by the granted scopes.
- **Registry** (sqflite): `{id, version, enabled, grantedPermissions, order, pinned}`. **New apps install disabled**; enabling shows a permission review sheet. Built-in apps (Drive, Charging, Battery, Faults, Media, Settings) register through the same schema, so enable/disable/order are uniform from day one.
- Mini apps receive data **only while visible**, at `min(maxRateHz, scope cap, 10 Hz)`.
- **`showWhileMoving`:** an app not marked safe is replaced by a placeholder above 2 mph.
- Unsigned bundles load only in developer mode and carry a **DEV** badge.
- Ordinary APKs appear in the Apps grid via `queryIntentActivities` (+ `<queries>`), can be pinned to the dock, launch full-screen, and get **no vehicle data** in v1.

### 5.4 Permission model (the hard boundary)

| Scope | Grants |
|---|---|
| `vehicle.drive.read` | `drive.*` (≤ 10 Hz) |
| `vehicle.pack.read` | `pack.*` |
| `vehicle.thermal.read` | `thermal.*` |
| `vehicle.faults.read` | `ctrl.active_faults`, `ctrl.limit_reason`, fault text |
| `charger.status.read` | `charger.*` (live and last known) |
| `battery.health.read` | `health.*` |
| `trip.read` | `trip.*`, `odo.*` |
| `location.read` | `sys.gps` |
| `media.read` / `media.control` | now playing / play, pause, next, prev to `cart_platform` |

Enforcement:
1. **No write vocabulary.** No scope or event exists for controller writes, charger commands, profiles, clock, labels, or raw BLE/serial. The dispatcher is a closed switch: `nav.open`, `nav.back`, `app.open` (whitelisted vendor apps), `kv.set` (own namespace), `media.*` (with `media.control`), `alert.show` (rate-limited), `haptic`. Unknown events are dropped and logged.
2. **Data minimisation:** `DynamicContent` holds only keys under granted scopes.
3. **No initiative over drivers:** subscribing never triggers a read; the poll plan is fixed in `cart_core`. A mini app cannot flood the 38400-baud line or reach fn 36.
4. **Import-boundary test + CI grep:** only `cart_core` may import `lester_protocol`, `lester_ble*`, `excar_*`, `serial_link*`.
5. **Charger commands are built-in only** (§4.1).

### 5.5 Store (after the host is stable)
- Static `index.json` (`{id, version, hostApi, permissions, sha256, url, tile}`), ed25519-signed; public key compiled in, private key held by the owner.
- Install: download → verify signature and sha256 → permission review → unpack to `files/apps/<id>/<version>/`. Previous version kept for one-tap rollback. An update that adds permissions requires review again.
- UI: Apps route with Installed (enable/disable, order, permissions, remove) and Browse.
- Tamper tests fail closed (bad signature, bad hash, permission escalation without review).
- APK installs from the store are out of scope (would need `PackageInstaller` prompts, or test-key priv-app installs).

---

## 6. Launcher shell

### 6.1 Becoming home on QF001
- Manifest: `MAIN` + `HOME` + `DEFAULT` + `LAUNCHER`; `singleTask`, `stateNotNeeded`, `clearTaskOnLaunch`, `excludeFromRecents`, landscape; `USB_DEVICE_ATTACHED` filter for 0403:6001; receivers for `BOOT_COMPLETED`, `com.qf.action.ACC_ON` / `ACC_OFF`.
- Before claiming home: record `getprop persist.sys.qf.launcher` and `cmd package resolve-activity` for HOME, save the stock value in our prefs, and keep a one-line restore command ready.
- First run: send `SET_LAUNCHER` with our package. Add the app to the factory sleep whitelist.
- **Crash-loop guard (Kotlin, before Flutter starts):** if the launcher crashes 3 times within 60 s after boot, broadcast `SET_LAUNCHER` back to the saved stock launcher and post a notification. Settings also has a "Restore stock launcher" button. This matters because the only way back into this unit is wireless ADB.
- Install: normal install during development; `/system/priv-app` over root ADB once stable (keeps USB permission and survives key-off), after the firmware backup.
- Close TCP 9876 before the unit goes in the cart (exit criterion).

### 6.2 Lifecycle
- Drivers run in a **cached FlutterEngine created in `Application.onCreate`**, so telemetry continues while radio, ZLink or the camera is in front. `flutter_foreground_task` (already in Charger Link) is the fallback if the unit kills it. The sleep whitelist and priv-app install are what actually survive standby.
- Key off / `READY_GO_SLEEP_PRE`: flush the recorder, close serial, drop BLE. Key on: reopen both, target < 5 s to live data. Treated as sleep, not reboot.
- Home pressed while home → `onNewIntent` → MethodChannel → pop to the dashboard. `PopScope(canPop:false)` at the root.
- Immersive-sticky only; **no lock-task mode** (it would block CarPlay, radio and settings).
- Later: a speed/charge strip over vendor apps (`SYSTEM_ALERT_WINDOW` + a second engine from `FlutterEngineGroup`).

### 6.3 Layout at 1280x720, ratio 1.0
```
┌──────────────────────────────────────────────────────────────────────────────────────┐
│ StatusStrip 40 px: clock · BLE · serial · key · active-limit chip · alerts            │
├───────────────────────────────┬──────────────────────────────────────────────────────┤
│ CarCard 440 px (always shown) │ AppPane 840 px: current app (built-in or mini app)    │
│  hero render + overlays       │  Home = glance cards from apps exposing a `card`      │
│  speed (≥120 px digits), gear │                                                      │
│  power bar (regen ◄ 0 ► draw) │                                                      │
│  SOC %, pack V                │                                                      │
├───────────────────────────────┴──────────────────────────────────────────────────────┤
│ Dock 72 px: Drive · Charge · Battery · Media · Apps · Settings · (pinned) · volume    │
└──────────────────────────────────────────────────────────────────────────────────────┘
```
UI redraws are capped at 30 Hz regardless of poll rate.

---

## 7. UI and visual direction, ComfyUI pipeline

### 7.1 Look ("Tesla-like, not Tesla")
- Charcoal background `#0E0F11`–`#16181B`, surfaces one step lighter; one cool accent; green for charging and regen; amber for derate and alarms; red only for faults.
- Font: Inter or Manrope with tabular figures. Icons: Material Symbols / Lucide / Phosphor (vector, never generated).
- No Tesla or Bintelli logos, wordmarks or fonts; neither name in the app name.
- High-contrast **day theme** for sun in an open cart, by schedule or GPS sunrise; night swaps only the background.
- While moving: ≤ 3 numbers per tile, text ≥ 24 px, no scrolling.

> **Note (2026-10-17):** the owner overruled this: all apps are available, and look the same, while moving. Only charger commands (Start/Stop/Equalize) are refused while moving.

### 7.2 Screens
- **Drive:** big mph, gear, kW bar centred on zero, SOC and pack V, temperature chip only when warm, and the **limit chip** fed by `ctrl.limit_reason`: "Speed cap 25", "Power limited", "Battery sag", like Tesla's "power reduced".
- **Charging:** see-through side view of the cart with the generic pack slab under the middle bench filling green (§7.3.6), animated charge-port glow; phase track (bulk/absorb/finish/equalize); time left; live V/A from `Heartbeat`; AC volts; hold-to-confirm start/stop/equalize. Out of range: last charge + health.
- **Battery:** `HealthReport` grade, watering and equalize due dates (Charger Link's compact "Log watering" row), cycle sparkline (fl_chart).
- **Faults:** top-down render with the part tinted by mask; name, effect, remedy from `faults/TFW-P0301.json`; history in ring-slot order, times "approx.", unverified fields hidden.

### 7.3 ComfyUI pipeline (corrected 2026-10-17 after the research ran)
1. **ComfyUI exists:** `http://192.168.1.152:8188` (container on zeus, `ssh ril3y@192.168.1.221`), RTX 3060 Ti 8 GB, ComfyUI 0.39. Models: RealVisXL V5 (photoreal), SDXL base, controlnet-union-sdxl-1.0-promax. **No background-removal model yet** (BiRefNet to add). The research agent's "not installed / BEAST 3080 dead" finding was about the wrong machines.
2. **MCP:** zeus's `ycom-gfx` MCP is the X-COM game's palette-locked pixel-art tool — not used, not modified. New small **`cart-gfx` MCP** (Node or Python, runs on the Mac, talks to the ComfyUI HTTP API) with tools: `render_view` (reference photo + view + state), `render_layer` (body/roof/seats/wheels/background/glow), `make_mask`, `remove_background`, `upscale`, `tile_icon`, and `list_recipes`. Every output records model sha256, seed, prompt, ControlNet settings in `art/recipes/*.json` so it can be regenerated.
3. **Proven recipe (2026-10-17 test renders):** RealVisXL V5 + union ControlNet (canny) from the owner's photo, **garage masked out of the edge map**, strength 0.8, end 0.55, 30 steps dpmpp_2m karras, cfg 5.5 → recognisably the owner's cart on a studio background. Known prompt fights (roof colour vs seat colour vs background) are solved by rendering **layers separately**, not by one prompt.
4. **Layered, recolourable views (owner request):** each view = base render in neutral white + per-part masks (body paint, roof, seats, wheels/trim) + shine/shadow layer. Flutter tints masked regions live (colour picker, no re-render), and the same masks drive fault-tint regions and tap targets. States (charge glow, lights, night) are overlay layers.
5. **Cart facts for prompts:** white 2023 Bintelli Beyond, **6 seats in 3 rows** (front + middle benches forward, rear seat facing back, folds to a cargo deck), white roof on black frame, black/white striped seats, lifted on black knobby off-road tyres, black brush guard and grille, glass windshield with wiper. No Tesla/Bintelli/dealer logos — OCR-reject any image with text.
6. **Battery "pack" (owner decision):** never draw real batteries. The x-ray side view shows **one generic pack slab under the middle bench** (Tesla style), chemistry-agnostic. It is the data spot: SOC fill + big %, power flow (in = green while charging, drain while driving, amber on regen), status (Charging / Equalizing or Balancing / Idle / Driving / Fault), time-to-full or range. Pack position/size are per-cart config.
7. **Sizes:** ratio 1.0, ship 1x (hero ~800x450, side x-ray 640x300, top 300x600, tile 160); 2x masters kept off-device. Placeholders at final sizes until art is approved, so no screen waits on art.

8. **Lights indicator (owner request):** the motor controller has no light inputs (checked the full dump), so the signal comes from the **head unit's illumination (ILL) wire**, connected to the cart's 12 V headlight feed. The QF001 firmware reports it as the `com.qf.action.headlight_state` broadcast (verify in M1). `cart_platform` maps it to `body.lights` on the vehicle bus. The hero render shows a **headlight glow/beam overlay layer** and a lights icon in the status strip; the same signal switches the UI to night mode, as in a car. Turn signals or brake lights would need extra inputs (e.g. a small ESP32 reading the 12 V lines) — v2, only if wanted. The head unit's reverse input (`BACKCAR_START/STOP`) is not needed: the controller already reports Forward/Reverse.

---

## 8. Dev and test setup

| Target | Used for | Data |
|---|---|---|
| **macOS desktop**, window fixed at 1280x720 (`window_manager`), plus a debug wrapper forcing devicePixelRatio 1.0 (the Mac monitor reports 5120x1440 at ratio 1.0 per `research-devenv.md`; the wrapper makes it independent of that) | All UI, shell, mini-app hot-drop, goldens, art review | Sim (default), Replay, live BLE via `lester_ble_fbp`, live EXCAR via libserialport (owner sessions) |
| **Android emulator**, new AVD: API 29, arm64, 1280x720, 160 dpi, plain Android (not Automotive) | HOME behaviour, `SET_LAUNCHER` receiver logic (stubbed), sdcard drop-in, registry, store, faked ACC broadcasts | Sim, or Bridge via `10.0.2.2:5331` / `adb reverse`. No USB/BLE passthrough (not viable on Apple Silicon) |
| **Head unit** on a 12 V bench supply, `adb connect <ip>:9876`, `flutter run -d <ip>:9876` | FTDI, BLE, launcher, ACC cycles, vendor services, frame timing, sun readability | Live |

**Tests**
- Existing: 106 `lester_protocol`, 140 `charger_health`, `profile_guard_test.dart`.
- EXCAR: framing/stuffing/checksum vectors from captures; ReplayLink goldens with bit-flipped replies; **shared opcode-whitelist vector** checked by the Dart encoder and the Python bridge; plausibility rejects.
- Boundaries: facade surface test; import-boundary test; mini-app rejection tests (unknown widget, undeclared event, ungranted key, unknown capability, bad signature).
- Flutter goldens at 1280x720 per built-in screen, day and night.
- Scripted drive scenario in Sim (§4.4) for alerts and the limit chip.
- Profile-mode frame timing on the unit: build + raster < 17 ms at p95.

---

## 9. Milestones and exit criteria

| # | Milestone | Exit criteria |
|---|---|---|
| **M0** | **UI mock on the Mac at head-unit resolution, fed by simulators** | `apps/cart_dash` (can start as a standalone folder before the repo move) runs on macOS in a fixed 1280x720 window at ratio 1.0. Shell (status strip, CarCard, AppPane, dock) plus Drive, Charging, Battery and Faults screens with placeholder art. Driven by `SimulatedCharger` and a first `SimulatedExcarLink` playing the scripted 0→25 mph / hill / regen / alarm scenario. The limit chip changes during the scenario. Goldens captured. Owner signs off on the look and layout. No hardware involved. |
| **M1** | **Unit bring-up and hardware probe (read-only)** | Firmware `.pac` + MCU file backed up. `getprop`, `pm list packages`, `dumpsys display`, `dumpsys usb`, `wm size/density`, jack count recorded; Android 10/API 29 confirmed or corrected; firmware updated if too old for `persist.sys.qf.launcher`. First, **unmodified Charger Link** on the unit with a phone paired (fastest BLE answer); then a throwaway no-write probe APK: (a) BLE notifications 10 min with a phone paired; (b) FT232R as 0403:6001, GETINFO + **100 READMEM_EX replies in a row**, RTT and checksum-failure rate logged; (c) `SET_LAUNCHER` holds through 3 reboots and 3 key cycles; stock restore documented. If BLE fails: ESP32-bridge decision recorded. Q6 (power while charging) answered on the bench. |
| **M2** | **Monorepo + drivers** | Workspace root; `app/` → `apps/charger_link`; SDK bumped; `lester_services` extracted read-only; Charger Link builds and behaves unchanged (DEMO spot-check); 106 + 140 tests pass. `excar_protocol/driver/tables`, `serial_link`, `vehicle_bus`, `cart_core`, bridge and table generator done. Mac reads the parked cart with values matching the Python full dump for every fast and slow variable, ≥ 10 Hz for 10 min, rejects logged. Whitelist, facade and import tests pass. 42- vs 43-byte read question answered by one owner test. |
| **M3** | **Realtime dash on the cart (the MVP)** | On the unit: boots into the dash; Home returns to it; crash-loop guard verified by a forced crash; 10 Hz fast / 1 Hz slow on real data with no stale flicker for 10 min (`usb_serial` first); live charging view (if M1 says possible); both links back within 5 s after key off/on, 10 cycles; frames < 17 ms p95 with the hero placeholder. Registry + folder watch skeleton present (built-ins registered). **One recorded read-only 0→25 mph drive** (JSONL + `.hex`); `VehSpeedKmh` confirmed moving or dropped; dominant limit named. |
| **M4** | **Hardening + system install** | `serial_link_android` with latency 1 ms and device filter: no USB prompt after reboot, fast tier ≥ 20 Hz. Priv-app install; sleep whitelist; 7 days of use without restarts; radio, ZLink and reverse camera hand off and return. **Port 9876 closed.** |
| **M5** | **Tesla polish + art v1** | `cart-gfx` MCP on zeus's ComfyUI; hero, top, side and overlays regenerated from `assets.yaml` in one scripted run, no stray text; `limit_reason` validated against the M3 drive log; owner signs off sun readability. |
| **M6** | **Mini apps + store** | Dropped folder appears (disabled) in < 2 s without restart; permission sheet on enable; unsigned / unknown capability / unknown widget / undeclared event / ungranted key all rejected with a reason; `showWhileMoving` placeholder works above 2 mph; 6 live tiles at ≥ 50 fps; two sample apps (trip computer, watering reminder). Signed index: install, update, rollback, re-review on new permissions; tamper tests fail closed. |
| **M7** | **Vendor integration** | Media card via `BT.MUSIC.*` and `mcu_service` routing; volume and FM tuning from our dock; steering keys via `util_service`; optional speed/charge strip over ZLink. Each interface taken from the open-source QF001 launchers first. |

---

## 10. Open questions for the owner (each with a recommended default)

1. **Who owns the charger BLE link when both the phone and the head unit are near?**
   *Default:* the head unit while the key is on; the phone app otherwise. Whoever sees `otherClientSuspected` backs off to last-known values. Clock sync at most once a day from whichever owns the link.
2. **OK to install as a system app (`/system/priv-app`) and update the unit's firmware?**
   *Default:* yes, but only after a full `.pac` + MCU backup, and only once the dash is stable on a normal install (M4).
3. **Is the Summit II mounted on the cart, and should the head unit have power while charging?**
   *Default:* wire a constant 12 V feed plus switched ACC through a 48→12 V converter, so the unit sleeps but can wake for a charging view; confirm the charger type via `SystemProfile.onBoard` and measure standby draw in M1.
4. **Art tool:** build the separate `cart-gfx` MCP against zeus's ComfyUI (and add BiRefNet there), or extend `ycom-gfx`?
   *Default:* separate `cart-gfx`; `ycom-gfx` stays untouched for the game.
5. **Can you supply cart photos (side, both 3/4s, rear, details) and basic measurements, colour and trim?**
   *Default:* yes, photos first for the v1 look lock; tape measurements for a Blender blockout in M5.
6. **Private only, or might the app or store be shared later?**
   *Default:* private, but use permissive-licence models anyway; you hold the ed25519 store key offline; developer mode for unsigned folders allowed on your unit only.

---

## 11. Risks

| # | Risk | Impact | Mitigation | Fallback |
|---|---|---|---|---|
| R1 | BLE central on the SoC radio fails or is unstable while the vendor BT module is busy | No live charger data | M1 test with Charger Link, then the probe APK, 10 min with a phone paired | ESP32 BLE→USB-serial/Wi-Fi relay behind `ChargerTransport`; `lester_ble_fbp` as alternate stack |
| R2 | FT232R not enumerated, permission not persistent, or < 10 Hz on the noisy line | No gauges | M1 100-reply test; device filter; latency 1 ms (M4) | Powered hub; isolated USB adapter or ferrite (decided only after measuring); ESP32 UART bridge |
| R3 | Firmware ignores `persist.sys.qf.launcher` or third-party home; launcher crash loop with no Wi-Fi | Not a launcher / unit stuck | M1 property dump and reboot/key tests; firmware update after backup; crash-loop guard; restore button | `cmd package set-home-activity`, root `setprop`, priv-app |
| R4 | Bit flips + weak checksum put wrong numbers on screen | Misleading gauges while driving | Never repair; range and jump gates; read-twice for bulk and probe; replay tests with real noisy captures | Show stale rather than wrong |
| R5 | Anything writes to the controller or sends fn 36 index ≥ 1 | Changed cart behaviour / charger profile | Single opcode whitelist shared with the bridge; no write API; facade surface test; import boundary; mini apps have no write vocabulary | — (hard rule) |
| R6 | Head unit unpowered while charging | No in-cart charging view | M1 bench test, owner wiring decision (Q3) | Last charge + health; phone owns live link |
| R7 | Phone and head unit fight over the charger | Timeouts, drops on both | Ownership rule (Q1) and back-off | Manual "release link" in settings |
| R8 | UIS7862 can't draw hero + gauges + rfw tiles smoothly | Janky UI | Profile gate at M3 and M6; heavy widgets are native catalog widgets; 30 Hz UI cap; 1x art only | Fewer layers, smaller images, lower update rate |
| R9 | Open root ADB on 9876 left enabled | Root shell for anyone on the Wi-Fi | Closing it is an M4 exit criterion | — |
| R10 | 8 GB 3060 Ti limits models (no big FLUX), zeus busy with other jobs | Slower or lower-quality art | SDXL + ControlNet recipes proven; layers rendered separately; placeholders at final sizes | Mac SDXL drafts; rented GPU (owner choice) |
| R11 | Scope creep: ~13 packages for one hobbyist | Slow progress | M0 mock and M3 real dash come before the full platform; packages stay small and pure Dart where possible | Merge small packages if they don't earn their keep |

---

## Appendix A: "Fast to ~20 mph, then creeps to 25. By design? Is 25 the max?"

From the read-only dump `excar/captures/dumps/2026-10-17-full.json` (TFW-P0301), details in `research-speed.md`:
- **Yes, by design.** `FwdSpeedLimit` = 5341 rpm = **25.5 mph** (41.1 km/h, same as `VehFwdSpeed`); on the road that is about 25 mph.
- **Why the last 5 mph are slow:** the speed command eases in on an E-curve (`SpeedRefRampFilterEnable` = 2, `SoftDriveFilterGain` 0.033 near target vs 0.294 at start); motor current limit tapers from 350 A at 11.5 mph to ~211 A at 20 mph and ~167 A at 25 mph; the motor passes its rated speed (2932 rpm) at 14 mph and field-weakens; the battery caps at 9.6 kW peak and the under-voltage cutback starts at 43.33 V, which a sagging flooded pack can hit, especially when not full.
- **25 is a setting, not the hardware maximum.** The parameter accepts up to 7200 rpm (~34.4 mph) with Engineer access, but 25 mph is the legal ceiling for a street-registered LSV (49 CFR 571.3, FMVSS 500), and it's doubtful this 48 V lead-acid drivetrain would get near 34. Our tools stay read-only.
- **What the dash does:** the M3 drive log identifies the dominant limit, and the limit chip shows it live.
