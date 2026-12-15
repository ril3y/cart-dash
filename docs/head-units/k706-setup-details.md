# K706 setup: the details

> **Start with the short guide, [`k706-setup-guide.md`](k706-setup-guide.md).** This page is the
> reference behind it: why each step is needed, what to check, how to undo it, the traps found on
> the way, and the history of the owner's unit. Step numbers here are this page's own.


This guide takes an unboxed Android golf-cart head unit on the **QF firmware** (here a ROCO K706,
Unisoc UMS512 / "UIS7862") and turns it into the cart's dashboard. At the end, Cart Dash is the
home screen and shows:

- the motor controller live (EXCAR, over its FTDI USB cable, read-only);
- the charger live (Lester, over Bluetooth LE);
- GPS, sound, the phone over Bluetooth, and weather and tides.

It is written so that someone with a similar cart and a similar head unit can reproduce the owner's
results. Every step has a check and an undo.

- **Steps** (sections 0–16) are the procedure to follow, in order.
- The **change log** at the end is the history of what was actually done to the owner's unit, in
  the order it happened, including detours. You don't need to replay it.
- Background research: [`k706.md`](k706.md) (everything learned about the unit),
  [`k706-harness.json`](k706-harness.json) (the vendor pin view, transcribed),
  [`../carts/owner-cart.md`](../carts/owner-cart.md) (the owner's cart wiring),
  [`../controller/input-maps.md`](../controller/input-maps.md) (controller input mapping),
  [`../specs/hardware-profiles.md`](../specs/hardware-profiles.md) and
  [`../specs/head-unit-abstraction.md`](../specs/head-unit-abstraction.md) (how the code models
  head units).

**Legend.**

- ✅ done and verified on the owner's unit.
- 🔜 not done yet on the owner's unit.
- ⚠️ unverified: the result isn't known.
- **[QF]** applies to any head unit on the QF firmware (`com.qf.*` system apps, `mcu_service`,
  `ro.qf.platform`), whatever the brand on the box.
- **[K706]** was seen on this model only. Check it on yours before relying on it.
- **[cart]** is specific to the owner's cart.

**Owner-specific values are examples.** Wherever this guide shows the owner's values, it marks them
"example". Replace them with yours. These are the unit's LAN address `192.168.1.101`, its Bluetooth
name `CAR1786`, and the cart profile values (Bintelli 6-seater, EXCAR TFW-P0301, 48 V / 220 Ah). Home
coordinates, Wi-Fi names and keys, and phone names are never written into this repo. Keep it that way.

The last read-only check of the owner's unit against this guide was on **2026-10-27**: props, settings,
packages, grants, USB and Bluetooth state. See "Checked against the unit" near the end.

---

## What you get

Cart Dash replaces the vendor launcher and runs full-screen at 1280×720. It has:

- **Home.** The cart "stage": speed, power, state of charge, gear and park brake, with live charging
  animations. Beside it are resizable widgets on pages the owner arranges: media, map, tides, weather,
  and sun and moon.
- **Apps.**
  - Charging: live volts/amps chart and stages, with history for every charge.
  - Battery; Trips (recording, history, trends); Map (the unit's own GPS).
  - Media: the phone over Bluetooth, with optional album art.
  - Sound: EQ, balance/fader and loudness on the head unit's own amplifier path.
  - Controller: about 188 live readings, changes, power, faults, info, and the input-mapping wizard.
  - Lighting, Tides (NOAA, cached offline), Weather (NWS with alerts; Open-Meteo outside the US) and
    Settings.
- **Top bar and Control Center.** Every icon in the top bar is tappable. Pull down on the top bar
  for quick tiles, sliders and notifications.
- **Head-unit integration.** Cart Dash uses the unit's volume, the vendor Bluetooth phone module,
  burn-in protection (auto-dim, screen saver), a day/night theme from real sunrise and sunset, and
  an adb keep-alive.

Screenshots, taken on the owner's cart from the head unit:

- [Set 1, 2026-10-26](../screens/k706-2026-10-26/README.md): Home, Charging (now, history,
  detail), Map, Media, Battery, Trip, Controller, Lighting, Settings, About.
- [Set 2, 2026-10-26](../screens/k706-2026-10-26-v2/README.md): the focus layout, Tides,
  Weather, Sound, Media, Bluetooth and Control Center.

---

## 0. Prerequisites

**Hardware**

| What | The owner's | Notes |
|---|---|---|
| Head unit on the QF firmware | ROCO K706: "Android 15" on the box, actually **Android 10** (SDK 29); Unisoc UMS512; 1280×720 at density 160; model `K706`, brand `ROCO`, manufacturer `mid`; `ro.qf.platform=7862`; hardware revision `QF001` | Golf-cart units are sold under many brands. What matters is the QF firmware, not the brand (see "Identify your unit") |
| Motor controller + diagnostic cable | EXCAR (table TFW-P0301, firmware 3.1); cable "CC-CBL-EXCSE" = FTDI FT232, USB `0403:6001` | Cart Dash only reads. Other controllers aren't supported |
| USB hub | a USB 2.0 hub on the head unit's USB port | The cable plugs into the hub |
| Charger | Lester Summit with Bluetooth LE | Optional; without it, Charging stays empty |
| Wi-Fi | home Wi-Fi and/or a phone hotspot | For the build/adb link, maps, weather and tides |
| Cart | Bintelli 6-seater (2023), 48 V flooded lead-acid (8 × 6 V), 220 Ah **[cart]** | Your values go into the cart profile (step 3) |

**On the computer** (the owner uses a Mac; Linux works the same way)

- **adb** (Android platform-tools).
- **Flutter**, stable. The lock file needs Flutter ≥ 3.38.4 and Dart ≥ 3.11; the owner builds with
  Flutter **3.47.7**.
- **JDK 21**, for example `brew install openjdk@21`. The JDK bundled with Android Studio was empty on
  the owner's Mac, and JDK 25 is too new for this Gradle (8.14, fetched by the wrapper).
- The Android SDK that Flutter uses (`flutter doctor`).
- **Both repositories, side by side.** Cart Dash depends on `charger-kit` by relative path. Both are
  private at the time of writing.

  ```sh
  git clone git@github.com:ril3y/cart-dash.git
  git clone git@github.com:ril3y/charger-kit.git
  ```

**Shell variables used below.** Every `adb` command in this guide uses these:

```sh
export ANDROID_SERIAL=192.168.1.101:9876      # example: the owner's unit; use your unit's IP:port
PKG=com.ril3y.cartdash.cart_dash
```

### Identify your unit [QF]

Once you have adb (step 1), run:

```sh
adb shell 'for p in ro.product.model ro.product.brand ro.qf.platform ro.build.version.sdk \
  ro.board.platform persist.sys.qf.mcu.version rw.zj.bt.type; do echo "$p=$(getprop $p)"; done; \
  getenforce; id'
```

The owner's unit returns `K706`, `ROCO`, `7862`, `29`, `ums512`, `QF05.V02.13.20251124.004121`,
`extra`, `Permissive`, and `uid=0(root)`.

- **No `ro.qf.platform`?** The unit isn't on the QF firmware. Cart Dash still runs on it as a
  generic Android unit. Skip the [QF] steps (Home props, Dual BT, factory codes), and expect
  volume, sound and the phone module not to be wired up.
- **`ro.qf.platform` set but the model isn't K706?** Cart Dash detects the QF platform and runs it
  as "QF head unit". Model-only facts (screen size, harness pinout) fall back to defaults. Settings
  › About shows what was detected.
- **SELinux `Enforcing` or a non-root adb shell?** Several steps below rely on the K706's permissive
  SELinux and its root adb shell: the backup, the system time zone, and volume. Expect differences.

---

## 1. Get adb on the unit [QF] ✅

The stock firmware hides Android's Developer options behind a factory code.

1. Open **Car Settings → Factory**. At the **Password** prompt, enter **`114477`**. This toggles
   `persist.sys.qf.development` and shows Android's **Developer options**. Entering it again hides
   them.
2. Go to Android **Settings → System → Developer options → USB debugging** and turn it on.
3. **Wireless adb.** The K706 firmware sets `service.adb.tcp.port=9876` in `/system/build.prop`, so
   adb listens on **port 9876** as soon as USB debugging is on **[K706]**. Find the unit's IP in
   Wi-Fi settings, then:
   ```sh
   adb connect <unit-ip>:9876
   ```
   On another QF unit, try `:5555`. As a fallback, see "No adb port" under Troubleshooting.
   Optional: `adb shell setprop persist.adb.tcp.port 9876`. The owner set it, but the firmware
   already sets the port.
4. **The adb shell is root** (`uid=0`, context `u:r:su:s0`). `ro.adb.secure=0`, so adb accepts
   connections **without authorization**: anyone on the same network gets a root shell. See
   "Security".

**Check:** `adb shell id` prints `uid=0(root)`. `adb shell getprop persist.sys.qf.usb.debug` must
print **`false`** or nothing (see trap 2).

**Two traps. Read these before you go further.**

- **Trap 1: adb switches itself off [QF].** Car Settings runs `CheckDevelopmentRunnable` on every
  key-on and every boot. It sets `adb_enabled` to 1 only if `persist.sys.qf.usb.debug=true`, and to 0
  otherwise. So USB debugging that you turned on by hand lasts only until the next key cycle or
  reboot. The fix is Cart Dash's **AdbKeeper** (step 5). Until then, expect to re-enable USB
  debugging after each key-off.
- **Trap 2: don't "fix" trap 1 with `persist.sys.qf.usb.debug=true` [QF; sysfs path K706].**
  `/system/bin/boot_init.sh` reads the same flag at boot. When it is `true`, the script puts the
  USB port into **device** mode by writing `device` to
  `/sys/devices/platform/soc/soc:aon/5fff0000.usb/musb_mode`. The hub and the controller cable then
  vanish. Factory code `77889912` does the same (and code `99887712` switches back to host). The
  owner fell into this trap once; see the change log, ~05:20–05:31. If it happens:
  ```sh
  adb shell setprop persist.sys.qf.usb.debug false
  adb shell 'echo host > /sys/devices/platform/soc/soc:aon/5fff0000.usb/musb_mode'
  ```

Undo: enter `114477` again (Developer options hidden) and turn USB debugging off.

## 2. Back up the whole unit first [QF] ✅

Recommended before changing anything, though no later step depends on it: dump every partition. The
firmware isn't available for download, so this backup is the best chance of a way back (restoring
one has never been tried; see below). You need the root adb shell from step 1. The dump includes `userdata`,
so make sure the computer has enough free space.

```sh
mkdir -p hu-backup/partitions hu-backup/info && cd hu-backup
adb shell ls /dev/block/by-name/ | tr -d '\r' > info/by-name.txt
for p in $(cat info/by-name.txt); do
  echo "$p"; adb exec-out "dd if=/dev/block/by-name/$p bs=4M 2>/dev/null | gzip -1" > "partitions/$p.img.gz"
done
for b in mmcblk0boot0 mmcblk0boot1; do
  adb exec-out "dd if=/dev/block/$b bs=4M 2>/dev/null | gzip -1" > "partitions/$b.img.gz"
done
adb shell 'cd /dev/block/by-name && for p in *; do echo "$(sha256sum < $p | cut -d" " -f1)  $p"; done' \
  > SHA256SUMS.device
adb shell getprop > info/getprop.txt
adb shell cat /system/build.prop > info/system-build.prop
adb shell cat /vendor/build.prop > info/vendor-build.prop
adb shell cat /proc/partitions > info/partitions.txt
adb shell pm list packages -f > info/packages.txt
```

**Check:** for each partition, `gunzip -c partitions/<name>.img.gz | shasum -a 256` matches its line
in `SHA256SUMS.device`.

**Restore one partition:**
`gunzip -c <name>.img.gz | adb shell "dd of=/dev/block/by-name/<name>"`.

⚠️ No restore has been tried. Writing a partition that is mounted while the system runs (`super`,
`userdata`) is unsafe.

The owner's backup is on the owner's home server (`headunit-k706-dump/`, see [`k706.md`](k706.md)
"Backup").

## 3. Make the cart profile yours [cart] ✅ (owner's values)

The cart profile, [`apps/cart_dash/assets/cart/cart_profile.json`](../../apps/cart_dash/assets/cart/cart_profile.json),
is built into the APK, so edit it **before you build**. Every block has a `_doc` that explains it.

| Block | What to set | The owner's (example) |
|---|---|---|
| `name`, `wordmark`, `defaultColor` | Shown on Home and in About; the body colour can also be changed in Settings | "White 6-seater (2023)", `BINTELLI`, white |
| `layout.infoSide` | Which side the driver info sits on: the cart stage on Home, the compact cluster beside a full-width app, and gear and telltales in the top bar. `left` or `right`, so it ends up on the driver's side of the screen. **Settings › Theme & display overrides it** | `right` |
| `stage`, `side` | The cart artwork. The stand-in render works for any cart | stand-in |
| `limits` | `maxDrawKw`, `maxRegenKw` (gauge scales); `invertPackCurrent` if charge and discharge read backwards | 10, 5, false |
| `battery` | Range estimate: `nominalV`, `ratedAh` (20 h rate), `usableFraction` (the depth of discharge counted as 100 → 0 % on the dash), `defaultWhPerMile` (used until 1 mile has been learned) | 48, 220, 0.5, 150 |
| `map` | XYZ tile URL and attribution. `tile.openstreetmap.org` is only for light use. A fleet needs its own provider | OSM |
| `controller` | Your controller's `table`, `firmware`, `configId` and `swId`, **as Controller › Info shows them** (fill in after step 12) | TFW-P0301, 3.1, 149, 4 |
| `inputs` | Which controller variable carries each input on **this** cart, from the wizard (step 12). The block is used only while the connected controller matches `controller`. Otherwise Cart Dash uses the EXCAR vendor default (unverified) and says so in Controller › Info | park brake `DISignal` bit 14 active-low; gear `FwdDI`/`RevDI`; throttle `ThrottleDI`; no brake-pedal switch |

For a first build, set `name`, `layout.infoSide` and `battery`, and leave `controller`/`inputs` as
they are. Rebuild after step 12.

## 4. Build and install Cart Dash ✅

Build from `cart-dash/apps/cart_dash`:

```sh
export JAVA_HOME=/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home
flutter build apk --release --target-platform android-arm64 --no-tree-shake-icons
adb install -r build/app/outputs/flutter-apk/app-release.apk
adb shell sync
adb shell am start -n $PKG/.MainActivity
```

On Linux, or with another JDK install, point `JAVA_HOME` at any JDK 21 (on macOS:
`$(/usr/libexec/java_home -v 21)`).

- **targetSdk 28 on purpose.** The app targets SDK 28 so it can manage Wi-Fi itself on Android 10.
  Android's release lint calls that an error (`ExpiredTargetSdkVersion`), so the build disables that
  one check; every other release lint check still runs.
- **Signing.** Without a release key configured, the release build is signed with the machine's
  **debug key** (`~/.android/debug.keystore`). Keep building on the same machine, or copy that
  keystore. A build signed with a different key can't `install -r` over the old one. CI's APKs are
  signed with the Cart Dash release key instead; moving a unit to it once: [`../ci.md`](../ci.md).
- **Never uninstall.** Always update with `adb install -r`. Uninstalling (or `pm clear`) throws away
  three things:
  - the adb-only grants (step 5);
  - the app's data: charge and trip history, pack checkpoints in `cart_log2.db` (older builds use `cart_log.db`), the chosen charger, the Home layout,
    and settings;
  - Cart Dash as Home (step 7): the stock fallback launcher takes over, and step 7 must be redone.
- **Play Protect** blocks the first install ("Unsafe app blocked … built for an older version of
  Android"). On the unit, tap *More details → Install anyway*, or turn off *Verify apps over USB*
  in Developer options.
- **First launch.** Grant **location** when asked; GPS and the Bluetooth LE scan need it. On a QF
  unit Cart Dash defaults to **live** hardware (controller over USB, charger over BLE). Simulation
  is for the Mac build.

**Check:**

```sh
adb shell dumpsys package $PKG | grep -E "versionName|targetSdk|lastUpdateTime"
```

This prints `targetSdk=28` and a `lastUpdateTime` of just now. Settings › About shows the detected
head unit, for example "ROCO K706" and QF platform 7862.

Undo: `adb shell pm uninstall $PKG`. First undo step 7, or the unit has no home screen.

### Every later update: the restart rule

`adb install -r` kills Cart Dash. Whatever vendor screen was left in the back stack (for example the
vendor Sound app, opened for a test) then comes to the front. The owner saw the vendor EQ "just
appear". After every install:

```sh
adb install -r build/app/outputs/flutter-apk/app-release.apk
adb shell am start -n $PKG/.MainActivity
adb shell am stack list | grep taskId
```

Only Cart Dash, and possibly SystemUI's `RecentsActivity`, should be listed. If a vendor task
(`com.qf.*`) is listed, remove its stack: `adb shell am stack remove <stack id>`. Remove a vendor
task the same way after you open a vendor screen for a test.

## 5. Grant the permissions Cart Dash needs [QF] ✅

Most permissions come with the install. These need an action:

| Permission | Why | How | Without it |
|---|---|---|---|
| `ACCESS_FINE_LOCATION` (runtime) | GPS (Map, Trips, Weather, Tides, sun and moon) and the BLE charger scan | Tap **Allow** at first launch, or `adb shell pm grant $PKG android.permission.ACCESS_FINE_LOCATION` | No position, no charger |
| `WRITE_SECURE_SETTINGS` (adb only) | **AdbKeeper** writes `adb_enabled` back to 1 (the fix for trap 1) | `adb shell pm grant $PKG android.permission.WRITE_SECURE_SETTINGS` | adb dies at every key-on |
| `READ_LOGS` (adb only) | Settings › Bluetooth / Add phone show the pairing code that the vendor module logs | `adb shell pm grant $PKG android.permission.READ_LOGS` | The page shows the PIN only |
| USB device permission | The controller cable | Granted by the app's USB-attach filter when the cable is plugged in. If Android asks, allow it and tick "use by default" | No controller data |

The other permissions are normal ones and need nothing: Internet, Wi-Fi state/change, Bluetooth,
boot completed, and `EXPAND_STATUS_BAR` (Control Center).

**AdbKeeper.** With `WRITE_SECURE_SETTINGS` granted, Cart Dash switches adb back on whenever it sees
`adb_enabled` drop to 0: at boot, when the app starts, and on key-on (`com.qf.action.ACC_ON`). It is
on by default, under **Settings › Data sources › Keep adb on**. Keep `persist.sys.qf.usb.debug=false`
(trap 2).

**Check:**

```sh
adb shell dumpsys package $PKG | grep "granted=true"
```

The output lists FINE/COARSE location, WRITE_SECURE_SETTINGS and READ_LOGS. To test AdbKeeper:

```sh
adb shell settings put global adb_enabled 0
```

adb comes back within a second or two and wireless adb reconnects (verified 2026-10-26). Settings ›
Data sources shows "adb is on · wireless port 9876".

Undo: turn off Keep adb on, or `adb shell pm revoke $PKG android.permission.<NAME>`. `adb install -r`
keeps the grants; an uninstall drops them.

## 6. GPS check [QF] ✅

There's nothing to set up. Just check that GPS works.

- The unit's own GPS (`gps` provider). The **first fix after a cold start can take a long time**:
  63 minutes on the owner's unit, partly indoors. Park outdoors with a clear sky and leave it on.
  After that: 9–11 satellites, ±4 m.
- The Unisoc location service sometimes drops an app's GPS request about 1 s after it was made,
  mostly around the kill/start cycle of an install. Cart Dash's `LocationChannel` makes the request
  again after 10 s without a fix and on every resume **[QF]**.

**Check:** the Map shows the cart. Also:

```sh
adb shell dumpsys location | grep "cart_dash: gps"
```

This prints `Currently active`. `adb shell settings get secure location_mode` must print `3`.

## 7. Make Cart Dash the home screen [QF] ✅

The vendor home key ignores Android's HOME role. It launches whatever package
`persist.sys.qf.launcher` names. Cart Dash declares itself a HOME app and runs full-screen
(immersive), so the vendor status bar disappears.

Do this only after step 5 works. With most stock launchers disabled, recovery from a broken Cart
Dash is over adb.

**First, make sure a stock launcher is there as a fallback.** Never disable all of them. With every
stock launcher disabled, the only other HOME activity is Android's `FallbackHome`, which shows
"Android is starting…" for ever: the owner's unit stuck there at boot on 2026-11-23, with Cart Dash
disabled. Details: [`k706.md`](k706.md), "Home button / launcher takeover". If you followed an
older version of this guide that disabled all 11, this step re-enables one.

```sh
# 1. Enable the fallback and check Android lists it as a HOME activity
adb shell pm enable com.android.launcher.city
adb shell cmd package query-activities --brief -a android.intent.action.MAIN -c android.intent.category.HOME
```

The list must include `com.android.launcher.city/com.android.launcher3.Launcher`. **If it doesn't,
stop here** and keep every stock launcher enabled: every command below uses city as the fallback.
Never disable Cart Dash without first checking that the fallback is still listed.

**Then choose Cart Dash in the vendor's launcher picker.** This is the choice the firmware keeps: it
sets `persist.sys.qf.launcher` (which the vendor Home key opens) and the config-service item
`launcher_default_app` (in `/great/protect_dir/car.config`). Cart Dash opens the picker for you:
**Settings › Data sources › Use Cart Dash as the home screen** (it starts
`com.qf.carsettings/.activity.FactoryLauncherSelectActivity`). The tile only shows while Android's
Home does not already resolve to Cart Dash, so do this before step 3 below. Without the picker, the
same props by hand switch the Home key at once, but don't update `launcher_default_app`, and whether
they survive a reboot alone was never tested:

```sh
# 2. Only if the picker isn't available: the vendor Home key, by hand
adb shell setprop persist.sys.new_set_launcher 1
adb shell setprop persist.sys.qf.launcher $PKG
```

**Then pin Android's own Home and disable the other stock launchers.**

```sh
# 3. Android's HOME intent (used at boot) opens Cart Dash with no chooser
adb shell cmd package set-home-activity $PKG/.MainActivity
# 4. Disable the stock launcher themes except the fallback (10 of the 11 on the K706)
adb shell 'for p in $(pm list packages com.android.launcher. | cut -d: -f2); do
  [ "$p" = com.android.launcher.city ] || pm disable-user --user 0 $p; done'
```

The 11 stock launchers on the K706 are city, gradient.black, simple.blue, morning.light,
water.droplets, swood.grain, black.blue, blue.light, star.blue, undercurrent and fantasy.purple, all
`com.android.launcher.*`. `com.sprd.powersavemodelauncher` is disabled by the firmware itself; leave
it alone.

**Check.** There are two separate Homes, so check both:

- **The vendor Home key** opens whatever `persist.sys.qf.launcher` names. Press it: Cart Dash
  opens, and `adb shell getprop persist.sys.qf.launcher` prints the Cart Dash package.
- **Android's HOME intent:**
  `adb shell cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME`
  names the Cart Dash `MainActivity`. If it names `android/com.android.internal.app.ResolverActivity`,
  Android has no preferred Home and would show a chooser: run step 3 again.
- **The fallback:** `adb shell pm list packages -d | grep -c com.android.launcher.` prints `10`, and
  `adb shell pm list packages -e com.android.launcher.` lists the one you kept.
- After your first reboot, note what the screen shows straight after boot and whether the Home key
  opens Cart Dash.

**Observed on the owner's unit (read-only, 2026-12-15).** `persist.sys.qf.launcher` and
`launcher_default_app` (`current=`) both name Cart Dash; city is enabled and the other 10 disabled.
Android's HOME intent resolves to the chooser: the `set-home-activity` pin set on 2026-11-23 is gone,
and when or why it went is not known. What the screen showed straight after the unit's last boot was
not recorded.

Undo:

1. Re-enable the stock launchers:
   ```sh
   adb shell 'for p in $(pm list packages -d com.android.launcher. | cut -d: -f2); do pm enable $p; done'
   ```
2. In the vendor's launcher picker (Car Settings → launcher select), choose City (`com.android.launcher.city`). That
   resets `launcher_default_app` and `persist.sys.qf.launcher`; `setprop` or `set-home-activity`
   alone does not change `launcher_default_app`.
3. Point Android's Home back: `adb shell cmd package set-home-activity com.android.launcher.city/com.android.launcher3.Launcher`.

### Keep Android's status bar and shade off the screen ✅ (owner's unit, 2026-10-27) [K706 values]

Immersive mode doesn't stop a swipe from the top edge: it slides the vendor's SystemUI status bar
over Cart Dash, and a second pull opens its white notification shade. WindowManager decides this,
not the app.

- Any touch that starts within the status bar's height of the top edge and moves down counts. That
  height is **72 px** on the K706 (`sys.status_bar_height`), more than Cart Dash's 56 px top bar.
- So pulling Cart Dash's own Control Center down from its top bar also slides the system bar in.

No QF switch hides the bar. SystemUI, Car Settings and the QF framework only have navigation-bar
props (`persist.sys.qf.hide.navibar`, `persist.sys.qf.show.navibar`, `persist.sys.float_navi_bar`),
and this unit has no navigation bar.

What works on this Android 10 build is a **negative top overscan**:

- The status bar is laid out inside the overscan area. With a top overscan of −72, it sits above the
  glass, and the swipe slides it in off screen.
- Cart Dash keeps the whole glass, because its window asks for the overscan area
  (`FLAG_LAYOUT_IN_OVERSCAN`).

1. **Try it by hand first.** WindowManager saves the setting in
   `/data/system/display_settings.xml`, so it survives a reboot; nothing on `/system` changes.
   ```sh
   adb shell wm overscan 0,-72,0,0      # 72 = your unit's sys.status_bar_height
   ```
   Check:
   - Cart Dash still fills the screen exactly: the top bar is at the top and nothing is cut off.
   - A swipe down from the top edge shows nothing.
   - A pull on Cart Dash's top bar opens only the Control Center.
   - `adb shell cmd statusbar expand-notifications` still opens the shade, but no touch reaches it.
2. If it looks right, turn on **Settings › Theme & display › Hide Android's status bar**. Cart Dash
   then sets the same overscan itself at every start, through the `WRITE_SECURE_SETTINGS` grant from
   step 5. Turning the switch off puts it back.

**Side effect:** other apps lose their top 72 px, because their top edge is above the glass. That
includes the vendor's Car Settings, Bluetooth and the reverse camera (QF_BackCar), if they're ever
opened.

**Undo:** turn the switch off, or run `adb shell wm overscan reset`. If Cart Dash is ever uninstalled
while the switch is on, run `wm overscan reset` by hand.

**Shade only, until the next reboot:**
`adb shell cmd statusbar send-disable-flag statusbar-expansion` stops the shade from opening, but the
bar still slides in. Undo: `adb shell cmd statusbar send-disable-flag` with no flags.

**Ruled out:**

- `settings put global policy_control immersive.full=*`: the swipe still reveals the bar.
- `settings put secure user_setup_complete 0`: it stops the swipe, but also the Home key and the
  media keys.
- A resource overlay or init script on `/system` or `/product`: dm-verity is enforcing, so the unit
  would fail to boot.
- Disabling SystemUI: it also runs the volume OSD, the USB and permission dialogs, and the QF
  broadcasts.

On the owner's unit it was applied by hand on 2026-10-27 at about 08:34 EDT, after the owner reported
the vendor bar and shade still appearing. Verified afterwards:
- `/data/system/display_settings.xml` holds `overscanTop="-72"`;
- the StatusBar window's frame is `[0,-72][1280,0]`, entirely above the glass;
- a swipe from y = 2 opened only Cart Dash's Control Center.

The app switch was left off; the saved overscan survives reboots without it.

## 8. Bluetooth: Dual BT, then turn on the internal radio [QF; module K706] ✅

Out of the box, the phone runs on an **external** Bluetooth module (SuDing, Realtek RTL8761) through
the vendor's `gocsdk` stack. Android's own Bluetooth stack never starts its core
(`message loop is null for thread bt_main_thread`), so no app can scan BLE and the Lester charger
can't be reached.

1. Enable **Dual BT** and reboot. Either enter factory code **`20231006`** in Car Settings →
   Factory, or:
   ```sh
   adb shell setprop persist.sys.double_bt true
   adb reboot
   ```
   Wait for the unit to come back. Thanks to AdbKeeper, `adb connect` works again about a minute
   after boot.
2. After the reboot, Android's Bluetooth is a **separate internal radio** that starts **off**. Turn
   it on, either in Android Settings → Bluetooth or with:
   ```sh
   adb shell svc bluetooth enable
   ```
   It comes up with its own address and name (the owner's: `K706`) and all profiles, including GATT.
3. The phone stays on the vendor module (calls, music), unaffected.

**Check:**

- `adb shell getprop persist.sys.double_bt` prints `true`.
- `adb shell dumpsys bluetooth_manager | grep -E "enabled|state:"` prints `enabled: true` and
  `state: ON`.
- `adb shell getprop rw.zj.bt.type` prints `extra` (the phone is still on the module).

Undo: `setprop persist.sys.double_bt false` (or code `20231007`), then reboot.

## 9. Time zone [QF] ✅ (owner's unit: `persist.sys.timezone` read `America/New_York` on 2026-12-15)

The zone ships as `Asia/Shanghai`. Android never updates it itself: there's no SIM and no NITZ,
even though "automatic time zone" is on.

- **Automatic (the default).** With **Settings › Time & date › Automatic (GPS)** on, Cart Dash
  takes the zone from the weather report for the cart's live GPS position and, when it differs
  from the system zone, tries once per zone per run to write it. A success posts a "Time zone set
  to …" notice. A simulated or saved position never changes it. Android and the
  vendor status bar follow after the next reboot; the dash follows at once.
- **By hand.** In the same page, pick your zone, then tap **"Set system zone to …"**. Picking a
  zone by hand turns Automatic off.
- The button writes `persist.sys.timezone`. That works only because SELinux is permissive **[K706]**.
- The same over adb:
  ```sh
  adb shell setprop persist.sys.timezone America/New_York   # example zone
  ```
  then reboot.

**Check:** `adb shell getprop persist.sys.timezone`. After a reboot, `adb shell date` shows local
time.

Undo: first stop Cart Dash from writing it back: pick a zone by hand in **Settings › Time & date**
(that turns Automatic off). Then `adb shell setprop persist.sys.timezone Asia/Shanghai`, and reboot.

## 10. Wi-Fi [QF] ✅

Cart Dash has its own Wi-Fi page (**Settings › Wi-Fi**) for scan, join, forget and on/off. Join your
home network, and your phone's hotspot if you use one.

- **iPhone hotspot.** iPhones advertise WPA2/WPA3 "transition" security
  (`[RSN-PSK+SAE-CCMP]`). Cart Dash joins such networks as WPA2, which every head unit supports, and
  uses WPA3 (SAE, with PMF) only for WPA3-only networks. Builds older than the ~07:02 (unit
  clock) change-log entry couldn't join an iPhone hotspot.
- Keep the iPhone's Personal Hotspot screen open while the unit looks for it. A closed screen
  usually stops the iPhone from advertising.
- An iPhone hotspot looks **unmetered** to Android.
- Android on this unit doesn't switch from the hotspot back to home Wi-Fi by itself. See
  [`../specs/wifi-preferred-networks.md`](../specs/wifi-preferred-networks.md).

**Check:** Settings shows the network name next to Wi-Fi. `adb shell ping -c1 api.weather.gov`
works.

Undo: forget the network in Settings › Wi-Fi.

## 11. Pick the charger [QF for BLE; Lester] ✅

Cart Dash never picks a charger by itself, because a neighbour's may be the strongest.

1. Open **Charging**, then tap the link row (**Connection**). The same page is in Settings ›
   Bluetooth › Charger.
2. Tap **Scan**. The Lester chargers in range are listed.
3. Pick yours. It is marked **Chosen** and kept until **Forget**.

**Check:**

- The Charging link row shows the green plug.
- With the charger on AC, Charging shows charger output volts and amps, AC line volts and
  amp-hours. The owner's scan saw about 30 BLE devices.

**Notes:**

- **Release to phone** drops the link so the charger's phone app can connect.
- **Start/Stop.** Charger commands are only Start and Stop; the charger decides Equalize itself.
  They need a 1.5 s hold and a one-time notice, and are refused while the cart moves.
- If the status says "Bluetooth is off" or "Turn on Location", redo step 8 or step 5.

Undo: **Forget charger**.

## 12. Controller and the input-mapping wizard [EXCAR; cart] ✅

1. Plug the FTDI cable into the hub on the head unit. The K706 kernel has no FTDI driver
   (`CONFIG_USB_SERIAL_FTDI_SIO` is off), so Cart Dash drives the cable from userspace through
   Android's USB host API (38400 8N1, DTR on). It is **strictly read-only**: only whitelisted read
   frames are ever sent.
2. **Settings › Data sources › Controller** must be **Live**, the default on a QF unit.
3. **Controller › Live** shows about 188 live readings. **Controller › Info** shows the controller's
   table, firmware, configuration ID and SWID. Copy those four into the profile's `controller`
   block (step 3).
4. **Controller › Changes → Input mapping** runs the wizard:
   - first a 10-second baseline: leave the cart alone;
   - then guided steps: reverse, neutral, forward, brake, park brake, throttle and key.

   For each step it reports which register moved. **Export** saves the report to the unit's
   external app storage (`/sdcard/Android/data/<package>/files/`) and also copies it to the
   clipboard and logcat.
5. Put the results into the profile's `inputs` block. See the `_doc` there and
   [`../controller/input-maps.md`](../controller/input-maps.md). Rebuild and install (step 4, with
   the restart rule).

   The wizard doesn't write the profile itself yet 🔜.

The owner's results (example) **[cart]**:

- The park brake is `DISignal` bit 14, active-low. The controller's own hand-brake input doesn't
  follow the lever.
- The foot pedal isn't sensed.
- Gear is `FwdDI`/`RevDI`.

See [`../controller/input-mapping-2026-10-26.md`](../controller/input-mapping-2026-10-26.md).

**Check:**

```sh
adb shell 'cat /sys/bus/usb/devices/*/product'
```

The list includes `CC-CBL-EXCSE` and `USB 2.0 Hub`. Also:

- `adb shell cat /sys/devices/platform/soc/soc:aon/5fff0000.usb/musb_mode` prints `host`.
- The gear and park brake in the top bar follow the lever and the selector.

## 13. Phone over Bluetooth and Media [QF; module K706] ✅

Pair the phone with the **vendor module**, not with Android's internal radio.

1. Open **Settings › Bluetooth** in Cart Dash. It shows the module's name (the owner's, example:
   `CAR1786`), the PIN and the connected phone. **Add phone** walks through pairing.
2. On the phone, pair with that name. If the phone asks for a PIN, it's the legacy **0000**. With
   `READ_LOGS` granted (step 5), Add phone also shows a numeric code if the module reports one.
3. Renaming, changing the PIN, disconnecting and forgetting stay in the vendor Bluetooth app. Cart
   Dash shows them as "coming soon".

**Check:**

- `adb shell getprop sys.qf.bt.is.connect` prints `true`.
- Media names the phone and shows the current song.
- Play/pause and next/previous work.

**Album art** is off by default. Settings › Media › "Look up album art online" sends the title and
artist to the iTunes Search API, only on an unmetered network. The owner turned it on.

## 14. Sound [QF; DSP type K706] ✅

**Sound** (in Apps, or the Sound button in Media) has presets, a 10-band EQ mapped onto the unit's
16 bands, a balance/fader pad and loudness.

- It sends the same MCU frames as the vendor Sound app (`mcu_service` `RPC_SetEQData`, commands
  0x80 and 0x81). The changes are audible on the phone's music too.
- The vendor Sound app replays its own saved settings when its process starts (at boot). Cart Dash
  therefore re-applies its settings when it starts, again about 20 s and 60 s later, and on
  **Re-apply**.

**Volume** is the unit's own: the slider on the rail, and the hardware keys. The vendor's volume bar
still shows for key presses.

**Check:** a preset change is audible. To watch the frames:

```sh
adb shell logcat -b all | grep RPC_SetEQData
```

**[cart]** On the owner's cart, the balance L/R is swapped by the cart's speaker wiring, and one
channel is silent. See [`../carts/owner-cart.md`](../carts/owner-cart.md).

## 15. Weather, tides and the sky ✅

Nothing to set up. These need a GPS fix (or the last fix the unit saved) and Internet:

- **Weather**: NWS forecast and alerts in the US, Open-Meteo elsewhere.
- **Tides**: the nearest NOAA station to the GPS position. Predictions are cached on the unit for
  offline use.
- **Sun and moon**, and the day/night theme: computed offline from the position and the time.

Specs: [weather](../specs/2026-10-26-weather-app.md), [tides](../specs/2026-10-26-tides-app.md),
[location and ambient](../specs/2026-10-26-location-and-ambient-design.md).

**Check:** Weather shows your area. Tides names a nearby station. The Sun and moon widget shows
today's times.

## 16. Final check

- [ ] Key off, wait a minute, key on:
  - Cart Dash is on screen;
  - `adb connect $ANDROID_SERIAL` works (AdbKeeper);
  - Controller › Live updates;
  - the charger reconnects.
- [ ] The Home key opens Cart Dash.
- [ ] `getprop persist.sys.qf.usb.debug` = `false`, and `musb_mode` = `host`.
- [ ] Map shows the cart. Weather and Tides are filled in.
- [ ] Phone music plays, and Media shows the song.
- [ ] The time zone is yours (after a reboot).

---

## Known limits

- **Sleep and wake need hardware.** The unit sleeps on its **ACC** wire.
  - About 21 s after key-off, the firmware broadcasts `READY_GO_SLEEP`. About 3 s later it
    force-stops apps that aren't whitelisted.
  - Wi-Fi, Bluetooth, location and the **USB host port** go down.
  - Software can't keep it awake or wake it.
  - Cart Dash isn't on the sleep whitelist yet (`/great/sleep/sleep_whitelist` doesn't exist on the
    owner's unit), so it is killed at sleep. ⚠️ No sleep cycle has been observed yet, so it isn't
    known how Cart Dash comes back at wake.
  - Logging a charge with the key off needs ACC held on while charging (a relay, "key OR charging").

  See [`k706.md`](k706.md) "Sleep and wake" and
  [`../specs/2026-10-26-wake-and-cart-key.md`](../specs/2026-10-26-wake-and-cart-key.md).
- **No seek in phone music.** The vendor module and daemon have no seek or fast-forward command, so
  the progress bar is read-only ("Seek on the phone").
- **EQ scope.**
  - The K706 is DSP type 0: no AKM DSP. Only the generic MCU path applies: 16 bands in about 2 dB
    steps, balance/fader and loudness.
  - Which MCU frequencies the bands really are is unknown.
  - The vendor's bass, surround, delay and filter tabs aren't in Cart Dash.
  - The MCU doesn't report EQ state, so Cart Dash can't see changes made in the vendor Sound app.
- **Phone Bluetooth.** Rename, PIN change, disconnect and forget aren't reachable from an outside
  app. Pairing goes through the phone.
- **Control Center vs the system shade.** Without the overscan in step 7, an edge swipe slides in
  Android's status bar and can open its notification shade (the collapse on focus loss doesn't
  trigger). With the overscan, which is on the owner's unit, only Cart Dash's Control Center opens.
- **Headlights.** `sys.qf.vehicle.headlight_state` reads `false` with the lights on. The ILL wire
  (G4) isn't connected on the owner's harness **[cart]**.
- **Time zone.** Android follows a new zone only after a reboot.
- **Play Protect** warns on every fresh install (targetSdk 28).

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| adb drops at every key-on | Trap 1; `WRITE_SECURE_SETTINGS` not granted, or Keep adb on is off | Step 5. Turn USB debugging on by hand once to get back in |
| Hub and controller cable gone; `musb_mode` = `device` | Trap 2: `persist.sys.qf.usb.debug=true`, or factory code `77889912` | `setprop persist.sys.qf.usb.debug false`; `echo host > …/5fff0000.usb/musb_mode` (step 1) |
| No adb port (not 9876 or 5555) | Another QF build | ⚠️ Untested here: factory code `77889912` puts the port in USB device mode with adb on. Connect a USB cable, run `adb tcpip 5555`, then **immediately** enter `99887712` and `setprop persist.sys.qf.usb.debug false` (trap 2) |
| "Unsafe app blocked" | Play Protect vs targetSdk 28 | *More details → Install anyway*, or turn off Verify apps over USB |
| `INSTALL_FAILED_UPDATE_INCOMPATIBLE` | Built with a different debug key | Build with the original `~/.android/debug.keystore`. Uninstalling loses data and grants (step 4) |
| A vendor screen (EQ, Car Settings) appears after an install | The back stack | The restart rule (step 4) |
| Home key does nothing or opens the wrong app | `persist.sys.qf.launcher` was reset, or Cart Dash was uninstalled | Choose Cart Dash again in the vendor launcher picker (step 7): Cart Dash's Settings › Data sources tile, or Car Settings → launcher select when that tile is hidden. If Cart Dash is gone: install it, or undo step 7 |
| Stuck on "Device is starting" after a reboot, adb refused | Cart Dash's APK directory is missing (an install lost to a power cut: /data is f2fs and writes lag). Home resolves only to Settings' FallbackHome, and nothing turns adb back on | Get adb back by hand (step 1, `114477`; avoid `77889912`, trap 2). Check `adb shell pm path com.ril3y.cartdash.cart_dash`: empty means missing. Reinstall with `adb push` + `pm install -r`, then `adb shell sync`. Data survives. **Prevent it:** `adb shell sync` after every install, and don't cut power for a minute after an update |
| Plugging in USB asks "open with Torque?" (or a TPMS or camera app) | Preloaded apps also claim USB serial devices | Torque is disabled on the owner's unit (change log, 2026-10-30). Otherwise pick Cart Dash and tick Always |
| `adb install` hangs | Play Protect verification stalls | `adb push app.apk /data/local/tmp/` then `adb shell pm install -r /data/local/tmp/app.apk` |
| Charger: "Bluetooth is off" | Internal radio off (it starts off after Dual BT) | `adb shell svc bluetooth enable` (step 8) |
| Charger: no Lester in the scan | Dual BT off, location off, the charger has no AC, or the phone app holds the link | Steps 8 and 5; close the charger's phone app |
| No GPS position | Cold start, or the request was dropped | Outdoors, wait (up to about an hour on the first fix). Check `dumpsys location` (step 6) |
| Controller › Live empty | No USB permission, the hub isn't powered, or device mode | Unplug and replug the cable and allow; check `musb_mode` and the USB list (step 12) |
| Can't join an iPhone hotspot | Old build, or the hotspot isn't advertising | Update Cart Dash; keep the Personal Hotspot screen open (step 10) |
| Sound changes revert after a reboot | The vendor Sound app's boot replay | Cart Dash re-applies within about 60 s, or tap Re-apply (step 14) |
| Add phone shows only the PIN | `READ_LOGS` not granted | Step 5 |
| Android's status bar or the white shade slides over Cart Dash | The system swipe zone (72 px) is taller than Cart Dash's top bar | The optional overscan in step 7 |
| Vendor apps have their top cut off | The status-bar overscan is on | Expected side effect. `adb shell wm overscan reset` while you use them |
| Clock shows the wrong zone | Zone still `Asia/Shanghai`, or no reboot since the change | Step 9 |

## Undo everything

In reverse order. Each step has its own undo above.

```sh
# 9 Time zone (with Cart Dash's Automatic (GPS) zone off first; see step 9)
adb shell setprop persist.sys.timezone Asia/Shanghai
# 7 (optional part) Status-bar overscan: turn "Hide Android's status bar" off first, or:
adb shell wm overscan reset
# 8 Bluetooth: internal radio off, Dual BT off (or factory code 20231007)
adb shell svc bluetooth disable
adb shell setprop persist.sys.double_bt false
# 7 Home: re-enable the stock launchers
adb shell 'for p in $(pm list packages -d com.android.launcher. | cut -d: -f2); do pm enable $p; done'
```

**Before going on, give Home back to a stock launcher**, while Cart Dash is still installed:

1. On the unit, in Car Settings → launcher select (the vendor picker), choose City (`com.android.launcher.city`). That
   alone resets `launcher_default_app` and `persist.sys.qf.launcher`.
2. Point Android's Home at it:
   `adb shell cmd package set-home-activity com.android.launcher.city/com.android.launcher3.Launcher`
3. Verify both: the Home key opens the stock launcher, `adb shell getprop persist.sys.qf.launcher`
   prints it, and `adb shell cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME`
   names it.

Only then remove Cart Dash:

```sh
# 5 Grants
adb shell pm revoke $PKG android.permission.WRITE_SECURE_SETTINGS
adb shell pm revoke $PKG android.permission.READ_LOGS
# 4 Cart Dash itself (loses its data; do this last)
adb shell pm uninstall $PKG
# Optional: the persisted adb port, then reboot
adb shell setprop persist.adb.tcp.port ""
adb reboot
```

After the reboot, check the Home key still opens the stock launcher. Then turn off USB debugging and enter `114477`
to hide Developer options (step 1). Debugging leftovers on the owner's unit are in
`/data/local/tmp`: `propwatch.sh`, `gpswatch.sh`, `a`, `b`, `pw_prev` and `pw_cur`. Remove them with
`rm`, but **not** `libzbt-main*.so`, which belong to the firmware. A full restore is the partition
backup from step 2.

## Security

- adb accepts unauthenticated connections and gives root (`ro.adb.secure=0`, su context). AdbKeeper
  keeps it on. On a shared or public network, turn off Keep adb on and USB debugging when you aren't
  developing.
- SELinux is permissive. The vendor MCU binder (`mcu_service`) and the EQ service check no
  permissions, so any installed app can change volume or EQ, or send raw CAN frames.
- Factory codes `225588`, `22558800` and `22558899` reset the unit (`22558800` wipes it). Don't
  enter them.

## Still to do 🔜

- Put Cart Dash on the vendor's **sleep whitelist** so it isn't killed when the cart sleeps
  (`/great/sleep/sleep_whitelist`, one package per line, or Car Settings → Factory → Sleep White
  List). Handle the ACC on/off broadcasts.
- **Stay on while charging,** to record charge curves.
  - Check whether **G2 B+** is constant (meter, key off).
  - Then feed B+/ACC from a supply that's live while charging, and hold **G3 ACC** on while the
    charger has AC (for example a relay-box channel).
  - Pinout in [`k706.md`](k706.md) and [`k706-harness.json`](k706-harness.json).
- Headlights: wire the head unit's ILL input (`sys.qf.vehicle.headlight_state`), or use the relay
  box.
- The input wizard writes the cart profile itself.
- Custom boot animation at `/great/bootanimation.zip`.
- Lock down adb (see Security).

## Checked against the unit (read-only, 2026-10-27)

| Item | Seen | Matches the steps |
|---|---|---|
| Identity | `K706` / `ROCO` / `mid`, `ro.qf.platform=7862`, SDK 29, `QF001`, MCU `QF05.V02.13.20251124.004121`, SELinux Permissive | yes |
| adb | `persist.sys.qf.development=true`, `adb_enabled=1`, `persist.sys.qf.usb.debug=false`, `service.adb.tcp.port=9876` (from `/system/build.prop`) and `persist.adb.tcp.port=9876` | yes (step 1 now says the port is a firmware default) |
| `boot_init.sh` | `persist.sys.qf.usb.debug=true` → `device`, else `host`, into `…/5fff0000.usb/musb_mode` | yes (trap 2) |
| USB | `musb_mode=host`; `CC-CBL-EXCSE` (0403) and `USB 2.0 Hub` attached | yes |
| Cart Dash | targetSdk 28, last updated 2026-10-27 10:18 (unit clock); granted fine/coarse/background location, WRITE_SECURE_SETTINGS, READ_LOGS, EXPAND_STATUS_BAR | yes |
| Home | `persist.sys.new_set_launcher=1`, `persist.sys.qf.launcher` = Cart Dash, HOME resolves to Cart Dash (`isDefault=true`); 11 `com.android.launcher.*` disabled by shell; `com.sprd.powersavemodelauncher` disabled by the firmware; config item `launcher_default_app` still `com.android.launcher.city` | yes; reboot behaviour open (step 7) |
| Bluetooth | `persist.sys.double_bt=true`; internal radio enabled, state ON, name `K706`; `rw.zj.bt.type=extra` | yes |
| Time zone | `persist.sys.timezone=Asia/Shanghai` | step 9 is still to do |
| GPS | Cart Dash `gps` request "Currently active"; `location_mode=3` | yes |
| Sleep | `persist.sys.qf.sleep_time=4` (7 days); `/great/sleep` absent | as described (not whitelisted) |
| Back stack | only Cart Dash + SystemUI Recents | yes |
| `/data/local/tmp` | `propwatch.sh`, `a`, `b`, `pw_prev`, `pw_cur` (logged) **and `gpswatch.sh` (06:25, not logged at the time)** | added to the change log below |

---

## Change log for the owner's unit

Every change made to the owner's unit, in order. "Undo" restores the previous state. This is the
historical record. Rows aren't rewritten; corrections are added as new rows or noted below.

- **Times** are mostly the **unit's clock** (zone `Asia/Shanghai`, 12 h ahead of the owner's EDT).
  The unit date is therefore 2026-10-27 for most rows. "next morning" is the owner's wording.
