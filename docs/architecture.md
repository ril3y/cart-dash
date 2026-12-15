# Architecture

How Cart Dash is put together today, honestly, including what is not
modular yet. Last checked against code: 2026-12-14, `feature/live-data`.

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

Each hardware source has a mode, chosen per build or in Settings › Data
sources (`packages/cart_core/lib/src/source_mode.dart`; flags in
`docs/reference/dart-defines.md`). Not every mode works for every source in
the app:

| Source | Modes the app runs | Notes |
|---|---|---|
| Controller | `sim`, `bridge`, `live` | `replay` exists in the core (`SourceMode.replay`) but the app has no capture to play; `packages/cart_core/tool/watch_bus.dart` runs only the simulator scenarios |
| Charger | `sim`, `live` | `bridge` and `replay` are not wired |
| Relay box | `off`, `sim`, `live` | its own mode type |
| GPS | `live` or simulated | a simulated loop only with the simulated controller |

An unsupported combination makes the app fall back at start-up to a
simulated controller and charger with no relay box (`SourceConfig()` in
`apps/cart_dash/lib/main.dart`); a live GPS chosen on its own still runs.
An unknown flag value stops the app.

| Source | Driver | `live` reaches it through |
|---|---|---|
| Controller | `excar_*` packages (Tercel, EXCAR protocol, read-only by default) | `SerialConnector` from the app: the FTDI cable via `packages/cart_usb` |
| Charger | charger-kit's `lester_protocol` (a sibling repo, by relative path) | `ChargerConnector` from `packages/cart_ble` |
| Relay box | `packages/bm2_client` (BattleMesh console) | `MeshConnector` from `packages/cart_mesh` |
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

`apps/cart_dash/assets/cart/cart_profile.json` holds what differs per cart
as data: name and art, power-meter scale, pack size for range, map tiles,
which controller variable carries each input, and the controller current
sign. It does **not** yet choose the controller, charger or battery monitor:
those are fixed in code.

## What is not modular yet

These are the honest limits; the modularity plan (slices 0–7, see
`docs/still-to-do.md`) removes them one at a time.

- **No controller interface.** `cart_core` talks to EXCAR directly; another
  controller means new code in `cart_core`. The limit-reason thresholds in
  `packages/vehicle_bus/lib/src/limit_reason.dart` are this controller's.
- **No charger interface.** The Lester is the only charger, and "no
  charger" is not a mode yet.
- **No battery-monitor input.** `battery.*` is generic, but no BMS or shunt
  driver feeds it yet.
- **The relay box is the BattleMesh box only**, and the cart profile cannot
  say whether a cart has one (`RELAY_SOURCE` does).
- **`body.acc`** (accessory/key-on) is a registered key that nothing fills
  yet; the trip detector reads it.
