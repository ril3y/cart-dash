# Cart Dash

A Flutter launcher/dashboard for the HIZPO QF001 Android head unit
(1280x720) in a 2023 Bintelli Beyond: live motor-controller data (EXCAR,
read-only), Lester charger data over BLE, and modular mini apps.

Private. Design: `docs/specs/2026-10-17-cart-dash-design.md`.

## Layout

| Path | What |
|---|---|
| `apps/cart_dash` | The dash app (macOS for development, Android for the head unit) |
| `packages/vehicle_bus` | Signal model and bus; no driver imports |
| `packages/cart_core` | The only package that imports drivers |
| `packages/cart_ui` | Design system and dash widgets |
| `packages/media_source` | Media app backend (`MediaSource`, `SimMediaSource`); not vehicle data |
| `packages/location_source` | GPS input (`LocationSource`, `SimLocationSource`); `cart_core` mirrors it to `gps.*` |
| `packages/excar_*` | Read-only EXCAR controller protocol, tables and driver |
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

The controller is read-only: the protocol encoder, the driver and the TCP
bridge all refuse anything but the READ opcodes C0, 01 and 04. Charger
commands (Start and Stop only; the charger decides Equalize itself) need a
1.5 s hold and are refused while the cart is moving; in sim mode they are
only logged, with the live charger they are sent (after a one-time notice)
and checked on the bus.
