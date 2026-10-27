# From a stock K706 head unit to a Cart Dash cart

How to take a stock ROCO K706 Android head unit (QF/Unisoc UIS7862, sold for golf carts) and turn it
into the Cart Dash dashboard on a Bintelli cart with an EXCAR controller and a Lester charger. Written
as a runbook first and a blog outline second. Every change lists how to undo it.

Status: **work in progress.** Steps marked ✅ were done and verified on the owner's unit (2026-10-26).
Steps marked 🔜 are planned. The "Change log" at the end records every change actually made to this
unit, in order.

Background research lives next to this file: `k706.md` (everything learned about the head unit),
`k706-harness.json` (the vendor pin view, transcribed), `../carts/owner-cart.md` (the cart's wiring),
`../controller/` (controller input mapping), `../specs/hardware-profiles.md` and
`../specs/head-unit-abstraction.md` (where this is heading in code).

---

## 0. What you start with

- **Head unit:** "Android 15" on the box; actually **Android 10** (SDK 29), Unisoc UMS512, 1280×720 at
  density 160, model `K706`, brand `ROCO`, manufacturer `mid`, `ro.qf.platform=7862`, hardware
  revision `QF001`. The firmware is "QF" (qianfeng): the stock launcher, settings, Bluetooth, music,
  DSP and vehicle apps are all `com.qf.*` system apps.
- **Cart:** Bintelli 6-seater (2023), 48 V flooded lead-acid pack, EXCAR motor controller
  (variable table TFW-P0301, firmware 3.1), Lester Summit charger with Bluetooth LE.
- **Cable:** the controller's diagnostic cable is an FTDI FT232 USB-serial adapter
  (`0403:6001`, "CC-CBL-EXCSE"), plugged into a USB 2.0 hub on the head unit.

## 1. Back up the whole unit first ✅

Before changing anything, dump every partition. With a root adb shell (step 2):

```sh
adb shell ls -l /dev/block/by-name/            # the partition map
# for each partition (boot, recovery, super, uboot, trustos, vbmeta*, persist, qfdata*, userdata, ...):
adb exec-out "dd if=/dev/block/by-name/<name> bs=4M 2>/dev/null | gzip -1" > <name>.img.gz
```

Also save `getprop`, both `build.prop` files, `/proc/partitions` and `pm list packages -f`, and take
SHA-256 sums on the device. The owner's backup is on the home server (`headunit-k706-dump/`, see
`k706.md`). Restore a partition with `gunzip -c <name>.img.gz | adb shell "dd of=/dev/block/by-name/<name>"`.

## 2. Get adb (root) on the unit ✅

The stock firmware hides Android's Developer options behind a factory code.

1. Open **Car Settings**, find the factory password field, enter **`114477`**. This toggles
   `persist.sys.qf.development` and shows Android's **Developer options**.
2. Android **Settings → Developer options → USB debugging: on.**
3. Wireless adb: the owner's unit listened on **port 9876**. Make it survive reboots:
   `adb shell setprop persist.adb.tcp.port 9876`. Then `adb connect <unit-ip>:9876`.
4. The adb shell is **root** (`uid=0`, context `u:r:su:s0`). `ro.adb.secure=0`, so adb needs **no
   authorization**: anyone on the same network can get a root shell. See "Security" below.

**Trap 1: adb switches itself off.** Car Settings runs `CheckDevelopmentRunnable` on every key-on: it
sets `adb_enabled` to 1 only if `persist.sys.qf.usb.debug=true`, otherwise to 0. Manual USB debugging
therefore lasts until the next key cycle or reboot.

**Trap 2: don't "fix" trap 1 with `persist.sys.qf.usb.debug=true`.** `/system/bin/boot_init.sh` reads
the same flag at boot and, when true, puts the USB port into **device** mode
(`/sys/devices/platform/soc/soc:aon/5fff0000.usb/musb_mode = device`). The hub and the controller cable
then vanish. Factory code `77889912` does the same thing. If it happens, put the port back:
`adb shell 'echo host > /sys/devices/platform/soc/soc:aon/5fff0000.usb/musb_mode'` and set the flag
back to `false`.