- **Where each change lives in the steps:**

| Change log rows | In the steps |
|---|---|
| Wireless adb on 9876, developer options; USB debugging re-enabled; adb port persisted | Step 1 (the port is a firmware default; persisting it is optional) |
| Installed Cart Dash, and every later "Cart Dash build … adb install -r" | Step 4 (build/install, the restart rule) |
| Cart Dash a HOME app + full-screen | Built into the app (manifest), step 7 |
| Home key → Cart Dash; all 11 stock launchers disabled | Step 7 |
| Location permission granted | Step 5 |
| `WRITE_SECURE_SETTINGS` + AdbKeeper; adb switched off on purpose (test) | Step 5 |
| `READ_LOGS` granted | Step 5 |
| Dual BT on + reboot; Android Bluetooth (internal radio) on | Step 8 |
| **Superseded:** `persist.sys.qf.usb.debug true` to keep adb (~05:20), and the USB port put back to host (~05:30–05:31) | Trap 2 in step 1 and Troubleshooting; replaced by AdbKeeper (step 5) |
| **Superseded:** clearing Cart Dash's app data once (~03:33) | Not needed: fresh installs default to live sources on a QF unit |
| Removed leftover vendor tasks from the back stack | The restart rule (step 4) |
| Wi-Fi WPA2/WPA3 transition build | Step 10 |
| Album art switched on | Step 13 |
| Sound, volume test | Step 14 |
| Driver info side (`layout.infoSide`) | Step 3 |
| Control Center (`EXPAND_STATUS_BAR`) | Step 5 (normal permission), step 7's optional status-bar overscan, Known limits |
| Charger Link installed | Not part of the procedure (the owner's separate charger app; optional) |
| Diagnostics only: debug prop, helper scripts, Bluetooth restart | No step; remove the scripts in "Undo everything" |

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
| 06:25 (unit clock; found by the 2026-10-27 doc audit, not logged at the time) | Helper script on the unit (GPS request watcher, diagnosis) | `/data/local/tmp/gpswatch.sh` | `rm` |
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
| next morning (unit clock) | Cart Dash build: stage centred (kW inside the arch); Control Center follows the finger, Dim tile = lowest backlight, "Hide Android's status bar" switch (off; not applied); Media cover fills the pane | adb install -r | reinstall older build |
| next morning (unit clock) | Cart Dash build: quality pass (strict lint, code-smells fixes, coverage + 3 bug fixes; all tests green) | adb install -r | reinstall older build |
| next morning (unit clock) | Cart Dash build: driving HUD (floating speed card on the info side) replaces the side column; apps full width around it | adb install -r | reinstall older build |
| next morning (unit clock) | Cart Dash build: full-screen theme scene behind every card, Island v2 (cart on sand, real moon), see-through cards | adb install -r | reinstall older build |
| 2026-10-27 ~08:34 EDT (Mac clock) | Android status bar moved off the glass: `wm overscan 0,-72,0,0` (saved in `/data/system/display_settings.xml`); app switch left off | adb shell | `adb shell wm overscan reset` |
| 2026-10-27 ~08:42 EDT (Mac clock) | Cart Dash build: Control Center is a full-width overlay (tiles left, notifications right, over the stage and HUD too); Island swells and glints clipped to the water | adb install -r | reinstall older build |
| 2026-10-27 ~11:28 EDT (Mac clock) | Cart Dash build `7b90124` (built from a clean worktree, without another session's uncommitted launcher work): battery SOC estimate (`battery.*`, saved as `battery.estimate.v1` in the app's preferences); profile `battery.chemistry` / `battery.monitor`. At install the FTDI controller cable was not enumerated (no USB device but the host port) and the charger was not linked, so no SOC showed yet | adb install -r | reinstall older build; the saved estimate is ignored by older builds |
| 2026-10-27 ~11:38 EDT (Mac clock) | Controller cable back. The unit had rebooted (~10:47 EDT) with `persist.sys.qf.usb.debug=true` (trap 2; Cart Dash doesn't set it), so the port was in device mode with no hub or cable. Fix: flag back to false, port to host. Hub + `CC-CBL-EXCSE` (0403:6001) back, controller live (49.9 V) | `setprop persist.sys.qf.usb.debug false`; `echo host > …/5fff0000.usb/musb_mode` | — |
| 2026-10-27 ~11:50 EDT (Mac clock) | Cart Dash build: idle dim also wakes on any roll over 0.3 mph, a pedal press and key-on (gear change and moving off already did); a manual Dim stays dim | adb install -r | reinstall older build |
| 2026-10-27 ~11:55 EDT (Mac clock) | Cart Dash build `1f9a6f1`: Settings › Data sources "Use Cart Dash as the home screen" (opens the QF launcher picker; hidden while Cart Dash is Home, which it is) | adb install -r | reinstall older build |
| 2026-10-27 ~12:05 EDT (Mac clock) | Cart Dash build: the Home key goes to Cart Dash's Home (like the rail icon), closes Control Center and wakes a dimmed screen. Checked with `adb shell input keyevent KEYCODE_HOME` from Media; the physical key still to confirm | adb install -r | reinstall older build |
| 2026-10-27 ~12:22 EDT (Mac clock) | Cart Dash build: driving HUD moved inside the app's card (10 px from its edges) and gained a power bar (green right of centre = draw, red left = regen, scaled to the profile's maxDrawKw / maxRegenKw) | adb install -r | reinstall older build |
| 2026-10-30 ~15:45 and ~16:01 EDT (Mac clock) | Cart Dash builds `18ac161` (controller relink: USB permission asked one device at a time, a request with no answer is retried after 20 s) and `9672bb4` (Relay box page: one draft and one Save, move a function between channels, click-test reasons; a cart that is off or braked counts as parked; Lighting widget sizes) | adb install -r | reinstall older build |
| 2026-10-30 ~16:13 EDT (Mac clock) | Relay box USB link: tried `echo 0/1 > /sys/bus/usb/devices/1-1.2/authorized` (a logical re-attach) to revive a silent box; it didn't help. Nothing left changed | sysfs | — |
| 2026-10-30 ~16:19–16:20 EDT (Mac clock) | Test: installed the older build `94bf3b4` (`install -r -d`), then the current build again a minute later. **Mistake:** the owner then cut power before f2fs wrote the new app directory. After boot `packages.xml` pointed at a `/data/app` directory that didn't exist, so Cart Dash was missing, Home resolved only to Settings' FallbackHome ("Device is starting" forever) and adb stayed off (nothing ran AdbKeeper) | adb install | reinstall (below) |
| 2026-10-30 ~16:36 EDT (Mac clock) | Owner entered factory code `77889912` to get adb back (trap 2): port went to device mode, hub gone. Fixed at once | `setprop persist.sys.qf.usb.debug false`; `echo host > …/5fff0000.usb/musb_mode` | — |
| 2026-10-30 ~16:45 EDT (Mac clock) | Cart Dash reinstalled (`adb push`, then `pm install -r`; a streamed `adb install` hung in Play Protect verification), then `sync`. App data and grants survived. Controller and relay box connected | adb push + pm install | — |
| 2026-10-30 ~16:55 EDT (Mac clock) | Torque (preloaded `org.prowl.torque`, /system/preloadapp) disabled: owner doesn't use it, and its USB-attach filter made Android ask "open with Torque?" on every USB attach, next to Cart Dash's own permission request | `pm disable-user --user 0 org.prowl.torque` | `adb shell pm enable org.prowl.torque` |
| 2026-11-06 ~21:40 EDT (Mac clock) | Cart Dash build `87815db` at the owner's request: the battery rework (`feature/pack-model` merged into `feature/live-data`: one `battery.*` layer from the controller, the charger or a BMS/shunt; time to full near the end of a charge; trip SOC from the battery layer), with the light/deep voltage-sag split and the "est" range. `adb push` (with retries; the unit's Wi-Fi kept dropping), `pm install -r`, `sync` | adb install | reinstall the previous build |
| 2026-11-06 ~19:40 EDT (Mac clock) | TXZ voice assistant (`com.txznet.txz`, "TXZSmartWakeUp", the floating robot overlay drawn over Cart Dash) uninstalled for user 0 at the owner's request. The APK stays in the read-only `/system/preloadapp/TXZSmartWakeUp/`; check after a reboot that the firmware doesn't reinstall preloads | `pm uninstall --user 0 com.txznet.txz` | `adb shell pm install -r /system/preloadapp/TXZSmartWakeUp/TXZSmartWakeUp.apk` |
| 2026-11-06 ~16:20 EDT (Mac clock) | Smart Center (`com.txznet.smartadapter`, the preloaded TXZ voice-assistant adapter, "Activate" licence screen) disabled at the owner's request: it sat in the back stack and came up whenever Cart Dash restarted. The TXZ wake-up service (`com.txznet.txz`) is left alone | `pm disable-user --user 0 com.txznet.smartadapter` | `adb shell pm enable com.txznet.smartadapter` |
| 2026-11-06 ~16:15 EDT (Mac clock) | Brightness: the owner found the screen dim in the sun at "full". The backlight was at 59/255 (system `screen_brightness` 59, manual); the K706 ignores a window's `screenBrightness` (window asked 1.0, PowerManager override stayed -1). Cart Dash build `3449454` writes the system brightness instead (its WRITE_SECURE_SETTINGS grant covers it); backlight now 255. Tested by hand first: `settings put system screen_brightness 255`, then back to 59 | Cart Dash install; `settings put system screen_brightness` | slider in Control Center (or `settings put system screen_brightness 59`) |
| 2026-11-05 ~12:45 EDT (Mac clock) | Torque uninstalled for user 0 at the owner's request (it was already disabled). The APK stays in the read-only `/system/preloadapp/Torque/`; check after a reboot that the firmware doesn't reinstall preloads | `pm uninstall --user 0 org.prowl.torque` | `adb shell pm install -r /system/preloadapp/Torque/Torque.apk` |
| 2026-11-05 ~00:40 EDT (Mac clock) | Owner wired the reverse camera: power from the reverse circuit, and **G5 (Reverse detection)** to the same reverse 12 V. Shifting into reverse now brings up the firmware's full-screen camera (`com.qf.backcar`) over Cart Dash, and it hands back on leaving reverse. Owner's choice: keep the firmware camera, with no Cart Dash integration for now. Without G5 the camera app showed "NO SIGNAL!" when opened by hand (firmware camera format is `persist.sys.backcar_mode=AHD_720P25`). ILL (G4) confirmed: `sys.qf.vehicle.headlight_state` follows the switch within about 0.1 s | wiring | unplug G5 |

Earlier sessions also created the partition backup on the home server; nothing on the unit was changed
to make it.
