# Hardware profiles: from hardcoded hardware to three data layers

> **Status: partly built.** Last checked against code: 2026-12-14, `feature/live-data` at `b3c5d7c`.
> Slices 0, 1 and 10 are built (slice 0: the `controller` and `inputs` blocks of the cart profile); the rest is still design. Row 49 (the wrong ILL comment) has been fixed since. The file:line citations below are pinned to `82c56a9` and may have moved. What is left is tracked in `docs/still-to-do.md`.

**Original status:** DESIGN, 2026-10-26. Analysis and migration plan only; no code has changed. Builds on
`docs/specs/head-unit-abstraction.md` (the HeadUnit class and its detection; read its "Owner
decisions (2026-10-26)" section first), `docs/head-units/k706.md`, `docs/carts/owner-cart.md` and
`docs/controller/input-mapping-2026-10-26.md`. File:line citations are against `feature/live-data`
at `82c56a9`.

## 1. The model

Three layers. Each has one owner and one way of being chosen. Nothing in one layer names a value
that belongs to another.

| Layer | What it describes | How it is chosen | Who may change it | Where it lives |
|---|---|---|---|---|
| **Head unit profile** | The Android box: display, launcher takeover, BT/media adapter, audio/EQ/amp, tuner, ILL, reverse cam, sleep whitelist, USB-host serial support, Wi-Fi management, time, hidden menus | **Auto-detected** from `Build.*` + a getprop allowlist | Nobody at runtime. Developer override only through `--dart-define=HEAD_UNIT=<id>` | Code: `apps/cart_dash/lib/src/head_unit/`; data: `apps/cart_dash/assets/head_units/<id>.json` |
| **Controller model data** | A controller firmware family: variable table, fault table, semantic dash keys, poll lists, vendor-default input meanings, read mode | **By the controller's own GETINFO identity** (FWID/FWVer → `TFW-Pxxyy`, plus SWID / ConfigurationID) | Nobody at runtime. Regenerated from vendor tables by `packages/excar_tables/tool/generate.dart` | `packages/excar_tables/assets/` (bundled into `assets/excar/excar_tables/`) |
| **Cart profile** | This one cart: art, pack, limits, map, expected controller identity, input map, light sources, relay channels, charger, controller link | Bundled default, replaced by a per-device copy the input-mapping wizard writes | The owner, through the wizard's review/confirm step (later also a profile editor) | Bundled: `apps/cart_dash/assets/cart/cart_profile.json`; per device: `<app support>/cart/cart_profile.json` |

Two more buckets hold everything else:

- **App logic (stays code).** Behaviour that is true on every unit and cart: read-only guards,
  stale/fresh rules, the limit-chip derivation, theme rules, unit conversions.
- **Developer-only.** Simulator, replay, bridge, scenario, forced head unit. Reachable through
  `--dart-define` and a hidden developer page, never in the normal Settings list.

Normal operation derives every data source from (detected head unit) + (cart profile):

```
controller source = live   if headUnit.usbHostSerial supports cartProfile.controllerLink
                  = sim    otherwise (Mac, unknown tablet, tests)
charger source    = live   if cartProfile.charger != null and headUnit has BLE
                  = sim    otherwise
gps               = live   if headUnit.gnss
lights input      = from cartProfile.lights.sources, each gated on the head unit / relay box having it
```

`SourceConfig` stays as the developer override on top of that result.

## 2. Inventory

Classification key: **HU** head unit profile · **CM** controller model data · **CP** cart profile ·
**APP** app logic (stays) · **DEV** developer-only · **CHG** charger model (charger-kit; same role
as CM for the charger). "Settings-exposed" marks a hardware choice the owner can currently change
in the UI.

### 2.1 Platform branches standing in for "which device"

| # | Where | What is hardcoded | Class | Note |
|---|---|---|---|---|
| 1 | `apps/cart_dash/lib/main.dart:49` | `Platform.isMacOS` → fixed 1280×720 window | HU (dev host) | `MacDevHeadUnit.display` |
| 2 | `main.dart:53-55` | `Platform.isAndroid` → `immersiveSticky` | HU | `drawsOwnStatusBar` / `applyImmersive()` |
| 3 | `main.dart:83-85` | `Platform.isAndroid` → live GPS | HU | `gnss` capability; `GPS_SOURCE` define stays DEV |
| 4 | `main.dart:100-104` | `Platform.isAndroid` → controller **and** charger default to `live` | HU + CP | Controller live needs HU USB-host serial **and** a CP controller link; charger live needs a CP charger. Today any Android tablet tries the FTDI cable and a BLE scan. |
| 5 | `main.dart:126` | `Platform.isAndroid` → `QfMediaSource()` | HU | QF broadcast stack is K706-only; a generic tablet should get MediaSession or none |
| 6 | `main.dart:129` | `Platform.isAndroid` → `AndroidWifiSource()` | HU | Needs `targetSdk 28` (build-time, see #27) |
| 7 | `main.dart:154` | `serialConnector: usbSerialConnector` unconditionally | HU + CP | Unit decides whether USB-host serial exists; profile says which cable (VID/PID/baud) |
| 8 | `apps/cart_dash/lib/src/apps/input_mapping_page.dart:23` | `Platform.isAndroid` → external files dir for reports | APP | Storage location, not hardware. Fine as is (could ask the HU for "adb-pullable dir"). |
| 9 | `apps/cart_dash/lib/src/apps/recorder_page.dart:30` | same, for recordings | APP | same |

### 2.2 Display / window

| # | Where | What | Class | Note |
|---|---|---|---|---|
| 10 | `apps/cart_dash/lib/src/head_unit_frame.dart:5` | `kHeadUnitSize = Size(1280, 720)`, DPR 1.0 | HU | K706 `display.logicalSize`; keep the const as the K706/MacDev default value |
| 11 | `main.dart:158-171` | `kHeadUnitWindow` built from `kHeadUnitSize` | HU (dev host) | MacDev mirrors the target unit's display |
| 12 | `apps/cart_dash/lib/src/app.dart:18`, `shell/shell_scaffold.dart:9`, `settings.dart:26` (`kTopBarMax = 3` "fit at 1280 px") | Layout tuned to 1280×720 | APP | The shell is designed for this canvas; HeadUnitFrame letterboxes other sizes. Re-tune only when a second display size exists. |

### 2.3 Controller link (EXCAR over FTDI)

| # | Where | What | Class | Note |
|---|---|---|---|---|
| 13 | `apps/cart_dash/lib/src/controller/usb_serial_link.dart:10-11` | `kFtdiVendorId = 0x0403`, `kFtdiProductId = 0x6001` | CP (`controllerLink.usb`) | The cable belongs to the cart (CC-CBL-EXCSE), not to the head unit. The HU only says "userspace USB-host serial: ftdi, ch341, pl2303, cdc-acm supported". |
| 14 | `usb_serial_link.dart:84-86` | 38400 8N1, DTR+RTS on | CP (`controllerLink.serial`) | Line settings of the controller port. The relay box needs different ones (RTS low, DTR high, never 1200 baud), so this must be per-link data. |
| 15 | `apps/cart_dash/android/app/src/main/res/xml/device_filter.xml:3` | USB attach filter 1027/24577 | HU build + CP | Manifest filter is build-time; it can list every supported cable. Keep, and add the relay box's ESP32-S3 VID/PID when that lands. |
| 16 | `apps/cart_dash/android/app/src/main/AndroidManifest.xml:11-15,52-56` | USB_DEVICE_ATTACHED pre-grant | HU build | Build-time; same as #15 |
| 17 | `packages/excar_driver/lib/src/controller.dart:72` | `ExcarControllerConfig.baud = 38400` (wire-time maths) | CM default, CP override | Fine as a driver default; must equal the link's baud. Pass the CP value through. |
| 18 | `controller.dart:73` | `knownReadModes = {'CM7 FreeMASTER': readMemEx}` | CM | Firmware family knowledge; move into the table manifest when a second family exists |
| 19 | `apps/cart_dash/lib/src/apps/settings_app.dart:417-419` | Subtitle "Live = the FTDI cable on the head unit; Bridge = tools/excar_tcp_bridge.py" | DEV, **settings-exposed** | Whole Data sources page → developer page |

### 2.4 Controller model (EXCAR tables, poll lists, semantic keys)

| # | Where | What | Class | Note |
|---|---|---|---|---|
| 20 | `packages/excar_tables/lib/src/var_table.dart:7-17` | `tableName(fwId, fwVer)`; `kShippedTables` P0300–P0304 | CM | Already identity-driven. Good. |
| 21 | `packages/cart_core/lib/src/cart_core.dart:58-64` | `CartAssets.kKnownTables` duplicates #20 | CM | One list: read `manifest.json` |
| 22 | `cart_core.dart:189` | Sim drive scenario always uses `TFW-P0301` | DEV + CP | Sim should use the cart profile's expected table (falls back to P0301) |
| 23 | `cart_core.dart:380-382` | Fault catalog falls back to `TFW-P0301` before identify | CP | Fallback = cart profile `controller.table` |
| 24 | `apps/cart_dash/assets/excar/excar_tables/dash_map.json` | Semantic keys → var names, "identical in P0300..P0304" | CM | Right place. It is per family but one file; make it per table (or per family with overrides) when a table differs. **Not** used by `ExcarBusSource._publish`, which hardcodes the same names (#25) — two sources of truth. |
| 25 | `packages/cart_core/lib/src/excar_source.dart:266-303` | `_publish` names `VehSpeedKmh`, `DCVoltage`, `FwdDI`, `RevDI`, `BrakeDI` … directly | CM | Should resolve through dash_map.json so a table that renames a variable needs data only |
| 26 | `packages/excar_driver/lib/src/telemetry.dart:12-36` | `kFastVars`, `kSlowVars` (incl. `BrakeDI`, `FwdDI`, `RevDI`) | CM + CP | Base lists are CM. The cart's input map adds vars to poll (e.g. `DISignal` for the park brake) — the poll set must be CM ∪ (vars referenced by the CP input map). |
| 27 | `excar_source.dart:80-84,207-241,299-303` | Brake = `BrakeDI`, published only where the table's show-condition is true (BrakeType 1_DI) | CM (vendor default meaning) | This is exactly the "vendor-default input meaning". On the owner's cart it is wrong: the park brake is `DISignal` bit 14, active-low (owner-cart.md). CP input map must override it. **In flight: the input-map agent.** |
| 28 | `excar_source.dart:288-297` | Gear = `FwdDI`/`RevDI` | CM default, CP override | Verified correct on this cart; still route through the input map so another cart can differ |
| 29 | `packages/vehicle_bus/lib/src/keys.dart:81,158-162` | `drive.brake_input` described as "BrakeDI … Pedal switch or park lock" | APP (key) + CP (meaning) | Bus key assumes one controller's input. Split by the CP input map's `park_brake` / `brake_pedal` entries (each optional). |
| 30 | `packages/vehicle_bus/lib/src/limit_reason.dart:36-80` | `LimitSettings`: fwd speed cap 5341 rpm, gear 14.2, tyre 0.58 m, current/UV-derate breakpoints, 250 A, 9.6 kW, warn temps — "owner's TFW-P0301 dump 2026-10-17" | **Controller-read**, CP fallback | These are retained controller settings. Read them from the controller at connect (READMEM, verified) via the CM variable names; keep the dump only as the CP fallback until read. |
| 31 | `limit_reason.dart:59-65` | Thermal / UV alarm codes `{22,28,52,74}`, `{23}` from the P0301 fault table | CM | Per fault table; move into `faults/<table>.json` (a `class: thermal|undervoltage` field) |
| 32 | `apps/cart_dash/lib/src/controller/controller_store.dart:45-55` | Fast-poll vendor groups ("Monitor", "Raw Signal" …) "0x1da–0x42e on TFW-P0301" | CM | Group names come from the table; fine. Comment is P0301-specific only. |
| 33 | `apps/cart_dash/lib/src/apps/settings_app.dart:487` | About: "M0 (simulators, no hardware)" | APP | Stale text; derive from detected HU + sources |

### 2.5 Simulator and dev data tied to the owner's cart

| # | Where | What | Class |
|---|---|---|---|
| 34 | `cart_core.dart:44-55,72` | Sim seed `cm7-2026-10-17.seed.json` (owner's controller RAM image) | DEV (seed per CM table) |
| 35 | `cart_core.dart:217` | `SimulatedCharger(deviceId: 'SIM-CART')` | DEV |
| 36 | `cart_core.dart:251-261` | Sim lights + sim GPS only with sim controller | APP (good rule) |
| 37 | `packages/excar_driver/lib/src/links/drive_scenario.dart:52,57` | `gearRatio 14.2`, `tyreDiameterM 0.58`, `restV 50.4` | DEV, should read CP/`LimitSettings` |
| 38 | `drive_scenario.dart:223-224` | Sim writes `BrakeDI` | DEV; must also drive the CP park-brake source (DISignal bit 14) so the telltale works in sim |
| 39 | `packages/location_source/lib/src/sim_location_source.dart:8-9` | `kSimCentreLat/Lon = 33.3960, -84.5960` (owner's home) | DEV (a `dev.simHome` in CP is acceptable; it is not secret but it is the owner's location) |

### 2.6 Charger (Lester over BLE)

| # | Where | What | Class | Note |
|---|---|---|---|---|
| 40 | `apps/cart_dash/lib/src/settings.dart:45-46,108-117,156-157,179-181` | BLE charger id + name in `DashSettings` (`settings.v1`) | CP (`charger.ble.id`), **settings-exposed** | The paired charger is a property of the cart. Keep `DashSettings` reading the old key once as migration. |
| 41 | `main.dart:88-92` | `ChargerBle(chosenId: settings.chargerId, onChosen: settings.setCharger)` | CP | Wire to the cart profile store instead |
| 42 | `apps/cart_dash/lib/src/apps/settings_app.dart:432-436` | Data sources › Charger subtitle "Live = the Lester charger over Bluetooth"; Sim/Live choice | DEV, **settings-exposed** | Normal mode: charger live iff CP has a charger |
| 43 | `settings_app.dart:346-385` | Settings › Charger › "Release charger" | APP (keep for owners) | An operation, not a hardware choice; stays. Hide the whole entry when CP has no charger. |
| 44 | `apps/cart_dash/lib/src/apps/charger_connection.dart:258,318`; `packages/cart_ble/lib/src/charger_ble.dart:50,303` | "Lester charger" strings; scan by Lester GATT service | CHG | Charger kind is CP (`charger.kind: "lester"`); GATT UUIDs stay in `../charger-kit/packages/lester_ble` |
| 45 | `packages/cart_core/lib/src/battery_health.dart:114,129` | `Chemistry.flooded`, `nominalVolts: 48`, serial `'cart'` | CP (`battery.chemistry`, `battery.nominalV`) | Duplicates `CartProfile.battery`; cart_core cannot see CartProfile, so pass a `PackSpec`-like value in |

### 2.7 Head-unit vendor stack (QF)

| # | Where | What | Class |
|---|---|---|---|
| 46 | `apps/cart_dash/android/app/src/main/kotlin/com/ril3y/cartdash/cart_dash/QfBluetoothChannel.kt:44-47,148-155` | `com.qf.bluetooth`, `com.qf.action.BT.MUSIC.CONTROL/INFO`, `BT_STATE`, props `sys.qf.bt.*`, `persist.sys.qf.bt.connect.addr` | HU (data in `media.qf`; Kotlin reads names from a map passed at channel init) |
| 47 | `apps/cart_dash/lib/src/head_unit/units/qf/qf_media.dart:40-41` | `cartdash/qfbt` channels | HU (code; capability `mediaSource()`) |
| 48 | `apps/cart_dash/lib/src/wifi/android_wifi.dart:17-18`; `android/app/build.gradle.kts:32` `targetSdk = 28` | Legacy WifiManager join | HU (capability) + build constraint |
| 49 | `packages/cart_core/lib/src/lights.dart:7-10` | Says ILL is "`com.qf.action.headlight_state` broadcast". **Wrong**: the verified source is the prop `sys.qf.vehicle.headlight_state` (k706.md "Illumination") | HU (`illumination.prop`) — fix the comment when the ILL input lands |
| 50 | `android/.../AndroidManifest.xml:45-49` | HOME intent filter | HU build (all units); the K706 also needs `persist.sys.qf.launcher` (HU `launcher`) |
| 51 | `apps/cart_dash/lib/src/map/map_tiles.dart:13` | `kMapUserAgentPackage` = applicationId | APP |

### 2.8 Cart identity, art, theme

| # | Where | What | Class | Note |
|---|---|---|---|---|
| 52 | `apps/cart_dash/lib/src/cart_profile.dart:13,29` | `wordmark` default `'BINTELLI'` in code | CP | Already in the JSON; the code default should be neutral (`''` → show cart name) |
| 53 | `cart_profile.dart:14-16,52-54` | `maxDrawKw 10`, `maxRegenKw 5`, `invertPackCurrent` defaults | CP | Already data; fine |
| 54 | `cart_profile.dart:103-117` | `PackSpec` defaults 48 V / 220 Ah / 0.5 / 150 Wh/mi | CP | Already data; defaults are the owner's pack (acceptable as "unknown pack" fallback only if labelled) |
| 55 | `cart_profile.dart:136-147` | Map default tile URL / attribution / zoom | CP | Already data; fine |
| 56 | `assets/cart/cart_profile.json` `stage`/`side` | Art paths, headlight points, pack slab | CP | Fine |
| 57 | `apps/cart_dash/lib/src/settings.dart:10-23`, `app.dart:30-37` | Auto night = `body.lights` OR 19:00–07:00 | APP | Rule stays; *which* light source feeds `body.lights` is CP (`lights`) |
| 58 | `apps/cart_dash/lib/src/shell/car_stage.dart:19-22,55-56,145-147` | Brake telltale reads `drive.brake_input` (= BrakeDI); comment says "which one the input reads is unverified" | APP (drawing) + CP (source) | Repoint to the CP input map's `park_brake`. **In flight: input-map agent.** |
| 59 | `apps/cart_dash/lib/src/apps/settings_app.dart:280-340` (cart colour), `settings.dart:87-94` (cart name) | Owner cosmetic choices | APP (owner settings) | Stay in DashSettings — they are preferences, not hardware |

### 2.9 Planned hardware not in code yet

| # | Where | What | Class |
|---|---|---|---|
| 60 | `docs/specs/relay-box-and-mesh-integration.md:28` | "Accessory map in Settings › Devices" (`light.headlights` → `RELAY_1` …) | CP (`relays`), **would be settings-exposed** — conflicts with the 2026-10-26 owner decision; the map belongs in the cart profile, edited by a wizard |
| 61 | k706.md "Illumination" | ILL = `sys.qf.vehicle.headlight_state` | HU capability `illumination`; CP `lights.sources` says whether this cart wires it |
| 62 | k706.md "Reverse camera" | `sys.qf.backcar_state`, `BACKCAR_START/STOP` | HU |
| 63 | k706.md "ACC / power" | `sys.qf.is.acc.on`, `ACC_ON/OFF`, `READY_GO_SLEEP`, `/great/sleep/sleep_whitelist` | HU |
| 64 | k706.md "Audio", "MCU service" | `mcu_service` RPC codes, `com.qf.action.eq.SERVICE` | HU |

### 2.10 Top findings (most impactful)

1. **`Platform.isAndroid` decides that a real cart is attached** (`main.dart:100-104,126,129,154`).
   Any Android tablet opens the FTDI cable, scans BLE for a Lester charger, fires `com.qf`
   broadcasts and uses the legacy Wi-Fi path. Fixed by the HeadUnit first slice plus CP-gated
   sources.
2. **The brake telltale and `drive.brake_input` assume `BrakeDI`** (`excar_source.dart:299-303`,
   `keys.dart:158-162`, `car_stage.dart:55`), while this cart's park brake is `DISignal` bit 14
   active-low. The vendor default meaning is being used as if it were the cart's wiring. (Being
   fixed by the input-map agent.)
3. **Controller settings baked in as constants** (`LimitSettings`, `limit_reason.dart:67-80`,
   and the sim's gear ratio/tyre): they come from one dump of one controller and should be read
   from the controller.
4. **The charger choice lives in owner Settings** (`settings.dart:45-46`), and **Data sources**
   (`settings_app.dart:387-476`) exposes sim/replay/bridge/live to the owner — both are hardware
   facts presented as preferences.
5. **Two sources of truth for semantic controller keys** (`dash_map.json` vs the names hardcoded
   in `excar_source.dart:266-303` and `telemetry.dart:12-36`).
6. **Controller link parameters are constants** (`usb_serial_link.dart:10-11,84-86`), but the
   relay box arriving on the same USB host needs a second, different link — so link parameters
   must be data per link.
7. **Wrong ILL source in a comment that will guide the implementer** (`lights.dart:7-10`).

## 3. Schemas

### 3.1 Head unit profile — `apps/cart_dash/assets/head_units/<id>.json`

The HeadUnit design (Design 2: polymorphic class, nullable capabilities) stays. The JSON holds the
facts a K706 sibling would change; code holds the behaviour. A `K706HeadUnit` is constructed from
`k706.json`; a QF sibling with the same stack is a second JSON file with no new class.

**Data (JSON):** match rules, display metrics, prop names, broadcast actions, package names, file
paths, factory codes, USB-host serial drivers, capability flags with verification status.
**Code:** MethodChannels and Kotlin, launcher takeover sequence and crash-loop guard, audio
binder calls, immersive mode, the order of operations, every write path's gating.

```jsonc
{
  "schema": "cartdash.head_unit/1",
  "id": "k706",
  "displayName": "ROCO K706 (QF001 / Unisoc UIS7862)",
  "impl": "qf",                       // which HeadUnit subclass: qf | generic_android | mac_dev
  "match": {                          // scored against IdentitySnapshot; highest total >= threshold wins
    "threshold": 5,
    "rules": [
      { "prop": "ro.qf.platform", "equals": "7862", "weight": 3 },
      { "prop": "ro.boot.hardware.revision", "equals": "QF001", "weight": 3 },
      { "anyPropPrefix": ["ro.qf.", "persist.sys.qf."], "weight": 2 },
      { "build": "fingerprint", "contains": "ROCO/K706", "weight": 2 },
      { "prop": "ro.board.platform", "equals": "ums512", "weight": 1 }
    ]
  },
  "identityProps": [                  // the getprop allowlist read once at start (read-only)
    "ro.product.model", "ro.product.brand", "ro.product.manufacturer", "ro.build.fingerprint",
    "ro.build.display.id", "ro.board.platform", "ro.boot.hardware.revision", "ro.qf.platform",
    "persist.sys.qf.product.name", "persist.sys.qf.mcu.version", "persist.sys.qf.launcher"
  ],
  "display": { "width": 1280, "height": 720, "dpr": 1.0, "densityDpi": 160,
               "drawsOwnStatusBar": true, "immersive": "sticky" },
  "usbHostSerial": {                  // what the box can drive; the cart says which cable
    "kernelTty": false,               // no ftdi_sio -> userspace only
    "userspaceDrivers": ["ftdi", "cdc_acm", "ch34x", "pl2303"]
  },
  "gnss": { "provider": "gps", "verified": "2026-10-26", "note": "no fix indoors; sky retest owed" },
  "media": {
    "kind": "qf_bt",
    "vendorPackage": "com.qf.bluetooth",
    "actions": { "control": "com.qf.action.BT.MUSIC.CONTROL", "info": "com.qf.action.BT.MUSIC.INFO",
                 "state": "com.qf.action.BT_STATE" },
    "commands": { "prev": 1, "next": 2, "toggle": 3, "play": 4, "pause": 5 },
    "props": { "connected": "sys.qf.bt.is.connect", "address": "persist.sys.qf.bt.connect.addr",
               "playState": "sys.qf.bt.music.state", "progress": "sys.qf.bt.music.progress" }
  },
  "wifi": { "kind": "legacy_wifimanager", "requiresTargetSdkMax": 28 },
  "illumination": { "prop": "sys.qf.vehicle.headlight_state", "verified": null,
                    "note": "prop exists; read false with lights on (ILL likely unwired)" },
  "reverse": { "prop": "sys.qf.backcar_state",
               "actions": ["com.qf.action.BACKCAR_START", "com.qf.action.BACKCAR_STOP"],
               "vendorOverlay": true },
  "power": { "accProp": "sys.qf.is.acc.on",
             "actions": { "accOn": "com.qf.action.ACC_ON", "accOff": "com.qf.action.ACC_OFF",
                          "sleepPre": "com.qf.action.READY_GO_SLEEP_PRE",
                          "sleep": "com.qf.action.READY_GO_SLEEP" },
             "sleepWhitelistFile": "/great/sleep/sleep_whitelist" },
  "launcher": { "prop": "persist.sys.qf.launcher", "newSetProp": "persist.sys.new_set_launcher",
                "notifyAction": "com.qf.action.SET_LAUNCHER", "stockPackage": "com.android.launcher.city",
                "recovery": "wireless adb :9876", "enabledByDefault": false },
  "audio": { "mcuService": "mcu_service", "eqServiceAction": "com.qf.action.eq.SERVICE",
             "dspTypeFrom": "persist.sys.qf.mcu.version", "writesAllowed": false },
  "tuner": null,                      // TDA7708 path not yet confirmed
  "bootArt": { "animation": "/great/bootanimation.zip", "requiresRoot": true, "verified": null },
  "time": { "settable": false, "zoneSettable": false, "note": "unverified; app reads system clock" },
  "hiddenMenu": { "entry": "QF Car Settings > System Version x5",
                  "codes": [ { "code": "1122", "label": "enable logging" },
                             { "code": "22558800", "label": "factory reset + wipe", "destructive": true } ] }
}
```

Rules:

- A capability block that is `null` or missing means **absent**; the matching HeadUnit getter
  returns null and the UI hides the control (as in head-unit-abstraction.md).
- A block may carry `"verified": "<date>" | null`. Code may *read* through an unverified block;
  any *write* path (launcher, audio, boot art) refuses unless the block is verified **and** its
  own enable flag is on.
- Bundled files: `k706.json`, `generic_android.json` (`impl: generic_android`, no match rules, the
  fallback), `mac_dev.json` (`impl: mac_dev`, chosen by the host short-circuit, mirrors
  `k706.json`'s display).
- The resolver loads every `assets/head_units/*.json` listed in an `index.json` (Flutter cannot
  list asset directories), scores, picks. `--dart-define=HEAD_UNIT=<id>` skips scoring. No
  DashSettings field (owner decision supersedes head-unit-abstraction.md §Selection step 3 and
  PERSISTENCE).
- Settings › About gains a read-only "This unit" block: detected id, display name, score, and the
  identity props. No dropdown.

### 3.2 Extended cart profile — `cart_profile.json`

Backward compatible: every existing key keeps its meaning and position; every new block is
optional and, when absent, gives today's behaviour. `CartProfile.fromJson` keeps parsing the
current file unchanged.

```jsonc
{
  "schema": "cartdash.cart_profile/2",   // absent = 1 (today's file)
  "_doc": "...",
  "name": "White 6-seater (2023)",
  "wordmark": "BINTELLI",
  "defaultColor": "#FFFFFF",
  "stage": { ... },                      // unchanged
  "side":  { ... },                      // unchanged
  "limits": { ... },                     // unchanged; becomes fallback once controller settings are read
  "battery": { ..., "chemistry": "flooded", "cells": 8, "cellNominalV": 6 },  // new keys optional
  "map": { ... },                        // unchanged

  // ---- owned by the input-map work (InputMap, packages/excar_tables/lib/src/input_map.dart) ----
  "controller": {                        // expected identity; inputs apply only when the connected controller matches
    "table": "TFW-P0301",                // string or list
    "firmware": "3.1",                   // FWVarsID.FWVarsVer
    "configId": 149,
    "swId": 4                            // optional extras: swVer, motId
  },
  "inputs": {
    "park_brake": { "var": "DISignal", "bit": 14, "activeLow": true, "verified": "2026-10-26",
                    "source": "docs/controller/input-mapping-2026-10-26.md" },
    "brake_pedal": null,                 // not sensed on this cart
    "gear_forward": { "var": "FwdDI", "verified": "2026-10-26" },
    "gear_reverse": { "var": "RevDI", "verified": "2026-10-26" },
    "throttle_switch": { "var": "ThrottleDI", "verified": "2026-10-26" }
  },

  // ---- proposed here ----
  "controllerLink": {                    // how this cart's controller is reached (sibling of `controller`,
    "transport": "usb_serial",           //  so InputMap's strict `controller` parser is untouched)
    "usb": { "vid": "0x0403", "pid": "0x6001", "product": "CC-CBL-EXCSE" },
    "serial": { "baud": 38400, "dataBits": 8, "parity": "none", "stopBits": 1,
                "dtr": true, "rts": true }
  },

  "lights": {
    "headlights": {                      // feeds body.lights; first available source wins
      "sources": [
        { "kind": "head_unit_ill", "wired": false, "verified": "2026-10-26" },
        { "kind": "relay", "accessory": "light.headlights" }
      ]
    }
  },

  "relayBox": null,                      // until the Waveshare box is installed; then:
  // "relayBox": {
  //   "link": { "transport": "usb_serial",
  //             "usb": { "vid": "0x303a", "pid": "<verify>" },
  //             "serial": { "dtr": true, "rts": false, "neverBaud": 1200 } },
  //   "channels": {
  //     "RELAY_1": { "accessory": "light.headlights", "kind": "latching" },
  //     "RELAY_2": { "accessory": "light.overhead",   "kind": "latching" },
  //     "RELAY_5": { "accessory": "horn", "kind": "momentary", "maxOnMs": 1500 }
  //   },
  //   "restoreAfterRestart": []
  // },

  "charger": {
    "kind": "lester",
    "ble": { "id": null, "name": null }  // filled by Charging > Scan; null = strongest Lester charger
  },

  "dev": { "simHome": [33.3960, -84.5960] }  // optional; sim only
}
```

Notes:

- **`controller` + `inputs` are the input-map agent's shape** (spec: `docs/controller/input-maps.md`
  in its worktree; parser, decoding and selection: `InputMap` in
  `packages/excar_tables/lib/src/input_map.dart`. cart_core wraps it in the opaque `CartInputs`
  (`packages/cart_core/lib/src/cart_inputs.dart`, built with
  `CartInputs.fromProfile(name:, controller:, inputs:)`), held as `CartProfile.inputs` and passed
  to `CartCore.create(cartInputs:)`, so no excar_tables type leaves cart_core). A source is
  `{var, bit? (0..31) | equals? (raw int), activeLow?, verified: "YYYY-MM-DD" | false, source?, note?}`.
  Decoding is on the raw value: `bit` → that bit is 1; `equals` → raw equals it; neither → raw ≠ 0;
  `activeLow` inverts (not allowed with `equals`). `null` = not sensed on this cart (never
  published, no telltale). Keys starting with `_` are comments; any other unknown key is an error.
- **Selection:** the cart's `inputs` apply only when the connected controller matches
  `controller`; otherwise the vendor default
  `packages/excar_tables/assets/input_maps/excar-vendor-default-tfw-p030x.json` applies
  (park_brake = `HandBrakeState` equals 1, brake_pedal = `BrakeState` equals 1, all unverified),
  and Controller › Info shows the mismatch read-only. No Settings override.
- **`controller`** also serves as the pre-connect fallback (fault catalog, sim table: first entry
  of `controller.table`).
- **`controllerLink`** is a separate top-level key because InputMap's parser is strict; adding
  link fields under `controller` would break it.
- **`charger.ble.id`** replaces `DashSettings.chargerId` (§5 slice 4 migrates the old value).
- Hex ids are strings so the file stays readable; the parser accepts numbers too.

### 3.3 Controller model selection from GETINFO identity

Already mostly correct: `ExcarIdentity.table` → `tableName(fwId, fwVer)` → `tables/<name>.json`
and `faults/<name>.json` (`identity.dart:37`, `var_table.dart:7`). Extend `manifest.json` (the
generator's output, already the index of tables) with per-table model data instead of new files:

```jsonc
"tables": {
  "TFW-P0301": {
    "parameters": { ... }, "faults": { ... },          // existing
    "family": "excar-cm7",
    "readMode": "readMemEx",                           // replaces ExcarControllerConfig.knownReadModes
    "dashMap": "dash_map.json",                        // or a per-table override file
    "poll": { "fast": ["DCVoltage", "..."], "slow": ["IGBTTemperature", "..."] },
    "inputDefaults": "input_maps/excar-vendor-default-tfw-p030x.json",  // vendor-default meanings (input-map work)
    "alarmClasses": { "thermal": [22, 28, 52, 74], "undervoltage": [23] },
    "limitSettingVars": { "fwdSpeedLimitRpm": "MaxSpeedFwd", "gearRatio": "...", "...": "..." },
    "variants": [                                      // optional, keyed on SWID / ConfigurationID
      { "match": { "swId": 4, "configId": 149 }, "note": "owner cart", "overrides": {} }
    ]
  }
}
```

Selection order at connect: (1) GETINFO description → family/read mode; (2) identity block →
table name; (3) if the table is not shipped → keep polling with no semantic keys and show
"Unknown controller firmware <name>" (today it throws inside connect); (4) `variants` matched on
`swId`/`configId` apply overrides (none needed yet); (5) the cart profile's `inputs` replace the
vendor-default input map when the connected controller matches the profile's `controller`. `limitSettingVars` names are left as "to confirm" until
someone maps each `LimitSettings` field to its retained variable.

## 4. Selection, loading and precedence

**Head unit** (once, at the top of `main()` before any backend is built):
1. Host short-circuit: not Android → `mac_dev` (no channel call).
2. `--dart-define=HEAD_UNIT=<id>` names a known profile → use it (dev only).
3. Read identity over `cartdash/headunit` → score every profile → best above its threshold.
4. Otherwise `generic_android`.
Never persisted, never user-set.

**Cart profile** (after the head unit):
1. `<app support>/cart/cart_profile.json` if present and it parses → use it.
2. Else the bundled `assets/cart/cart_profile.json`.
3. Merge rule: the per-device file is a **full** profile (the wizard writes the whole document,
   starting from whatever was loaded), not a patch. Art paths that point at bundled assets keep
   working because they are asset paths.
4. If the per-device file fails to parse: log, show a one-line notice in Settings › About, use the
   bundled one, and keep the bad file as `cart_profile.bad-<timestamp>.json` (never delete it).
5. `--dart-define=CART_PROFILE=<asset path>` swaps the bundled default (dev/test only).

**Sources** (replaces `main.dart:96-113`):
1. Derived default: controller `live` iff head unit `usbHostSerial` can drive
   `controllerLink.usb` (driver family known) — on Mac/generic tablet without a cable this is
   `sim`; charger `live` iff `charger != null` and the unit has BLE; GPS from `gnss`.
2. `--dart-define` sources (`EXCAR_SOURCE`, `CHARGER_SOURCE`, `SIM_SCENARIO`, `EXCAR_BRIDGE`,
   `GPS_SOURCE`) override (dev).
3. A saved `DashSettings.sources` overrides **only while developer mode is on**. Turning developer
   mode off clears it, so an owner can never be stuck on "Sim" after a demo.

**Controller model**: chosen by identity on every connect; nothing user-settable.

## 5. Migration slices

Each slice ships alone, keeps the K706 + owner cart behaving the same, and keeps
`packages/cart_core/test/import_boundary_test.dart` green.

| # | Slice | Depends on | Behaviour change on the owner's cart |
|---|---|---|---|
| 0 | **Input map in the cart profile; telltale repointed** (the input-map agent, in flight). Park brake from `DISignal` bit 14. | — | Intended fix: telltale follows the lever |
| 1 | **HeadUnit first slice** exactly as `head-unit-abstraction.md` §"First slice", minus the `headUnitId` setting (owner decision): `--dart-define=HEAD_UNIT` instead. `K706HeadUnit` returns today's objects. | — | None |
| 2 | **Head unit JSON**: move `K706Config` literals into `assets/head_units/k706.json` + `index.json`; matcher rules read from JSON; About shows the detected unit read-only. Kotlin `QfBluetoothChannel` still has its constants (they equal the JSON). | 1 | None |
| 3 | **Cart profile v2 parser**: add optional `controller`, `charger`, `lights`, `relayBox`, `dev` blocks to `CartProfile` with defaults equal to today's constants; bundled JSON gains `controllerLink` and `charger.kind` (`controller`/`inputs` already landed in slice 0). `usbSerialConnector` takes VID/PID/serial from `profile.controllerLink`. | 0 (shares the file; land after it to avoid a merge fight) | None (same values) |
| 4 | **Cart profile store**: `CartProfileStore` loads per-device file → bundled; `save()` writes atomically (temp + rename) and keeps one `.prev` backup. Migrate `DashSettings.chargerId/Name` into `charger.ble` on first load; DashSettings stops writing them but still reads them once. | 3 | None (same charger) |
| 5 | **Derived sources + developer mode**: sources derived per §4; add a developer-mode gate (e.g. 7 taps on About's version line, persisted in DashSettings as `devMode`); move Data sources into a Developer page; hide Settings › Charger when `charger == null`. Fix the About "M0" line. | 1, 3 | None on the K706 (derives live/live). Mac stays sim. Generic tablet: no longer tries FTDI/QF. |
| 6 | **Controller model data into manifest**: `kKnownTables` from manifest; `readMode`, `alarmClasses`, `inputDefaults`, poll lists from manifest; `_publish` resolves names through `dash_map.json`. Pre-connect fallback table from `controller.table`. | 0 | None (same names) |
| 7 | **Controller-read limit settings**: read `limitSettingVars` at connect (verified READMEM); `LimitSettings` constants become the CP fallback; sim scenario reads gear/tyre from the same place. | 6, owner confirms the var names | Values should be identical; any difference is a finding to report, not silently apply |
| 8 | **Lights from the profile**: `HeadUnitIllInput` (polls `illumination.prop`) as a `LightsInput`, enabled only when `lights.headlights.sources` has `head_unit_ill` with `wired: true`. Fix the `lights.dart:7-10` comment. | 1, 3 | None today (`wired: false`); takes effect when ILL is wired and the profile flips |
| 9 | **Relay box**: accessory map lives in `relayBox.channels`, not in a Settings › Devices map (update `relay-box-and-mesh-integration.md` §accessory map accordingly). | 3, 4, relay box hardware | n/a until installed |
| 10 | **Battery health from the profile**: pass chemistry/nominal V into `evaluateBatteryHealth` instead of `Chemistry.flooded`/48. **Done 2026-10-27** (`7b90124`, with the battery estimate: `PackModel` from the profile's `battery` block; see `2026-10-27-battery-sources.md`). | 3 | None (same values) |

Order: 0 and 1 run in parallel now; 2 and 3 next; 4–6 after; 7–10 as their hardware or
confirmations arrive.

## 6. How the wizard writes the cart profile

- **What it writes:** the `controller` identity (from GETINFO of the run) and the `inputs` block (later also `lights`, `relayBox.channels`), into a
  copy of the currently loaded profile, then saves the **whole** profile through
  `CartProfileStore.save()`. It never edits the bundled asset.
- **Per entry** (InputMap source shape): `var`, optional `bit` or `equals`, `activeLow`,
  `verified` (ISO date of the run, or `false` when proposed but not confirmed), `source` = the
  report filename (so the Markdown report and the profile point at each other) and `note` (one
  line of evidence: "rest 0x4025 → 0x002D with lever set; only bit 14 follows"). `controller` =
  the identity read during the run, so the map only applies to that controller.
- **Proposal, not truth:** the analyzer proposes; the owner confirms. After the steps, a
  **Review** screen lists each input: proposed source, evidence, and the current value from the
  profile side by side, with Accept / Skip / Mark "not present" per row. Nothing is written until
  "Save to cart profile" is pressed; the report is saved either way.
- **Bit-level proposals:** when a packed register (like `DISignal`) changes, the wizard proposes
  the single bit that flipped with the step and reverted with the opposite step (the park on/off
  pair). If more than one bit changed, it lists them and requires the owner to pick.
- **Verification run:** after saving, a "Check" mode replays the steps with live feedback ("Set
  the parking brake now" → the telltale must light) and stamps `verified` again only on a pass.
- **Skipped steps** write `{ "status": "untested" }` (key-on today), never a guess.
- **Re-runs** replace entries one by one; untouched entries keep their old `verified` date.
- **Export:** "Share profile" writes the JSON to the external files dir so it can be `adb pull`ed
  and committed back as the new bundled default.

## 7. Open questions

1. **Input map shape:** §3.2 follows the input-map agent's shape (committed as `66a3326` in worktree, not yet merged here;
   `agent-ad2e03224a5ff7c63`, `docs/controller/input-maps.md`). Re-check this doc when it merges.
2. **Developer mode gate:** none exists today. Which gesture (taps on the About version line?)
   and should it reset on reboot?
3. **Generic Android tablet with an FTDI cable:** should `generic_android` list `ftdi` under
   `usbHostSerial` so the controller still works on another tablet, or stay sim until a profile
   for that tablet exists?
4. **LimitSettings variable names:** which retained variables back fwd speed cap, gear ratio, tyre
   diameter, current-limit tables, battery current/power limits? Needs a table search and a
   verified read on the cart before slice 7.
5. **Per-device profile location:** app support dir (survives updates, not `adb pull`-able on
   Android 10 without root) vs external files dir (pullable, cleared on uninstall). The unit is
   root, so app support is reachable; recommend app support + an explicit export.
6. **Cart profile editing beyond the wizard:** pack Ah, chemistry, art — a small editor page, or
   edit-and-bundle only?
7. **`drive.brake_input` key:** rename/split into keys per input-map entry (`park_brake`, `brake_pedal`) now
   (mini-apps may read the old key), or keep the old key as an alias for one release?
8. **Relay box spec conflict:** `relay-box-and-mesh-integration.md` puts the accessory map in
   Settings › Devices. Under the 2026-10-26 decision it belongs in the cart profile. Confirm, and
   that spec gets a one-line amendment.
9. **Kotlin constants:** pass the QF action/prop names from `k706.json` into the Kotlin channels
   at init, or keep them as Kotlin constants and treat the JSON as documentation for QF units
   only? (Passing them in is cleaner but adds a startup dependency.)
10. **`sim_location_source.dart` home coordinates:** move to `dev.simHome` in the profile or to a
    `--dart-define`? They are the owner's home location in a source file.