**The fix: Cart Dash keeps adb on itself** ✅ (after step 3, once Cart Dash is installed). Keep
`persist.sys.qf.usb.debug=false` so the port stays a host, and give Cart Dash the one permission it
needs to write `adb_enabled`:

```sh
adb shell pm grant com.ril3y.cartdash.cart_dash android.permission.WRITE_SECURE_SETTINGS
```

Cart Dash's `AdbKeeper` then switches adb back on whenever it sees `adb_enabled` drop to 0, at boot,
when the app starts, and on key-on (`com.qf.action.ACC_ON`). It's a developer setting:
Settings → Data sources → **Keep adb on** (on by default once the permission is granted). Verified
2026-10-26: `settings put global adb_enabled 0` → back on within a second, wireless adb reconnects.
Undo: turn the setting off, or `pm revoke com.ril3y.cartdash.cart_dash android.permission.WRITE_SECURE_SETTINGS`.
Re-run the grant after a fresh install (an uninstall drops it; `adb install -r` keeps it).

## 3. Install Cart Dash ✅

Build (on the Mac, from `cart-dash/apps/cart_dash`):

```sh
flutter build apk --config-only
cd android && JAVA_HOME=/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home \
  ./gradlew assembleRelease -Ptarget-platform=android-arm64 \
  -x lintVitalAnalyzeRelease -x lintVitalReportRelease -x lintVitalRelease
adb install -r ../build/app/outputs/apk/release/app-release.apk
```

- Why the odd build: `flutter build apk --release` fails a Google Play lint because the app targets
  **SDK 28 on purpose** (so it can manage Wi-Fi itself on Android 10). Skipping just that lint is fine
  for sideloading. Use JDK 21: the JDK bundled with Android Studio was empty here and JDK 25 is too new
  for this Gradle.
