# Safety

What Cart Dash may do to the cart and the head unit, under which
conditions, and what the code does to stop anything else. A cart carries
people: treat every rule here as fixed. Changing one needs a design note
and a review, not only a code change. Last checked against code:
2026-12-14, `feature/live-data`.

## The rule of thumb

Reading is open; acting is narrow and checked. This page lists the ways
the app acts on the cart's hardware (controller, charger, relay box) and
the head-unit settings it changes itself, and what checks each one. If
you find one that is not here, that is a bug in the code or in this page:
report it.

Two things the checks below do **not** prove: that the cart is physically
standing still (they use the speed readings the dash has), and that a
load really has power (a relay readback confirms the relay's pin, not the
lamp).

## Motor controller

**Default build: read-only.** Every frame to the controller must be GETINFO
(`0xC0`), READMEM (`0x01`) or READMEM_EX (`0x04`). The list is
`packages/excar_protocol/assets/opcode_whitelist.json`; the Dart encoder and
`tools/excar_tcp_bridge.py` are tested against it, and each link checks
every frame (`assertReadOnlyFrame`) before a byte goes out. The Controller
app still gets a drive-mode service in this build, but every write it
offers is refused as unavailable.

**Only in a build made with `--dart-define=CARTDASH_CONTROLLER_WRITES=true`**,
WRITEMEM_EX (`0x05`) to the RAM parameters named in `kTuningTargets`
(`packages/excar_protocol/lib/src/tuning_write.dart`), each within a fixed
range; never EEPROM, never a control register. Three separate paths use it:

| Path | Needs | What it writes |
|---|---|---|
| Drive modes | the writes build; the owner picks a mode in the Controller app and confirms | the exact preset vectors of the drive-mode spec, or a restore of the recorded baseline |
| Parked-test probe | the writes build **and** `CARTDASH_PROBE_TEST`; an operator command file, never the UI; direction neutral | one fixed test vector and its restore |
| Pedal offset | the writes build **and** `CARTDASH_PROBE_TEST`; the same operator command file; neutral | `ThroOffset` from the baseline value to the set offset, or back |

Pinning a controller cable by VID and PID keeps that connection read-only,
including in a writes-enabled build. The picker also saves the product name
and USB serial when Android exposes them. Enumeration uses existing USB
permission. Cables with identical visible descriptors remain ambiguous and
require disconnecting the other adapter before selecting a target. Automatic
selection requires a unique supported cable, and the app also checks the
configured controller and input map against the bundled target before
offering writes.

Nothing writes in the background or re-applies a mode at key-on. Policy
and reviews: `docs/specs/2026-11-26-drive-modes.md`, sections 10, 13 and
14. Changing the writable set needs a new review.

## Charger (the Lester)

- **Start and Stop only.** No Equalize (the charger decides that itself),
  no profile or label changes, and the dash never sets the charger's clock
  (`packages/cart_core/lib/src/confirmed_intent.dart`,
  `packages/cart_core/lib/src/charger_source.dart`).
- **Each command needs a confirmed intent**: the control on the built-in
  Charging screen held for at least 1.5 s; the intent is single use and
  expires after 10 s.
- **Refused when:**
  - the last known controller speed (`drive.speed_mph`) is non-zero, in
    either direction, even if that value is stale. A missing speed or a
    last known zero does not block: the dash cannot prove the cart is
    standing still;
  - in `live`: the owner has not accepted the one-time charger notice, the
    link is not ready, another command is still being checked, or the
    charger's fresh state does not allow it. For Start that means: a fresh
    "not charging", AC present, a fresh battery voltage of at least 12 V
    (`ChargerCommandGate.minBatteryVolts`; a fresh 11 V still blocks), and no
    reported charger LED fault other than "short". For Stop: a fresh
    "charging". A missing or stale fault reading does not block by itself;
    the charger normally reports fault, AC and voltage together;
  - in either mode: the charger link has been released to the phone (the
    charger's own app); no command goes out until the dash takes it back
    (`packages/cart_core/lib/src/confirmed_intent.dart`).
- In `sim` commands are only logged; in `live` they are sent and the bus is
  watched to see the effect.

## Relay box (lights and accessories)

The box is optional (`RELAY_SOURCE=off`). When it is connected, the app can
switch its outputs in these ways:

- **The owner**, from Lighting, its home widget and the "All lights off"
  action (through the accessory port).
- **Lighting automation**, if the owner turned it on (`apps/cart_dash/lib/src/lighting/`).
- **Reassert:** an accessory marked "lock while moving" that something else
  turned off while moving is turned back on, once per drive.
- **Restore:** when the box reconnects, latching accessories that were on
  and now read off are turned back on only if the owner set that
  accessory's restore policy to do so (after a box restart, or also after
  key-on); otherwise the screen offers a one-tap restore.
