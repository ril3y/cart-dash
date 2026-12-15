# Cart Dash

A Flutter launcher and dashboard for a golf cart's Android head unit: live
motor-controller data, charger and battery state, lighting, trips, charge
history, messages over a LoRa mesh, and mini apps.

It is built and tested on one cart, and today it only supports that cart's
parts:

- a 2023 Bintelli 6-seater (model not confirmed; see `docs/carts/owner-cart.md`);
- a QF-platform Android head unit, model K706, 1280x720 (`docs/head-units/k706.md`);
- a Tercel motor controller read over the EXCAR FTDI cable (read-only by default);
- a Lester charger over Bluetooth LE;
- optionally, a BattleMesh relay box on USB for lights and the mesh radio.

Porting to another cart is not possible from the docs yet: there is no
controller, charger or battery-monitor interface to implement. Where to
start and what is planned: `docs/README.md`.

Private.

## Layout

| Path | What |
|---|---|
| `apps/cart_dash` | The dash app (macOS for development, Android for the head unit) |
| `packages/vehicle_bus` | Signal model and bus; no driver imports |
| `packages/cart_core` | Owns the drivers and the sources that fill the bus (with `cart_ble`, `cart_mesh` and the driver packages themselves, the only packages that may import a driver) |
| `packages/cart_log` | Sessions and telemetry: recorder, charge and trip detectors, analyzers, charge history, SQLite store |
| `packages/cart_ui` | Design system and dash widgets |
| `packages/cart_ble` | The Lester charger over Bluetooth LE: scan, adapter state, the connector for charger `live` |
| `packages/cart_usb` | The app's own USB serial channel (`cartdash/usb`): the controller's FTDI cable and the relay box |
| `packages/cart_mesh` | The relay box's USB transport and the connector for relay `live` |
| `packages/bm2_client` | BattleMesh 2.0 console client (ported from the BM2 phone app); driver package |
| `packages/media_source` | Media app backend (`MediaSource`, `SimMediaSource`); not vehicle data |
| `packages/location_source` | GPS input (`LocationSource`, `SimLocationSource`); `cart_core` mirrors it to `gps.*` |
| `packages/sky` | Sun and moon position, offline (day/night, sun arc) |
| `packages/excar_*` | EXCAR controller protocol, tables and driver (read-only by default) |
| `packages/repo_docs` | Generates and checks the reference docs in `docs/reference/` |
| `tools/excar_tcp_bridge.py` | Mac-side read-only serial bridge (TCP 5331) |
| `tools/cart-gfx` | MCP server for cart art on ComfyUI (see its README) |
| `art/` | Reference photos, chosen renders and their recipes |

## Checkout

`cart_core` depends on [charger-kit](https://github.com/ril3y/charger-kit)
by relative path, so clone both side by side:

```
git clone git@github.com:ril3y/cart-dash.git
git clone git@github.com:ril3y/charger-kit.git
```

## Check

```
tools/check.sh
```

Format check, `analyze` and tests for the app and every package. Lint
rules and suppression conventions: `docs/quality/README.md`.

## Run on the Mac (simulated data)

```
cd apps/cart_dash
flutter run -d macos
```

## Run on the Mac (real cart data)

Start `tools/excar_tcp_bridge.py` (key fully on), then:

```
tools/run_mac_live.sh
```

It opens the app as an app rather than through `flutter run`, so macOS asks
for Bluetooth in Cart Dash's name (from a terminal the app is killed on its
first scan). Pick the charger under Charging › Connection.

## Safety

The controller is read-only in the default build. The general command
encoder and the TCP bridge only pass the READ opcodes C0, 01 and 04. The one
write path is separate: `encodeTuningWrite` builds a RAM write to a
`kTuningTargets` parameter, the driver sends it only over a link that can
write (`TuningWriteLink`), and the app's USB link refuses it unless the build
has `CARTDASH_CONTROLLER_WRITES` (`usb_serial_link.dart`); the app also
enables writes only with a live controller. A build made with `--dart-define=CARTDASH_CONTROLLER_WRITES=true` adds
reviewed tuning writes (WRITEMEM_EX to five named RAM parameters only, never
EEPROM): drive modes from the Controller app, and, only with
`CARTDASH_PROBE_TEST` as well, the parked-test probe and the pedal offset
as operator commands. Charger commands (Start and Stop only; the charger
decides Equalize itself) need a 1.5 s hold and are refused while the last
known controller speed is non-zero (the dash cannot prove the cart is
standing still); in sim mode they are only logged, with the live charger
they are sent (after a one-time notice) and checked on the bus. Every way
the app acts on the cart or the head unit: `docs/safety.md`.
