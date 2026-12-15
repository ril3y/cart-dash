# Cart Dash

A Flutter launcher and dashboard for a golf cart's Android head unit. It
replaces the head unit's home screen with a driver display: speed and
charge on a lit arch over the cart, live motor-controller and charger data,
lighting, trips, charge history, mesh messages, maps, weather, tides and
mini apps. Themes are a first-class feature: drop a theme file on the head
unit, restart the app, and it shows up in the picker.

![Cart Dash on the K706 head unit in the owner's cart: Synthwave theme, 100% charge, tides and now playing](docs/photos/dash_closeup.jpg)

*In the cart: the K706 head unit in the dash, Synthwave theme, parked at
100 %.*

![Cart Dash while driving: 25 mph, 88% charge, 31 miles of range](apps/cart_dash/test/goldens/home_moving_night.png)

*Driving, Classic theme at night. This picture is a golden test image
rendered from simulated data, as are the theme pictures further down.*

## Contents

- [On the cart](#on-the-cart): screenshots from the real head unit
- [Themes](#themes)
- [Documentation](#documentation): where to read next
- [Hardware](#hardware): what it runs on today
- [Layout](#layout): the packages and what each owns
- [Checkout](#checkout), [Check](#check),
  [Run on the Mac (simulated data)](#run-on-the-mac-simulated-data),
  [Run on the Mac (real cart data)](#run-on-the-mac-real-cart-data)
- [Safety](#safety)

## On the cart

Screenshots from the real K706 head unit (1280 × 720) in the owner's cart,
parked and plugged in. More screens, with notes: [the tour](docs/tour.md).

| | |
|---|---|
| ![Apps: every built-in app and mini app](docs/tour/apps.jpg) | ![Theme & display: the theme picker, day and night, driver info side](docs/tour/settings_display.jpg) |
| **Apps.** Built-in apps and mini apps. | **Theme & display.** The theme picker, day and night, and which side the driver info sits on. |
| ![Trips › Now: this drive, totals since the last charge, speed chart](docs/tour/trips.jpg) | ![Trips › Trends: energy use and lowest voltage per trip](docs/tour/trips_trends.jpg) |
| **Trips.** This drive, totals since the last charge, and the range estimate in words. | **Trip trends.** Energy use and the lowest voltage under load, per trip. |
| ![Charging › Now: plugged in, charger stages, readings and the last charge's chart](docs/tour/charging.jpg) | ![Controller: live motor-controller readings](docs/tour/controller.jpg) |
| **Charging.** The charger over Bluetooth LE: its stage, live readings, and the voltage and current of the last charge. | **Controller.** Live readings over the EXCAR cable (read-only by default). |
| ![Lighting: the cart's lights through the relay box](docs/tour/lighting.jpg) | ![Pack Peek: a mini app loaded at run time](docs/tour/packpeek.jpg) |
| **Lighting.** The cart's lights through the relay box, with automatic rules. | **Pack Peek.** A sample mini app, loaded as data. |

## Themes

A theme is a palette for day and night plus a scene behind the cart.
Classic and Island are built in; Synthwave ships as a theme file, the same
format anyone can drop on the head unit. How to write one:
[docs/themes.md](docs/themes.md).

| Classic | Island | Synthwave |
|---|---|---|
| ![Classic theme by day](apps/cart_dash/test/goldens/home_day.png) | ![Island theme at night](apps/cart_dash/test/goldens/island_night.png) | ![Synthwave theme at night](apps/cart_dash/test/goldens/synthwave_night.png) |

## Documentation

Start at the [docs index](docs/README.md). The main entry points:

| You want to | Read |
|---|---|
| See the main screens on the real dash | [Tour](docs/tour.md) |
| See what changed lately, as a checklist | [What's new](docs/whats-new/) |
| Understand how the pieces fit | [Architecture](docs/architecture.md) |
| Know what the dash may and may not do to the cart | [Safety](docs/safety.md) |
| Look up a word (bus, scope, source mode, port, …) | [Glossary](docs/glossary.md) |
| Set up a K706 head unit: adb, launcher, permissions | [K706 setup guide](docs/head-units/k706-setup-guide.md) |
| Get a built APK, make a release, or see what CI checks | [CI and releases](docs/ci.md) |
| Everything learned about the head unit: factory codes, vendor stack, wiring | [K706 notes](docs/head-units/k706.md) |
| Learn how the owner's cart is wired | [Owner's cart](docs/carts/owner-cart.md) |
| Write a theme | [Themes](docs/themes.md) |
| Write a drop-in mini app | [Mini apps](docs/mini-apps.md) |
| Find a bus key, a scope, a package or a build flag | [Reference](docs/reference/) |
| Change code here (person or coding agent) | [AGENTS.md](AGENTS.md) |
| See what is open and what landed | [Still to do](docs/still-to-do.md) |

## Hardware

![The head unit mounted in the dash of the owner's Bintelli, beside the steering column](docs/photos/dash_in_cart.jpg)

It is built and tested on one cart, and today it only supports that cart's
parts:

- a 2023 Bintelli 6-seater (model not confirmed; see [`docs/carts/owner-cart.md`](docs/carts/owner-cart.md));
- a QF-platform Android head unit, model K706, 1280x720, on a 3D-printed dash mount ([model](https://a360.co/4fwmOUS); [`docs/head-units/k706.md`](docs/head-units/k706.md));
- a Tercel motor controller read over the EXCAR FTDI cable (read-only by default);
- a Lester charger over Bluetooth LE;
- optionally, a BattleMesh relay box on USB for lights and the mesh radio.

The saved cart setup can omit the controller, charger or relay box. A different
controller or charger family, or a live BMS or shunt, needs a driver. The
[hardware support table](docs/README.md) covers each role.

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

GitHub Actions runs the same gate on every push and builds a test APK;
version tags become signed releases: [`docs/ci.md`](docs/ci.md).

Format check, `analyze` and tests for the app and every package. Lint
rules and suppression conventions: [`docs/quality/README.md`](docs/quality/README.md).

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
the app acts on the cart or the head unit: [`docs/safety.md`](docs/safety.md).
