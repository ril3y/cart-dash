# Architecture

How the dash reads its devices, records data and issues commands. Updated 2026-12-15.

## The shape in one picture

```
  hardware                drivers & sources              the bus             consumers
 ─────────────          ───────────────────────        ───────────        ──────────────────
 Tercel controller ─┐
  (EXCAR FTDI cable)│    cart_core                        vehicle_bus        apps/cart_dash
 Lester charger ────┼──▶  ExcarBusSource      ─┐                           built-in apps (panes,
  (Bluetooth LE)    │     ChargerBusSource     ├─ BusWriter ─▶ VehicleBus ─▶ widgets) read keys
 Relay box (USB) ───┤     RelayBox (mesh)      │  (one, owned   (signals,    through scopes
 Head unit inputs ──┤     BodyLightsSource     │   by the core)  scopes,     mini apps (RFW) read
  (ILL, GPS)        │     GpsBusSource         │                 throttled   through capabilities
                    │     pack fusion          ┘                 snapshots)  cart_log records
                    └─ commands go the other way only through claim-once ports (below)
```

- **`packages/vehicle_bus`** is the contract between everything: named keys
  (`drive.speed_mph`, `battery.soc_pct`, …) with units, types and a max age.
  It imports no driver. Full key list: `docs/reference/bus-keys.md`.
- **`packages/cart_core`** owns every driver and is the only writer to the
  bus (`VehicleBus.claimWriter()` works once). Its Flutter halves,
  `packages/cart_ble` (Bluetooth) and `packages/cart_mesh` (relay box USB),
  hand it opaque connectors; `packages/cart_core/test/import_boundary_test.dart`
  fails if any other package imports a driver (driver packages may import
  each other, such as `excar_driver` importing `excar_protocol`).
- **`apps/cart_dash`** composes everything (`apps/cart_dash/lib/main.dart`,
  `makeBackend` there) and draws it. Panes read vehicle data from the bus;
  they never see a driver object (the main `cart_core` library exports
  none: `packages/cart_core/test/no_command_surface_test.dart`).
- **`packages/cart_log`** records sessions (charges, trips) by sampling the
  bus, and keeps the charger's own charge history. It only reads the bus.
- Not everything is bus data: weather and tide caches, message bodies,
  session and charge history live in their own stores.

### Pack state and log files

The session log (`cart_log2.db`) also keeps the battery estimate, trip totals,
and watering records. A supported older `cart_log.db` seeds this file once.
The same migration adopts the older build’s compatible preferences. When
creating a fresh log, only the odometer can be adopted from those preferences.
Restoring a consistent database backup restores the checkpoints with its history.

An older build continues using its own file and preferences. Trips or maintenance
recorded while running that build stay there after upgrading again. Preserve the
older file for manual export if those records are needed.

## Sources and source modes

The saved cart setup identifies the installed devices. Settings › Data sources
and the build flags select how to run each fitted device. Selecting a live
source for an absent device leaves that role idle. The read-only
`DashBackend.devices` inventory reports each role as absent, unsupported,
disconnected or ready. A fitted relay with its operating mode off appears
disconnected. See [build-time options](reference/dart-defines.md).

| Source | Modes the app runs | Notes |
|---|---|---|
| Controller | `sim`, `bridge`, `live` | `replay` exists in the core (`SourceMode.replay`) but the app has no capture to play; `packages/cart_core/tool/watch_bus.dart` runs only the simulator scenarios |
| Charger | `sim`, `live` | `bridge` and `replay` are not wired |
| Relay box | `off`, `sim`, `live` | its own mode type |
| GPS | `live` or simulated | a simulated loop only with the simulated controller |

A device with an unsupported driver or operating mode stays idle. The dash
posts a setup notice and continues running the other devices in their selected
modes. If constructing the backend itself unexpectedly throws, startup posts
a notice and retries with the configured controller in its selected mode,
controller writes disabled, and the charger, monitor and relay omitted.
An unrecognized source-mode flag still fails during flag parsing.

| Source | Driver | `live` reaches it through |
|---|---|---|
| Controller | `excar_*` packages (Tercel, EXCAR protocol, read-only by default) | `SerialConnector` from the app: an automatically matched FT232 cable (0403:6001) or the setup’s pinned USB match via `packages/cart_usb`. A pinned match is read-only |
| Charger | charger-kit's `lester_protocol` (a sibling repo, by relative path) | `ChargerConnector` from `packages/cart_ble` |
| Relay box | `packages/bm2_client` (BattleMesh console) | `MeshConnector` from `packages/cart_mesh` |
| Key input | head unit's ACC wire, when the saved setup says it follows the key | QF ACC property, refreshed on broadcasts and resume |
| Lights input | head unit's ILL line | `HeadUnit.headlightInput()` |
| GPS | head unit's receiver | `packages/location_source` |

