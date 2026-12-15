# Still to do

The one list of open work for Cart Dash on the owner's cart.
- Updated as items land; a done item moves to "Recently done" with its commit.
- The details live in the linked specs; this page is the index.
- Last updated **2026-12-14** (branch `feature/live-data`). The sections below
  "Since 2026-11-07" were last reviewed on 2026-11-07 and may be out of date.

Legend:
- 🧑 needs the owner or the cart;
- 🛠 build work;
- 📐 designed, not built;
- 🔒 hardening/safety.

## Since 2026-11-07 (added 2026-12-14)

**Landed** (merged to `main` in `18e2504` unless noted):

- 🛠 Drive modes (Chill / Standard / Sport): a guarded writer, compiled in only with
  `CARTDASH_CONTROLLER_WRITES`. The parked-test probe and the pedal offset are operator commands
  that also need `CARTDASH_PROBE_TEST`. The default build stays read-only.
  [spec](specs/2026-11-26-drive-modes.md)
- 🛠 Trip range, weather and tides on real data; scoped alerts; fresh-only charging status;
  Wi-Fi network details; the pedal test tool.
- 🛠 Charge history from the charger (missed charges), **with the import switched off**
  (`kChargeHistoryImport`).
- 🛠 Mini apps, slice 1: loader, manifest, catalog and a sample ([doc](mini-apps.md)). The
  "Nothing built" under Apps below is out of date.

**On `feature/live-data`, not merged yet** (all cleared by Codex review):

- 🔒 The charger clock check: each history read **attempts** to measure the Lester's clock.
  It gets one only when the head unit's hardware clock is verified, the charger is idle, its
  elapsed-time reading is supported, and the snapshot holds still while it is read
  (`lester_history.dart`); otherwise that read has no clock evidence. Records keep the
  charger's raw times; one is matched to a dash session only when a check from the same log
  era covers it closely enough, otherwise it stays unresolved. Dash sessions record whether
  the dash clock was confirmed. Database v4. The import is on since 2026-12-15 (owner),
  installed on the dash.
- 🔒 Controller USB port ownership: a port is never reopened while an earlier one may still
  hold it, and a stop reports a port it could not release.
- 🛠 Messages read state (heard / read) through `MessageStore.markMessageRead`.

**Open:**

1. 🧑 Confirm on the cart that a real clock check gets logged now that the import is on:
   a stored check for the Lester and the main pack in the current era
   (`SqliteLogStore.clockChecks`), or a dated "from charger history" row whose time the
   app corrected. A missing "charger clock not checked" note is not proof: "Date unsure"
   and "Time unknown" rows leave it out too.
2. 🛠 TripAnalyzer fix (review item 15): waiting for the owner's direct confirmation.
3. 📐 Modularity plan, slices 0–7: a charge lifecycle contract, an always-on battery state
   publisher, a cart setup page with chemistry and installed devices, capabilities and device
   apps, analytics coverage, real charge level, and the controller boundary.
   **Landed (slices 0–1, reviewed):** the charge contract on the bus (`battery.charge_phase`,
   `battery.charge_outcome`), per-field observation times in pack fusion
   (`packages/cart_core/lib/src/pack_fusion.dart`), the Lester adapter that turns the
   charger's stages into that contract, the estimator and the charge detector reading the
   contract instead of stage names (`packages/cart_log/lib/src/detector.dart`).
   **Cart setup:** the saved setup now supplies pack calibration and selects
   the installed controller, charger, monitor and relay. Absent and unsupported
   devices leave the other roles running. Settings › Cart setup edits and transfers
   the portable configuration. The full always-on publisher, device apps and
   live drivers for new device families remain open.
4. 📐 Docs: the index (`docs/README.md`), reference pages generated from the code
   (`docs/reference/`), architecture, safety, glossary and `AGENTS.md` are written (in review).
   Still to come: task guides, one per extension point as each slice creates it, and
   a "port to a new cart" guide.

## Next up (agreed order, as of 2026-11-07)

