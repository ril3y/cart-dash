# Dev/test environment for the Bintelli head-unit launcher (Flutter, Apple Silicon Mac mini)

Date: 2026-10-17. Scope: research only (no code, no installs, no hardware touched).

## TL;DR recommendation

Use three run targets with one shared data layer, and make every data source swappable behind a transport interface:

| Target | Use it for | Data sources available |
|---|---|---|
| **A. Flutter macOS desktop, fixed-size window** | Daily UI work, Tesla-style visuals, ComfyUI art, hot reload, golden screenshots | Sim, Replay, Bridge (TCP to localhost) |
| **B. Android emulator (arm64 AVD shaped like the head unit)** | Launcher behaviour (HOME intent, default-launcher prompt), mini-app/plugin loading, APK install/enable/disable "app store", permissions, Android lifecycle | Sim, Replay, Bridge (via `10.0.2.2` or `adb reverse`) |
| **C. Real head unit over wireless adb** | Real FTDI USB serial + real BLE, performance on the weak SoC, sunlight/readability, final test | Real drivers (USB serial + BLE), plus Bridge/Sim fallbacks |

Do NOT try to get the FTDI cable or the Lester charger's BLE into the emulator. Instead run a small **bridge on the Mac** that owns the hardware and exposes it over TCP, and give the app a "remote" transport. The bridge must be read-only, the same as the existing drivers. For the controller side this bridge mostly exists already: `bintelli-excar/server` (FastAPI, SSE stream, simulator mode, writes disabled).

## 1. What the existing code already gives us