- **Play Protect** blocks the first install ("Unsafe app blocked … built for an older version of
  Android"). Tap *More details → Install anyway* on the unit, or turn off *Verify apps over USB* in
  Developer options.
- Grant **location** when asked (GPS and Bluetooth scanning need it).
- On first launch Cart Dash defaults to **live** hardware on the head unit (controller over USB,
  charger over BLE); simulation is for the Mac/dev build only.

## 4. Make Cart Dash the home screen ✅ (survives reboot: 🔜 to verify)

The vendor home key ignores Android's HOME role; it launches whatever package
`persist.sys.qf.launcher` names, and the vendor resets that to its own launcher at boot.

1. Cart Dash declares itself a HOME app (manifest) and runs full-screen (immersive), so the vendor
   status bar disappears.
2. Disable every stock launcher theme so nothing else can take Home:
   ```sh
   for p in $(adb shell pm list packages | grep 'com.android.launcher\.' | cut -d: -f2); do
     adb shell pm disable-user --user 0 $p; done
   ```
   (11 packages: city, gradient.black, simple.blue, morning.light, water.droplets, swood.grain,
   black.blue, blue.light, star.blue, undercurrent, fantasy.purple.)
3. Point the vendor at Cart Dash and set Android's home:
   ```sh
   adb shell setprop persist.sys.new_set_launcher 1
   adb shell setprop persist.sys.qf.launcher com.ril3y.cartdash.cart_dash
   adb shell cmd package set-home-activity com.ril3y.cartdash.cart_dash/.MainActivity
   ```
- Undo: `pm enable` the launcher packages, set `persist.sys.qf.launcher` back to
  `com.android.launcher.city`. With all stock launchers disabled, if Cart Dash ever fails to start,
  recovery is over adb, which is why step 2's adb fix matters.
- 🔜 The vendor's own picker also updates a config-service item (`launcher_default_app`); check whether
  Home still opens Cart Dash after a reboot, and if not, update that item too.

## 5. Bluetooth: turn on Dual BT so apps can use BLE ✅

Out of the box the phone runs on an **external** Bluetooth module (SuDing, Realtek RTL8761) driven by
the vendor's `gocsdk` stack, and Android's own Bluetooth stack never starts its core
(`message loop is null for thread bt_main_thread`). No app can scan BLE, so the Lester charger can't be
reached.

1. Enable **Dual BT**: factory code **`20231006`**, or `adb shell setprop persist.sys.double_bt true`,
   then reboot. (`20231007` turns it off again.)
2. After the reboot Android's Bluetooth is a **separate internal radio** that starts **off**. Turn it
   on (Android Settings → Bluetooth, or `adb shell svc bluetooth enable`). It comes up with its own
   address and all profiles, including GATT.
3. The phone stays on the vendor module (handsfree, music) and isn't affected.

Verified 2026-10-26: Cart Dash's charger scan sees ~30 BLE devices, connects to the Lester charger, and
reads charger output volts/amps, AC line volts and amp-hours.

## 6. Time zone 🔜

The clock (UTC) is right; the zone is `Asia/Shanghai` and nothing updates it (no SIM). Cart Dash
Settings → **Time & date** shows the dash in any zone you pick, and its **"Set system zone"** button
writes `persist.sys.timezone` (works because SELinux is permissive). The rest of Android follows after
the next reboot. Undo: `adb shell setprop persist.sys.timezone Asia/Shanghai`.

## 7. The controller (EXCAR) ✅

- No kernel FTDI driver on this unit (`CONFIG_USB_SERIAL_FTDI_SIO` off), so Cart Dash drives the cable
  from userspace through Android's USB host API (38400 8N1, DTR on). Strictly **read-only**: only
  whitelisted read frames are ever sent.
- A USB-attach filter grants the app USB permission when the cable is plugged in.
- Check: Controller → Live shows ~188 live readings; Controller → Info shows the firmware and table.

## 8. Map this cart's inputs with the wizard ✅

Controller → Changes → **Input mapping**: a 10-second "leave the cart alone" baseline, then guided steps
(reverse, neutral, forward, brake, park brake, throttle, key). It reports which register moved for each
step and exports a report to the unit. On the owner's cart: park brake = `DISignal` bit 14
(active-low), foot pedal not sensed, gear = `FwdDI`/`RevDI`. Those facts live in the cart profile
(`assets/cart/cart_profile.json`) with verified dates. 🔜 The wizard will write the profile itself.

## 9. Keep Android's status bar and shade off the screen 🔜 (to verify on the unit)

Even in immersive mode, a swipe from the top edge slides the vendor's SystemUI status bar over Cart
Dash, and a second pull opens its white notification shade. WindowManager decides this, not the app:
any touch that starts within the status bar's height of the top edge and moves down counts, and that
height is **72 px** here (`sys.status_bar_height`), more than Cart Dash's 56 px top bar. So pulling
Cart Dash's own Control Center down from its top bar also slides the system bar in.

No QF switch hides it: SystemUI, Car Settings and the QF framework only have navigation-bar props
(`persist.sys.qf.hide.navibar`, `persist.sys.qf.show.navibar`, `persist.sys.float_navi_bar`), and this
unit has no navigation bar. What works on this Android 10 build is a **negative top overscan**. The
status bar is laid out inside the overscan area, so with a top overscan of −72 it sits above the
glass, and the swipe slides it in off screen. Cart Dash keeps the whole glass, because its window
asks for the overscan area (`FLAG_LAYOUT_IN_OVERSCAN`).

1. **Try it by hand first** (WindowManager saves it in `/data/system/display_settings.xml`, so it
   survives a reboot; nothing on `/system` changes):
   ```sh
   adb shell wm overscan 0,-72,0,0
   ```
   Then check:
   - Cart Dash still fills the screen exactly: the top bar sits at the top, nothing is cut off.
   - A swipe down from the top edge shows nothing.
   - A pull on Cart Dash's top bar opens only the Control Center.
   - `adb shell cmd statusbar expand-notifications` still opens the shade, but no touch can reach it.
2. If it looks right, turn on **Settings → Display → Hide Android's status bar** in Cart Dash. Cart
   Dash then sets the same overscan itself at every start (through the WRITE_SECURE_SETTINGS grant
   from step 2), and turning the switch off puts it back.
- **Side effect:** other apps lose their top 72 px (their top edge is above the glass). That
  includes the vendor's Car Settings, Bluetooth and the reverse camera (QF_BackCar), if they are ever
  opened.
- **Undo:** turn the switch off, or run `adb shell wm overscan reset`. If Cart Dash is ever
  uninstalled while the switch is on, run `wm overscan reset` by hand.
- **Only the shade, until the next reboot:** `adb shell cmd statusbar send-disable-flag
  statusbar-expansion` stops the shade from opening; the bar still slides in. Undo:
  `adb shell cmd statusbar send-disable-flag` with no flags.
- **Ruled out:**
  - `settings put global policy_control immersive.full=*`: the swipe still reveals the bar.
  - `settings put secure user_setup_complete 0`: it stops the swipe, but also the Home key and the
    media keys.
  - A resource overlay or init script on `/system` or `/product`: dm-verity is enforcing, so the unit
    would fail to boot.
  - Disabling SystemUI: it also runs the volume OSD, USB/permission dialogs and the QF broadcasts.

## 10. Still to do 🔜

- Verify Home after reboot (step 4).
- Put Cart Dash on the vendor's **sleep whitelist** so it isn't killed when the cart sleeps
  (`/great/sleep/sleep_whitelist`, one package per line, or Car Settings → Factory → Sleep White List),
  and handle the ACC on/off broadcasts.
- Staying on while charging (needed to record charge curves): check whether **G2 B+** is constant
  (meter, key off); then feed B+/ACC from a supply that's live while charging and hold **G3 ACC** on
  while the charger has AC (e.g. a relay-box channel). Pinout in `k706.md` / `k706-harness.json`.
- Headlights: wire the head unit's ILL input (`sys.qf.vehicle.headlight_state`), or use the relay box.
- Custom boot animation at `/great/bootanimation.zip`.
- Lock down adb (see Security).

## Security

- adb accepts unauthenticated connections and gives root (`ro.adb.secure=0`, su context). On a shared
  or public network, turn wireless adb off when not developing.
- SELinux is permissive. The vendor MCU binder (`mcu_service`) and the EQ service check no
  permissions: any installed app can change volume, EQ or send raw CAN frames.
- Factory codes `225588`, `22558800`, `22558899` reset the unit (`22558800` wipes it). Don't enter them.

---

## Change log for the owner's unit

Every change made to this unit, in order. "Undo" restores the previous state.

| When (2026-10-26) | Change | How | Undo |
|---|---|---|---|
| before session | Wireless adb on 9876, developer options shown | owner, via Car Settings + Developer options | toggle off |
| ~02:51 | Installed Cart Dash (`com.ril3y.cartdash.cart_dash`) | adb install (owner tapped Play Protect "install anyway") | `pm uninstall` |
| ~02:58 | Cart Dash made a HOME app + full-screen | app build (manifest) | reinstall older build |
| ~03:15 | Home key → Cart Dash | `setprop persist.sys.new_set_launcher 1`, `persist.sys.qf.launcher=com.ril3y.cartdash.cart_dash`, `cmd package set-home-activity` | `persist.sys.qf.launcher=com.android.launcher.city` |
| ~03:10 | Installed Charger Link (`com.rileyporter.charger_link`) | adb install | `pm uninstall` |
| ~03:33 | Cleared Cart Dash app data once | `pm clear` (to apply the live-source default) | — |
| ~03:33 | Location permission granted to Cart Dash | owner tapped the prompt | revoke in Settings |
| ~04:51 | Debug prop set and cleared (diff-format test) | `setprop debug.cartdash.test 1` then `""` | none needed |
| ~04:49 | Helper script on the unit | `/data/local/tmp/propwatch.sh` (+ `a`, `b`, `pw_prev`, `pw_cur`) | `rm` |
| 05:04 | Android Bluetooth restarted (diagnosis) | `svc bluetooth disable; svc bluetooth enable` | — |
| ~05:10 | Wireless adb port persisted | `setprop persist.adb.tcp.port 9876` | `setprop persist.adb.tcp.port ""` |
| ~05:10 | **Dual BT on** + reboot | `setprop persist.sys.double_bt true`; `adb reboot` | `setprop persist.sys.double_bt false` (or code `20231007`) + reboot |
| ~05:20 | USB debugging re-enabled | owner (Developer options) | — |
| ~05:20 | adb kept on (later reverted) | `setprop persist.sys.qf.usb.debug true`; `settings put global adb_enabled 1` | see next rows |
| ~05:21 | Android Bluetooth (internal radio) on | `svc bluetooth enable` | `svc bluetooth disable` |
| ~05:22 | Installed combined Cart Dash build (park-brake light, time & date, recorder fix, input maps) | adb install | reinstall older build |
| ~05:22 | **All 11 stock launchers disabled**; Home → Cart Dash again | `pm disable-user --user 0 com.android.launcher.*`; launcher props + set-home-activity | `pm enable <pkg>` for each |
| ~05:30 | USB port back to host (the hub had vanished) | `echo host > …/5fff0000.usb/musb_mode` | — |
| ~05:31 | `persist.sys.qf.usb.debug` back to **false** (it forces device mode at boot) | `setprop persist.sys.qf.usb.debug false` | — |
| ~05:31 | Cart Dash build with **AdbKeeper** (keep adb on) installed | adb install -r | reinstall older build |
| ~05:31 | Cart Dash granted `WRITE_SECURE_SETTINGS` | `pm grant com.ril3y.cartdash.cart_dash android.permission.WRITE_SECURE_SETTINGS` | `pm revoke …` |
| ~05:32 | Tested: adb switched off on purpose, Cart Dash switched it back on | `settings put global adb_enabled 0` | — |
| ~05:45 | Cart Dash build with charger label fixes installed (grant kept) | adb install -r | reinstall older build |
| ~06:05 | Cart Dash build: auto-open Charging on plug-in, plug icon, red (P) | adb install -r | reinstall older build |
| ~06:30 | Cart Dash build: charging animation, ODO under the cart, bigger stage (stage agent) | adb install -r | reinstall older build |
| ~06:45 | Cart Dash build: ODO block under the cart, live charger Start/Stop with the command notice, charger selection lock | adb install -r | reinstall older build |
| before 06:34 (unit clock) | Cart Dash build: app-wide auto-dim and screen saver (burn-in protection), bigger saver while charging | adb install -r | reinstall older build |
| ~06:43 (unit clock) | Cart Dash build: own GPS channel (`LocationChannel`, re-requests when the firmware drops it); Maps shows the cart | adb install -r | reinstall older build |
| ~06:49 (unit clock) | Cart Dash combined build: charge sessions + live V/A chart (`cart_log.db` in app storage), head-unit volume on the rail, opt-in album art (off). Volume test: 22 → 20, mute on/off, back to 22 | adb install -r | reinstall older build; volume is back at 22 |
| ~07:02 (unit clock) | Cart Dash build: Wi-Fi joins WPA2/WPA3 transition networks (iPhone hotspot) as WPA2; WPA3-only networks get PMF. Album art lookup switched on in Settings › Media (owner's request) | adb install -r; Settings toggle | reinstall older build; toggle off |
| ~07:06 (unit clock) | Cart Dash build: head-unit auto-detect (QF platform, K706 model) | adb install -r | reinstall older build |
| ~07:11 (unit clock) | Cart Dash build: phone song restored after an app restart (last song saved in app prefs) | adb install -r | reinstall older build |
| ~07:25 (unit clock) | Cart Dash build: charge chart window picker (All / 2 h / 1 h / 30 m), no clipped stage labels | adb install -r | reinstall older build |
| ~07:35 (unit clock) | Cart Dash build: over-voltage cutback alarm while charging shown as expected (no status-bar alert) | adb install -r | reinstall older build |
| ~07:45 (unit clock) | Cart Dash build: resizable Home widgets and owner-arranged pages (layout migrated, home.v1 kept); over-voltage cutback also expected while stopped | adb install -r | reinstall older build |
| ~07:50 (unit clock) | Cart Dash build: charge readout on the stage made smaller so "Full in" clears the cart's roof | adb install -r | reinstall older build |
| ~07:55 (unit clock) | Removed leftover vendor tasks (Sound app, Car Settings) from the back stack | `am stack remove` | none needed |
| ~07:57 (unit clock) | Cart Dash build: Trips app (Now / History / Trends, trip recording to cart_log.db), Settings › Trips minimum length | adb install -r | reinstall older build |
| ~08:05 (unit clock) | Cart Dash build: Settings › Sound (Cart Dash EQ, balance/fader, loudness; off by default, nothing sent until switched on) | adb install -r | reinstall older build; vendor Sound app re-applies its own settings at its next start |
| ~08:10 (unit clock) | Cart Dash build: Island theme + sun/moon (real day/night at civil dusk/dawn), Sun and moon widget, Tides app (NOAA predictions cached on the unit, nearest station picked from GPS) | adb install -r | reinstall older build |
| ~08:20 (unit clock) | Cart Dash build: Weather app (NWS forecast + alerts, status-bar weather icon), Sound as its own app (always applied, no switch; handle-only drags) | adb install -r | reinstall older build |
| ~08:30 (unit clock) | Cart Dash build: post-charge stages read Equalizing / Balancing (blue) instead of "Full in 0 m" | adb install -r | reinstall older build |
| ~08:30 (unit clock) | Cart Dash build: post-charge stage blue throughout (arch, fill animation, stage bar, chart band) | adb install -r | reinstall older build |
| ~08:36 (unit clock) | Cart Dash build: focus layout (apps full width beside a compact cluster), gear and park brake in the status bar, stage narrowed to 544 px | adb install -r | reinstall older build |
| ~08:45 (unit clock) | Cart Dash build: Tides widget high/low marks, blue saver post-charge, label/About/Battery text fixes, stage with less padding | adb install -r | reinstall older build |
| next morning (unit clock) | Cart Dash build: Tides 2×2 widget shows the curve only | adb install -r | reinstall older build |
| next morning (unit clock) | Cart Dash build: Settings › Bluetooth (name CAR1786, PIN 0000, connected phone via btBinderPool), Add-phone guide, status-bar BT icon opens it; Media with big cover and "+" | adb install -r | reinstall older build |
| next morning (unit clock) | Granted READ_LOGS to Cart Dash, so Add phone can show the module's pairing code from logcat | `pm grant com.ril3y.cartdash.cart_dash android.permission.READ_LOGS` | `pm revoke … READ_LOGS` |
| next morning (unit clock) | Cart Dash build: moon tracking (tilt, rise/set, supermoon) in the Sun and moon widget and the Tides chip | adb install -r | reinstall older build |
| next morning (unit clock) | Cart Dash build: Control Center (pull down on the top bar; notifications; EXPAND_STATUS_BAR permission to collapse the system shade, which so far doesn't trigger: the shade opens without focus loss) | adb install -r | reinstall older build |
| next morning (unit clock) | Cart Dash build: Media names the phone; driver info on the right (cart profile layout.infoSide), compact driving column, every top-bar icon tappable, app-registered top-bar figures, Theme & display first | adb install -r | reinstall older build |

Earlier sessions also created the partition backup on the home server; nothing on the unit was changed
to make it.