1. 🧑 **Pack model on the cart** (`feature/pack-model`, installed 2026-11-06 21:40). Seen so far:
   the arch SOC held 99 % and "To full" was sane; a drive (trip 73) recorded `battery.*` with
   71 resistance steps. **One charge opened three sessions** (60/65/70): the install restart,
   a start the detector took from the controller's idle and never dated back, and the unit going
   down at 22:19 then waking into the Lester's finish-stage pulses. Fixed in `d1dc376`
   (backdate past a known start; reopen a closed charge the count ties the new one to). Still to
   watch: the next charge is one session; `battery.state` flips to `resting` the same second a
   finish pulse reads 0 A (22:15:54, 22:17:11), which the model's hold rule should prevent and
   a replay (`pack_fusion_pulse_test.dart`) does not reproduce. Rows 60 and 65 on the unit are
   leftovers (70 is the whole charge: 42.5 Ah, 4 h 2 m).
   [spec](specs/2026-10-27-pack-data-model.md)
2. 🛠 **Pack health from the dash's own sessions**, so the live cart gets a grade without the
   Lester's history. Today it says "needs the charge history".
3. 🛠 **BMS support with scan-and-pick setup** (Settings › Battery › Add a battery):
   - a new `battery_bms` package over the owner's `bms_core` drivers, pushing `PackReading`s into a
     `PushedPackAdapter(PackRole.bms)`;
   - bench-tested on the Lossigy (JBD BMS).

   [spec](specs/2026-10-27-battery-sources.md) step 2
4. 🛠 **Victron shunt** (`victron_ble`, passive adverts). Battery-sources step 3.

## Needs the owner or the cart 🧑

- **USB channel on the K706** (`cartdash/usb` replaced usb_serial/felHR85, 2026-10-28, `fix/usb-hang`):
  - controller cable: 38400 8N1 and live data as before (the FTDI baud divisor and status-byte
    stripping are new code);
  - relay box: connects, no resets over open/close cycles; unplug a hung box (or hold it in reset)
    and the dash stays responsive, shows "Not connected", and reconnects on replug.
- **Measurements:**
  - **Tire size**, for the cart setup page and the speed check.
  - **Meter checks:**
    - G2 B+ constant with the key off?
    - the 12 V converter;
    - resting pack voltage;
    - key-switch current.

    These decide "stay on while charging" and the key fob relay.
- **Live tests:**
  - **Second phone pairing:** does the unit show a PIN or a code?
  - **Key-off sleep tests S1–S6** (logged to a file on the unit).
    [spec](specs/2026-10-26-wake-and-cart-key.md)
  - **First real drive** with the Trips app and the new SOC estimate. Trips are built but haven't
    been driven on the cart yet.
  - **First full charge** after the estimate went in: it should hold 99 % until equalize, then pin
    100 %.
  - **Messages on the unit** ([spec](specs/2026-10-27-messages-app.md) §12, built on
    `feature/messages-app`):
    - Hear: Google TTS is the engine; check an offline English voice speaks (no voice: Hear is
      hidden, never a dead button);
    - the DM chime (ToneGenerator on the notification stream): audible over the music, and how the
      QF routes and ducks it;
    - a DM wakes the dimmed screen; the banner over Map and Media while driving;
    - end to end with a handheld over the relay box: a DM both ways, Delivered from the handheld,
      a box restart mid key exchange (Not sent, "relay box restarted").
- **Decisions:**
  - **Dim level at night** (the Dim tile is 5 %): right or not?
  - **Relay box firmware split:** one decision. [spec](specs/relay-box-firmware-split.md) §6
- **Hardware choices:**
  - **Key fob boards** (nRF52840 module + button fobs + KSI relay), once chosen.
  - **Headlights:** wire the ILL input (G4), or use the relay box.

## Head unit (K706)

- ✅ **Time zone:** `persist.sys.timezone` read `America/New_York` on 2026-12-15 (setup details
  step 9). What wrote it is not recorded.
- 🧑 **Android's Home pin:** on 2026-12-15 the vendor Home key's prop and `launcher_default_app`
  both named Cart Dash, but Android's HOME intent resolved to the chooser (the `set-home-activity`
  pin is gone). Re-pin with step 7's step 3, with the owner's OK, and note what shows straight
  after the next boot.