- **The momentary watchdog:** a momentary output (horn-style) that stays
  on past its configured maximum without a press from this dash (another
  controller on the box can hold it) is switched off, with a notice
  (`_watchdog` in `packages/cart_core/lib/src/relay/accessory_service.dart`).
- **Settings › Devices › Relay box** (the box admin port): click tests,
  binding, disabling another controller on the box, reprovisioning.

How it is checked:

- On/off commands are absolute (never a toggle) and confirmed by reading
  the output back. A momentary output (a horn-style pulse) is confirmed by
  the box's console reply only.
- **"Moving"** for the box's lockouts is `MotionRule`
  (`packages/cart_core/lib/src/relay/motion.dart`): above 2 mph for at
  least 2 s on a fresh controller speed, else a fresh GPS speed. With
  neither fresh, the cart counts as parked only if the controller link is
  `off` (key off) or the parking brake reads engaged, or the owner's
  setting says unknown speed is parked; otherwise unknown speed counts as
  moving. While moving, "All lights off" needs a hold.
- On the owner's cart the headlights are wired in parallel with the cart's
  own switch: the relays cannot turn off headlights the cart's switch has
  on, and the screen says so. Check this on any other cart.
- `body.lights` (are the headlights on?) is the head unit's light input as
  chosen in Lighting settings, never a relay readback. With no input chosen
  it has no value; with the simulated controller a simulated toggle drives
  it.

## Head unit

The app changes these head-unit settings itself:

- **USB debugging (adb) is kept on** (`AdbKeeper.kt` in
  `apps/cart_dash/android/app/src/main/kotlin/com/ril3y/cartdash/cart_dash/`):
  at start-up, at boot, at key-on and whenever it sees it switched off,
  even with no Flutter screen running. Only when the app has been granted
  WRITE_SECURE_SETTINGS over adb, and only while its keep-on setting is on
  (on by default). The K706's own settings app turns adb off at every
  key-on; this is for development.
- **The system time zone**, two ways: automatically to the zone of the
  cart's GPS position when automatic time zone is on
  (`apps/cart_dash/lib/src/time/zone_sync.dart`, a real fix only), and when
  the owner taps "Set system zone" in Settings › Time
  (`apps/cart_dash/lib/src/time/time_page.dart`). The app never sets the
  wall-clock time. It can tell when the clock is wrong: the dash's own
  `ClockCheck` compares system time with the hardware clock (RTC), with no
  charger involved (`apps/cart_dash/lib/src/time/clock_check.dart`); correcting it is up to Android's
  network time, which needs a network and automatic time on.
- **Panel brightness**, when the owner changes it, and automatically when
  brightness follows the sun (day and night levels, applied at each change;
  `apps/cart_dash/lib/src/control/panel_brightness.dart`).
- Volume and Wi-Fi networks, when the owner changes them in the app.
- On the K706, never read the MUSB `regdump` debug file: it reboots the
  head unit.

## Who can command at all

`DashController` claims the backend's command ports once each
(`apps/cart_dash/lib/src/dash_controller.dart`) and hands them on:

| Port | Claimed by | Can be used from |
|---|---|---|
| `ChargerCommandPort` | DashController | the Charging screen (with a confirmed intent) |
| `AccessoryCommandPort` | DashController | Lighting, its home widget, the "All lights off" action, lighting automation |
| `BoxAdminPort` | DashController | Settings › Devices › Relay box |
| `MeshMessagePort` | DashController | Messages, and the message alerts' Hear action (marks a message heard: `apps/cart_dash/lib/src/messages/message_alerts.dart`) |
| drive-mode service | DashController | the Controller app (writes only in the writes build), and the operator command file (probe and pedal offset, only with `CARTDASH_PROBE_TEST` too: `apps/cart_dash/lib/src/controller/probe_command_file.dart`) |

- **Mini apps can only read**: the bus keys their manifest grants
  (`docs/mini-apps.md`). No scope or grant allows a write.
- The main `cart_core` library hands out no driver, link or controller
  (`packages/cart_core/test/no_command_surface_test.dart`). The transport
  seam `packages/cart_core/lib/serial_link.dart` deliberately exports link
  types, for the app to build its USB link.
- Outside `cart_core`, `cart_ble` and `cart_mesh` (and drivers importing
  each other), no package may import a driver package that the boundary
  test knows by name (`packages/cart_core/test/import_boundary_test.dart`).
  A new driver family must be added to that test.

## When you add a driver

A new controller, charger or battery monitor starts **read-only**. Any
command it needs gets its own port, a confirm rule, a "not while moving"
check where it matters, a design note and a review, before it is built in
by default.