The simulators are real code paths, not mocks: `sim` mode runs the same
sources against simulated links, which is how the app and its tests run
without hardware (`docs/reference/dart-defines.md`, `SIM_SCENARIO`).

## Several sources, one meaning

Generic screens should read **role keys**, not device keys. This is the
design rule; there are still exceptions (for example the dash's charge
level falls back to the controller's own pack estimate in
`apps/cart_dash/lib/src/bus_model.dart`).

- `battery.*` is the pack as the dash understands it, whatever measured it
  (`packages/cart_core/lib/src/pack_adapters.dart` turns each device's
  readings, today the controller's and the charger's, into pack readings;
  `packages/cart_core/lib/src/pack_fusion.dart` merges them into
  `battery.*`, recording what kind of device each came from). Apps and mini apps should
  use `battery.*`, never a device's own percentage.
- `drive.*` is motion; `ctrl.*` and `pack.*` are the controller's view;
  `charger.*` is the Lester's.

## Commands: the other direction

Reading is open (within scopes); acting is narrow. Each command path is a
**port** the backend hands out once (`DashBackend` in
`apps/cart_dash/lib/src/backend.dart`). `DashController` claims them all at
start-up and passes each only to the screens and services that need it:
the charger port to Charging, the accessory port to Lighting, its widget,
"All lights off" and lighting automation, the box admin port to Settings,
the message port to Messages, the drive-mode service to the Controller app.
The full table, the conditions on each command, and the controller's
compiled-out write paths: `docs/safety.md`.

## The head unit

`apps/cart_dash/lib/src/head_unit/` has one `HeadUnit` class per platform
(`qf.dart` for the K706, `generic_android.dart`, `mac_dev.dart`). The
resolver picks one from the device's identity; `HEAD_UNIT` overrides it on a
bench. Platform calls (volume, Wi-Fi, time, USB, speech) go through the
app's own method channels in `apps/cart_dash/android/app/src/main/kotlin/`.

## Apps

- **Built-in apps** are `AppEntry` records (`apps/cart_dash/lib/src/registry.dart`):
  an id, a pane, optional home widgets. They are Dart, compiled in.
- **Mini apps** are data: a manifest and a Remote Flutter Widgets UI, loaded
  at run time, reading only the bus keys their capabilities grant
  (`docs/mini-apps.md`). They cannot command anything.

## Describing a cart

On first use, the bundled cart profile and existing connection settings seed
a versioned `CartSetup` in the session database. The asset still supplies
appearance, power-meter scale and map tiles. The saved setup supplies the pack
calibration, installed devices, charger binding and EXCAR input map. An EXCAR
with an empty input map uses the driver's vendor-default selection after
identification.

Settings › Cart setup edits a draft of the installed hardware and pack.
Apply shows the differences and commits through the setup log while parked.
Changing a pack calibration keeps its installation history. Choose **I replaced
the pack…** to start a new installation. That dialog offers a charger history
sync before the change. The odometer and recorded trips carry forward.
Export setup writes the saved portable configuration to the app's export
folder. Import previews the differences before Apply. Pack history, the
odometer and local installation identity stay on the head unit.

## Hardware support

- The controller can be EXCAR/Tercel or absent. A different controller family
  needs a driver. The thresholds in `packages/vehicle_bus/lib/src/limit_reason.dart`
  describe the EXCAR controller.
- The Lester has the implemented charger driver. An absent charger provides no
  charger commands or charger history source. External and BMS-managed charging
  can be recorded in the setup and have no direct charger driver in this build.
- A BMS or shunt can be bound to the pack. A pushed fixture exercises measured
  readings through pack fusion. Live BMS and shunt transports are still planned.
- The relay can be a BattleMesh box or absent. A fitted box can operate
  in live, simulated or off mode.
- QF defaults untouched ACC wiring to **Follows key**. Other head units default
  to **Unknown**. An explicit choice is retained. With **Follows key** on QF,
  `body.acc` reports the unit's ACC input. The trip detector uses it when the charger and controller
  provide no key state. Other wiring choices leave the key unpublished.