- 🛠 **Sleep whitelist and ACC:**
  - put Cart Dash on the vendor's sleep whitelist (`/great/sleep/sleep_whitelist`);
  - handle the `ACC_ON` / `ACC_OFF` / `READY_GO_SLEEP` broadcasts.
- 🛠 **Stay on while charging,** so charge curves get recorded. Needs the B+ meter check, then B+/ACC
  fed from a supply that's live while charging.
- 🛠 **Warn when the controller port is in device mode.** On 2026-10-27 the unit came back from a
  reboot with `persist.sys.qf.usb.debug=true` and the port in device mode, so the controller cable
  had vanished.
  - Cart Dash doesn't set that flag. Something else did, and it took effect at the reboot.
  - The fix was trap 2 in the setup details (`docs/head-units/k706-setup-details.md`).
  - Cart Dash should notice (`musb_mode` = `device`, or the flag true) and post a Control Center
    notice with the fix, instead of silently showing "—".

## Decoupling the hardware ([spec](specs/hardware-profiles.md) §5)

| Slice | What | State |
|---|---|---|
| 1 | Auto-detected head unit | ✅ built |
| 2 | Head-unit facts as data (`assets/head_units/k706.json`) | 🛠 |
| 3 | Cart profile v2 (`controllerLink`, `charger`, `lights`, `relayBox` blocks) | 🛠 (only `controller`, `inputs`, `battery` exist) |
| 4 | Cart profile store (per-device file, backup); the charger choice moves out of Settings | 🛠 |
| 5 | Sources derived from head unit + profile; hidden Developer page for sim/replay/bridge | 🛠 |
| 6 | Controller tables from the manifest, not `kKnownTables` | 🛠 |
| 7 | Speed cap, gear ratio and tire size read from the controller | 🧑 needs the variable names verified on the cart |
| 8 | Headlights from the ILL wire | 🧑 wire not connected |
| 9 | Relay box channels in the profile | 🛠 board flashed with BM2 (bench, 2026-10-27); Cart Dash side built in sim on `feature/relay-box` (accessory map in Settings › Relay box, not yet in the cart profile) |
| 10 | Battery health from the profile's chemistry | ✅ `7b90124` |

Settings › Cart setup covers the pack and installed devices. Cart model and tire size remain open.

## Apps

- 📐 **Mini apps and the app store (M6)** ([design](specs/2026-10-17-cart-dash-design.md) §5, M6;
  [research](research/research-pluginarch.md)). Slice 1 is built (see `docs/mini-apps.md`);
  the store is not.
  - Apps are data, not code: `manifest.json` + a Remote Flutter Widgets UI, drawn with Cart Dash's
    own widgets.
  - They can only read the bus within their granted scopes (`vehicle.pack.read`, …), and can never
    write to the controller or charger.
  - **Store:**
    - a GitHub repo (e.g. `ril3y/cart-dash-apps`), one folder per app;
    - CI publishes a signed `index.json` and zipped bundles (sha256 + ed25519) to Releases or Pages;
    - on the dash: a Store page, a permission sheet, download, verify against a pinned key, install,
      update, rollback, enable/disable.
  - First apps: trip computer, watering reminder.
  - To do: write its own spec (repo layout, manifest schema, signing, host runtime), then build the
    host.
- 🛠 **Relay box, next** ([spec](specs/relay-box-and-mesh-integration.md) §14; built in sim on
  `feature/relay-box`):
  - 🧑 P1b on the QF001 with the relay board over USB: enumeration and permission, output with
    DTR high/RTS low, zero resets over 200 opens (the plugin raises DTR+RTS together on open),
    a torn `send` not completed on reconnect;
  - 🧑 wire the running lights to the box through CH1's **NC** contact (they stay on if the box
    or head unit is off) and the head unit's ILL input to the headlight feed;
  - USB-only (owner, 2026-10-27): set the box's `ble mode off` on the bench once BM2's
    reboot-on-`ble mode off` bug is fixed;
  - a `bm2_tcp_bridge.py` tool (relay `bridge` mode); close the USB port before head-unit sleep.