### Charger (Flutter/Dart, `chargerconnect`)
- `packages/lester_protocol/lib/src/transport.dart`: `abstract interface class ChargerTransport` covers connect/disconnect, `write(Uint8List)`, and the `responses`/`heartbeats` streams. This is exactly the seam where a simulator, a replay, or a remote transport plugs in. The protocol layer has no BLE dependency.
- `packages/lester_protocol/lib/src/sim/simulated_charger.dart`: `SimulatedCharger implements ChargerTransport` speaks the wire protocol in memory. Options include `cycleLength` (a time-compressed bulk/absorption/finish cycle that repeats), `refuseHistoryWhileCharging`, `multiPacketStyle`, and `degradingHistory`. The app's demo mode already uses it (`app/lib/services/app_services.dart`, `connect_screen.dart`), so the head-unit app gets a realistic "charging" screen with no hardware.
- `packages/lester_protocol/lib/src/packet_log.dart`: `PacketLog` is a broadcast tap of every TX/RX/HB packet, with timestamps. This is the natural format for recording real charger sessions and replaying them later (see section 5).
- `packages/lester_ble/lib/src/reactive_ble_transport.dart`: `ReactiveBleTransport` is built on **flutter_reactive_ble**, which supports **Android and iOS only, with no macOS support** ([pub.dev](https://pub.dev/packages/flutter_reactive_ble)). So on the Mac desktop build there is **no BLE path through lester_ble as it stands**. Real-charger BLE on desktop would need either a second transport (for example `universal_ble` or `flutter_blue_plus`, both of which list macOS) or the bridge described below. That is acceptable: the head unit is Android, where `ReactiveBleTransport` works unchanged.
- `app/` has no `macos/` folder yet. A desktop target needs `flutter create --platforms=macos` in the new app (not done here). Flutter 3.38.9 / Dart 3.10.8 is installed. `flutter config` shows macOS desktop "Not set", which on stable means enabled by default.

### Motor controller (Python, `bintelli-excar`)
- `python/excar/transport.py` has a `Transport` protocol plus `SerialTransport` (pyserial, 38400 8N1, DTR asserted, ~50 ms timeouts) and `LoopbackTransport(target)`.
- `python/excar/simulator.py`: `FakeTarget` is a RAM image that answers GETINFO, READVAR*, READMEM and READMEM_EX. It has `ex_only` / `no_readvar` flags to mimic the real CM7 firmware (only READMEM_EX accepted), an `on_request` hook for animating values, and `writes_seen` to catch write attempts.
- `server/app.py` + `server/API.md` is a **ready-made controller bridge**: `POST /api/connect {"mode":"simulator"|"serial",...}` (serial requires `controller_identified: true`), `GET /api/values`, and **`GET /api/stream?names=...&interval=0.2` as Server-Sent Events** (`sample`/`status`/`error` events, interval clamped 0.05–5 s), plus `/api/faults` and `/api/dump`. Writes are always disabled. `server/run.sh` binds `127.0.0.1:8780` from `.venv`, which already has fastapi, uvicorn and pyserial.
- Captures to replay:
  - `captures/hw/2026-10-17-*.hex`: raw byte logs, `<epoch> tx|rx <hex>` per line. `live.hex` is 104 lines. `tools/replay_capture.py` already re-decodes them.
  - `captures/recordings/sim-demo.jsonl`: a decoded sample stream (header + samples) from the simulator.
  - `captures/dumps/2026-10-17-full.json`: 1,651 vars, key on, parked.
- **Gap:** every real capture is **parked** (neutral, 0 rpm). There is no recording of an actual drive yet (speed, current under load, temps rising). Such a recording is the most valuable test asset for a speedometer/power UI, and making it is the first hardware task once the owner wants one (read-only, through the existing CLI/server).

## 2. Running the macOS desktop build at the head unit's exact size

### Head-unit resolution is still unknown
eBay item 364588508619 returned HTTP 403 to both WebFetch and curl, and web search did not index it, so **its panel resolution and density are unconfirmed**. Common Android head-unit panels are 1024×600 (7–10.1" budget units), 1280×720 (QLED 9/10"), and 2000×1200 ("2K" 10.1/13"). The truth is one adb command away once adb works:
```
adb shell wm size          # physical px, e.g. "Physical size: 1280x720"
adb shell wm density       # e.g. 160 / 213 / 240
adb shell getprop ro.build.version.release   # Android version, for the AVD
adb shell getprop ro.board.platform          # SoC (ums512 / ums9230 / mt6765 / t7 ...)
```
Flutter devicePixelRatio = density / 160. Logical size = physical ÷ DPR. Examples: 1024×600 @160 gives DPR 1.0, logical 1024×600. 1280×720 @240 gives DPR 1.5, logical 853×480.

### The Mac's display makes this easy
`system_profiler` reports the Mac mini's monitor at **5120×1440 with "UI looks like" 5120×1440**, so the macOS DPR is **1.0**. A Flutter window of W×H logical points is exactly W×H real pixels, which gives pixel-true previews when the head unit is also DPR 1.

### How to pin the window and emulate DPR (design, not code)
1. **Fixed window size.** Set the content size in `macos/Runner/MainFlutterWindow.swift` (set the frame and the min/max content size), or at runtime with the `window_manager` package (`setSize`, `setResizable(false)`, `setAspectRatio`). Add a `--dart-define=HU_PROFILE=1024x600@160` so one flag switches between candidate panels.
2. **Device-frame wrapper (debug builds only).** Wrap the root in `FittedBox(child: SizedBox(logicalW, logicalH, child: MediaQuery(data: mq.copyWith(size: logical, devicePixelRatio: huDpr), child: app)))`. Layout then sees exactly the head unit's logical size, and `Image.asset` picks the 1.5x/2.0x variant the head unit would pick. That matters for ComfyUI art exported at several densities. Rasterization still happens at the Mac's real DPR, so text sharpness is not identical, but layout and asset choice are. The `device_preview` package does the same thing with a UI. The hand-rolled wrapper is lighter and avoids a dependency in the launcher.
3. **Optional physical check.** Plug a cheap 1024×600 or 1280×720 HDMI panel into the Mac mini and run the window fullscreen on it. This shows real-size touch targets and readability before the head unit is wired.
4. **Golden/screenshot tests.** `flutter test` with `tester.view.physicalSize` + `tester.view.devicePixelRatio` set to the head-unit profile renders headless goldens of every screen, so changes to the "Tesla look" are visible in diffs.

Desktop limits: no Android intents (HOME launcher, package manager, installing APKs), no Android USB host API, and no `flutter_reactive_ble`. Use the desktop for visuals and data-flow work only.

## 3. Android emulator on Apple Silicon

### What works well
- arm64-v8a system images run natively and fast. Emulator 36.4.9 is installed, with an `android-36 google_apis_playstore arm64-v8a` image and a `Medium_Phone` AVD (1080×2400 @420, a phone, which is the wrong shape).
- **Create a head-unit-shaped AVD**: a custom hardware profile, landscape, `hw.lcd.width/height` = the head unit's physical pixels, `hw.lcd.density` = its density, no keyboard, and the Android API level matching `ro.build.version.release` once known (head units ship Android 10–13 often labelled "Android 13/14"). Use a Google APIs (not Play) **tablet/desktop-style** image. AAOS (Automotive) images are the wrong target: aftermarket head units run ordinary AOSP with a vendor launcher, not Android Automotive.
- The emulator is the only Mac-side place to test **launcher replacement** (`<category android:name="android.intent.category.HOME"/>` + `DEFAULT`, default-home selection, Back/Home behaviour), **mini-app discovery** (package queries, `<queries>`, side-loaded APKs or asset bundles in a watched folder), and **installing/enabling/disabling apps** (PackageInstaller session flow, `REQUEST_INSTALL_PACKAGES`).

### USB passthrough (FTDI): not available on macOS
- The emulator's `-usb-passthrough vendorid=0x....,productid=0x....` flag is documented only in the AAOS guide, and only on a **Linux host** ("connect the dongle to the Linux host machine", Android 13+) ([source.android.com, AAOS passthrough](https://source.android.com/docs/automotive/start/passthrough)). I found no documentation or report of it working on macOS. QEMU's usb-host on Apple Silicon is reported as unreliable/unusable ([QEMU issue 2178](https://gitlab.com/qemu-project/qemu/-/issues/2178)).
- Even if it worked, it would require detaching macOS's FTDI driver, and it would add risk around the noisy line for no benefit.
- **Conclusion:** treat USB passthrough as unavailable. Get serial into the emulator through a TCP bridge (section 4).

### BLE passthrough: possible but fragile. Not recommended as the main path.
- By default the emulator's Bluetooth is **netsim**, a virtual radio. Per the Bumble maintainer: "Netsim behaves as a virtual BT radio … you can't bridge the netsim virtual radio and a USB physical radio." It is either Android→netsim→virtual devices, **or** Android→HCI bridge→USB dongle→real device ([google/bumble#331](https://github.com/google/bumble/issues/331)).
- Real-device path: a **second USB Bluetooth dongle** (not the Mac's internal radio), handed to Bumble with
  `bumble-hci-bridge android-netsim:_:8877,mode=controller usb:0` and `emulator -packet-streamer-endpoint localhost:8877 -avd <avd> -no-snapshot-load`. Start the bridge before booting the emulator. Realtek dongles need `bumble-rtk-util load usb:0` first. On macOS you must also stop the OS from grabbing the dongle with `sudo nvram bluetoothHostControllerSwitchBehavior="never"` ([Bumble macOS notes](https://google.github.io/bumble/platforms/macos.html)). Reports are mixed: one macOS user got it working after the firmware load, another Realtek user never saw devices, and the issue is still open.
- It needs extra hardware, Python packages, and an nvram change, all outside this task's rules. The payoff is small because the head unit itself runs `ReactiveBleTransport` natively.
- **Useful instead:** netsim/Bumble **virtual** peripherals. A Bumble GATT server that imitates the Lester service UUIDs (from `lester_protocol/lib/src/gatt.dart`) could exercise the real `ReactiveBleTransport` code inside the emulator with no radio. That makes it a later option for testing the BLE transport (scan, connect, MTU, notify enable, drops). It is not needed for UI work, because `SimulatedCharger` already covers the protocol.

## 4. Bridge architecture: drivers on the Mac, app anywhere

The app should define its data sources at two levels:

**Level 1, byte/packet transport (for driver development).** The app's own Dart drivers (the lester_protocol client, plus a Dart port of `excar` READMEM_EX polling) run unchanged. Only the bottom transport is remote:
- Controller: a `RemoteSerialTransport` over a TCP socket to a Mac-side process that owns `/dev/cu.usbserial-*`. pyserial (already in `bintelli-excar/.venv`) ships `serial.tools.tcp_serial_redirect` and supports `socket://` / `rfc2217://` URLs. **However, a raw pipe would forward any byte, including writes.** The bridge must parse FreeMASTER frames and **forward only GETINFO (0xC0) and READMEM_EX (0x04)**, answering anything else locally with INVCMD. This mirrors the rule that writes stay blocked. It should keep the existing "controller physically identified" gate, and log tx/rx in the same `<epoch> tx|rx <hex>` format as `captures/hw/*.hex` so every bridge session doubles as a capture.
- Charger: a `RemoteChargerTransport implements ChargerTransport` over a WebSocket. Mac side, a BLE central (Python `bleak` on CoreBluetooth, or a tiny macOS Flutter/Dart app using a macOS-capable BLE plugin) forwards request writes and response/heartbeat notifications. **Defence in depth:** the bridge should decode the function code and refuse fn 36 getProfile with index ≥1 and anything outside start/stop/equalize, clock, and ID labels, even though lester_protocol already enforces this. Note that macOS CoreBluetooth exposes a per-host UUID, not the MAC (`ChargerTransport.deviceId` already allows that).
- Benefit: on the real head unit the same driver code swaps the remote transport for `usb_serial` (Android USB host, FTDI FT232R VID 0x0403/PID 0x6001, supported by usb-serial-for-android) and `ReactiveBleTransport`. Only the bottom transport changes.

**Level 2, decoded telemetry stream (for UI development).** Use the **existing** `bintelli-excar/server` as is: `GET /api/stream?names=MotorSpeed,DCVoltage,...&interval=0.1` (SSE) in `simulator` mode now, and in `serial` mode later. The Flutter app needs only an SSE client. Treat this as a dev convenience, not the shipped architecture, because the product must not need the Mac.

**Reaching the bridge:**
- Emulator: host loopback is `10.0.2.2` (the server's default `127.0.0.1` bind works).
- Emulator **and** real head unit: `adb reverse tcp:8780 tcp:8780` lets the app always use `127.0.0.1:8780`, also over wireless adb. Prefer this over binding the server to `0.0.0.0`.
- Desktop: plain `localhost`.

## 5. Simulators and replay (no hardware)

| Source | Exists? | Notes |
|---|---|---|
| Charger sim | Yes: `SimulatedCharger(cycleLength: Duration(minutes: 3))` | Runs in-process on every target (desktop, emulator, head unit). Use it for "Charging" screen work. |
| Controller sim | Yes: `FakeTarget` via the server's `mode: simulator` | Animates through `on_request`. For in-app use without the Mac, port a minimal Dart `FakeTarget` that serves READMEM_EX from the TFW-P0301 RAM image in `2026-10-17-full.json` (addresses come from `protocol/vartables_excarlive/*.json`). |
| Controller byte replay | Partly: `captures/hw/*.hex`, `tools/replay_capture.py` | A `ReplaySerialTransport` that answers each request with the recorded response for the same request bytes (keyed by request, not by time) keeps the full Dart decoder under test against real, noisy bytes, including checksum-failure retries. |
| Controller sample replay | Partly: `captures/recordings/*.jsonl` | Replay at 1×/4× speed into the UI. **Needs a real driving recording.** |
| Charger packet replay | Format exists (`PacketLog`) | Record a real charge session to file through PacketLog and replay it as a `ChargerTransport`. History/settings reads are request/response, so match on request bytes. |
| Scenario generator | No | A scripted "drive" scenario (accelerate to 25 mph, hill, regen, low-voltage cutback near 43.3 V, fault injection from `excar/faults.py`) is cheap and very useful for designing alerts and the speed/power gauge. |

Suggested app-side interface: one `VehicleDataSource` per domain (`ControllerSource`, `ChargerSource`) with implementations `Live`, `Bridge`, `Sim`, `Replay(file, speed)`, chosen in a dev settings panel or with `--dart-define=DATA=sim|replay:<file>|bridge:<url>|live`.

## 6. Deploying to the real head unit

- **Wireless adb is the likely path.** Head-unit USB ports are usually host-only (for the FTDI cable, dongles, sticks), so adb-over-USB often needs a special OTG port or cable, if one exists at all. Flow:
  1. Open the hidden Factory/Developer settings. The password varies by vendor/batch (often quoted as 8888, 7890, 3368, 1617, 126, 0000). These are unverified forum lists ([elektroda Q&A](https://www.elektroda.com/qa,7010-multimedia-developer-passwords.html), [android-headunits.com USB debugging](https://android-headunits.com/usb-debugging-mode-on-android-head-unit/)), so confirm on the unit.
  2. Android 11+: Developer options → Wireless debugging → `adb pair <ip>:<pairport>`, then `adb connect <ip>:<port>`. Older units: a vendor "ADB over network" toggle, or `adb tcpip 5555` after a one-time USB connection.
  3. `flutter run -d <ip>:<port>` gives hot reload on the unit, and `flutter install` / `adb install -r` for release builds.
  4. Put the Mac mini and the head unit on the same Wi-Fi (or the Mac's hotspot in the cart). Reserve a DHCP address for the unit.
- **Mirroring for screenshots/demo:** `scrcpy` (not installed; installing is out of scope) mirrors and controls the unit from the Mac over the same adb link.
- **Launcher safety net:** before setting our app as default HOME, check `adb shell cmd package resolve-activity -a android.intent.action.MAIN -c android.intent.category.HOME` to see what the vendor launcher is, and keep `adb shell cmd package set-home-activity <vendor/activity>` handy to restore it. Some vendor launchers also own the MCU/CAN/steering-wheel services, and replacing them can break radio/reverse camera. Test that in a revertible way.
- **Real drivers on the unit:** FTDI through the Android USB host API (`usb-serial-for-android`; Flutter plugin e.g. `usb_serial`), with a `device_filter.xml` for VID 0403/PID 6001 so attach-time permission is automatic for the launcher. BLE through the existing `ReactiveBleTransport`. Some head units ship old Bluetooth stacks, so test scan/connect early.

## 7. Recommended concrete setup (in order)

1. **Get the panel facts** (`wm size`, `wm density`, Android version, SoC) the first time adb reaches the unit. Until then, design against **1024×600 @ DPR 1.0** and **1280×720 @ DPR 1.0/1.5** profiles.
2. **New Flutter app** with `android` + `macos` platforms. Add a dev-only device-frame wrapper and a `HU_PROFILE` define, and fix the macOS window to the profile (the Mac display is DPR 1, so it is pixel-true).
3. **Data layer first:** `ControllerSource` / `ChargerSource` interfaces with `Sim` (SimulatedCharger + a Dart FakeTarget port), `Replay`, `Bridge`, and `Live` implementations.
4. **Bridge:** start with the existing `bintelli-excar/server` (simulator mode, SSE). Add the read-only filtering TCP serial bridge and the charger WebSocket bridge only when Dart drivers need live hardware off the head unit.
5. **Emulator:** create a head-unit-shaped arm64 AVD. Use it for launcher, mini-app folder, and app-store install/enable flows, with data over `adb reverse` or `10.0.2.2`. Skip USB and BLE passthrough.
6. **Head unit:** wireless adb plus `flutter run`. Real FTDI and BLE are tested only here.
7. **Record a read-only drive session** (controller SSE → jsonl, and raw hex) plus a real charge session (PacketLog). These become the replay fixtures and golden-test inputs.

## 8. Open questions

- Exact head unit model, resolution, density, Android version, SoC/RAM (the eBay page is blocked to automated fetch; the owner can paste the specs or run the adb commands above).
- Does the head unit have an OTG/debug USB port, or only host ports? (This decides USB vs wireless adb.)
- Does the vendor launcher host the MCU/CAN/steering-wheel/radio/reverse-camera services? (Risk for launcher replacement; feeds the "reverse engineer audio/radio apps" track.)
- Is the head unit's Bluetooth chip shared with its phone/A2DP stack, and does it allow a concurrent BLE central connection to the charger? (Test early.)
- Can the head unit's USB host power the FTDI cable reliably, and does the unit keep USB powered across ACC-off/sleep? (This affects the "key must be fully on" behaviour.)
- Mini-app format: separate APKs (needs the PackageInstaller flow and user confirmation unless system/rooted) vs. in-process plugin bundles (Dart can't load code at runtime in release builds, so these would be declarative/JSON+assets or a JS/Lua/WebView runtime). This belongs to the architecture track, but it decides what the emulator must exercise.

## Sources
- Local: `chargerconnect/packages/lester_protocol/lib/src/{transport.dart,sim/simulated_charger.dart,packet_log.dart}`, `chargerconnect/packages/lester_ble/lib/src/reactive_ble_transport.dart`, `chargerconnect/packages/lester_ble/pubspec.yaml` (flutter_reactive_ble ^5.4.2), `bintelli-excar/python/excar/{transport.py,simulator.py}`, `bintelli-excar/server/{app.py,API.md,run.sh}`, `bintelli-excar/tools/replay_capture.py`, `bintelli-excar/captures/{hw/*.hex,recordings/sim-demo.jsonl,dumps/2026-10-17-*}`, `~/.android/avd/Medium_Phone.avd/config.ini`, `~/Library/Android/sdk/emulator/source.properties` (36.4.9).
- [flutter_reactive_ble on pub.dev](https://pub.dev/packages/flutter_reactive_ble): Android/iOS only.
- [AAOS emulator USB passthrough](https://source.android.com/docs/automotive/start/passthrough): `-usb-passthrough vendorid=,productid=`, Linux host.
- [QEMU issue 2178](https://gitlab.com/qemu-project/qemu/-/issues/2178): USB passthrough on Apple Silicon unusable.
- [google/bumble#331](https://github.com/google/bumble/issues/331): netsim vs HCI bridge, commands, mixed results.
- [Bumble on macOS](https://google.github.io/bumble/platforms/macos.html): `bluetoothHostControllerSwitchBehavior=never`.
- [elektroda head-unit developer passwords](https://www.elektroda.com/qa,7010-multimedia-developer-passwords.html), [android-headunits.com USB debugging](https://android-headunits.com/usb-debugging-mode-on-android-head-unit/): low-confidence password lists.
- eBay 364588508619: HTTP 403 (not retrieved).