- 📐 **Control Center:** optional tide and supermoon notices.
- 📐 **Location and ambient:** the slices not yet built.
  [spec](specs/2026-10-26-location-and-ambient-design.md)
- 📐 **Wi-Fi preferred networks.** [spec](specs/wifi-preferred-networks.md)
- Media: seek isn't possible on the QF Bluetooth module (read-only). Nothing to do unless another
  head unit supports it.

## Code quality (from the 2026-10-27 review, [report](quality/2026-10-27-code-smells.md))

Each needs a check on the cart:
- 🛠 Android channels: old listeners and loops keep running after the activity is recreated. Tear
  them down.
- 🛠 Two `setprop` / binder calls block the UI thread. Move them off it.
- 🛠 The charge and trip history views read SQLite inside `build()`. Cache them and read off the UI
  thread.

## Hardening 🔒

- **Close adb over the network (port 9876).** Today it's root access for anyone on the same Wi-Fi.
  Do this before the cart is out regularly, and keep a documented way back in.
- **Install as a system app** (`/system/priv-app`), after a fresh full backup. (Design M4.)
- **Seven days of use without a restart,** and radio / ZLink / reverse camera handing back to the dash.

## Controller link states

With the key off and the head unit on ACC, the FTDI cable stays on USB but the controller is
unpowered and silent. The protocol has no "key off" answer (KSI is read from the controller
itself, and `body.acc` is high in ACC mode), so silence on a present cable is the signal.

| `ctrl.link` | `ControllerState` | Figures | Status bar | Stage |
|---|---|---|---|---|
| `none` | no cable | blank | board ✕ "No controller" | — |
| `connecting` | connecting | as they are | board ⟳ | — |
| `off` | cart off | blank | key-off glyph, dim, "Cart off" | "Cart off" under MPH |
| `connected`, a fast key fresh | live | live | nothing | — |
| `connected`, none fresh; or `lost` | stale | last value, dimmed | `lost`: board ✕ amber | — |

- **Timeouts:** fast keys age out after 1 s, slow after 5 s (the bus sweep). More than 3 failed
  reads in a row (under 1 s of silence) end the session as `lost`; the reconnect's GETINFO
  (15 tries, about 1.3 s) with no reply makes it `off`.
- **Cart off:** retries stay `off` (no `connecting` flicker) and are spaced 4 s apart instead of
  2 s. Each is still only the GETINFO read frame.
- **Blank** means `BusModel` returns no value for drive.*, pack.*, fault.* and the ctrl.* readings.
  The odometer and key-on hours stay, dimmed. The SOC estimate shows only while the controller
  is live or the charger is plugged in and fresh. A BMS or shunt SOC always shows.
- **No cable:** the app's USB link throws `UsbCableAbsentException` (a
  `SerialLinkAbsentException`), so it reads `none`, not `lost`.
- **Recovery (2026-10-31):** every reconnect closes the old port and opens a fresh connection
  (`SIO_RESET`, 38400 8N1, DTR/RTS), so a wedged FTDI or a dropped session comes back by itself.
  The one stuck case was below that: a USB permission request at boot that Android never answered.
  The old native code kept every later open waiting on it, so it showed "Lost" until a replug.
  `UsbChannel` now asks for one device at a time and gives up on a request after 20 s, so the next
  attempt asks again. Reconnects are logged at a low rate as `controller link: ...` (tag `flutter`),
  and permission requests as tag `CartUsb`.
- **Open:** a key-off signal that doesn't depend on silence. Candidates: the QF `ACC_OFF` broadcast
  (only says the head unit's ACC dropped) or a separate key-sense wire. The trip detector
  (`cart_log`) still treats `off` like no controller, falling back to `body.acc`.

## Recently done

| When | What | Commit |
|---|---|---|
| 2026-11-06 | One pack data model: `PackReading` + `PackFusion` (charger and controller adapters, `PushedPackAdapter` for a BMS/shunt) publish `battery.*` with one sign; estimate, charge/trip detectors and analyzers, charts on `battery.*`; v1 sessions through `LegacyPackMap`; "same math, different devices" and "no device names" tests; lone pack-voltage spikes held back | `ee062ef`, `d8e13d7`, `a448a15` |
| 2026-10-31 | Controller "Lost" until a replug: an unanswered USB permission request at boot is now re-asked (one device at a time, 20 s cap); reconnect log in logcat | `fix/controller-relink` |
| 2026-10-28 | USB hang fix: own `cartdash/usb` channel (bounded kernel transfers, no USB I/O on the main thread) replaces usb_serial/felHR85 for the relay box and the controller cable; a hung box shows as not connected and reconnects | `fix/usb-hang` |
| 2026-10-28 | Cart off (key off, ACC): `ctrl.link` `none` / `off` told apart; controller figures and the estimate's SOC blank while off; calm "Cart off" on the stage and status bar; quieter silent retries | `feature/controller-silent` |
| 2026-10-27 | Messages app (MA1-MA5): SQLite history, two-pane chat with the dash's ASCII keyboard and quick replies, send states with earned checks, banner/chime/wake/notices, Hear (Android TTS), rail badge, Home widget; `SimMeshKnobs` seam for the sim box | `706f5f6`, `0ad8627`, `37ac57a`, `0367ca1` |
| 2026-10-27 | Relay box taken into use on its own over USB ("Connected"); per-light rules (On when key on / headlights / dark, Off when charging / headlights off; running lights on with the key, off while charging); low beams sensed from ILL (no relay headlights, no headlight automation); running lights on the box through NC (inverted); light telltales on every screen; Lighting on the rail when a box is connected | `feature/lighting-auto` |
| 2026-10-27 | Relay functions as bus signals (telltales, cart lights), USB-only, Messages contract in cart_core | `8e1f271`, `072e4a4` |
| 2026-10-27 | Relay box in the app (sim): Lighting accessory grid with every tile state and a Home widget, Settings › Relay box, Data sources row, status glyph, notices, 303A:1001 device filter | `71cc4ee` |
| 2026-10-27 | `cart_mesh`: USB transport to the relay box (DTR high, RTS low, always draining) | `9ded0d6` |
| 2026-10-27 | Relay box core: `accessory.*`/`relay.*`/`mesh.*` keys, ConsoleGuard, AccessoryService, MeshService, claim-once ports | `4924bb6` |
| 2026-10-27 | `bm2_client`: BM2's console client ported at `c63d0f1` with parity tests, plus FakeNode | `e7a8666` |
| 2026-10-27 | Waveshare relay board flashed with BM2 `waveshare_s3_relay_6ch` (worktree `a8da661`); node `731DC481527571B5`, RELAY_1–6 listed, synced with bench node `F125F31E…` over LoRa. Factory image backed up to `/Volumes/External/projects/firmware-backups/` | bench |
| 2026-10-27 | HUD inside the app card + power bar (green draw / red regen) | `bbcda19` |
| 2026-10-27 | Home key = the rail's Home icon (also closes Control Center, wakes the screen); physical key to confirm | `4d90590` |
| 2026-10-27 | Settings › Data sources: "Use Cart Dash as the home screen" (from another session) | `1f9a6f1` |
| 2026-10-27 | Idle dim wakes on any roll (> 0.3 mph), a pedal press, a gear change and key-on; a manual Dim stays dim | `2e431bc` |
| 2026-10-27 | Controller cable back: the USB port was in device mode after a reboot (`persist.sys.qf.usb.debug` true); flag back to false, port to host | on the unit |
| 2026-10-27 | Specs: one pack data model; battery sources (estimate / BMS / shunt) | `905029c`, `47699f1` |
| 2026-10-27 | Battery SOC estimate (no monitor) + profile chemistry/monitor; battery health from the profile | `7b90124` |
| 2026-10-27 | Control Center full-width overlay; Island waves kept off the sand | `8512b1b`, `7462e3b` |
| 2026-10-27 | Android status bar and shade moved off screen (`wm overscan 0,-72,0,0`) | on the unit |
| 2026-10-27 | Lint, coverage and code-smell pass | tags `snapshot-2026-10-27-*` |
