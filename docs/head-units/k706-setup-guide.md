# Set up a K706 head unit for Cart Dash

This takes a stock ROCO K706 golf-cart head unit and makes Cart Dash its home screen. Allow about
an hour. Do the steps in order.

The reasons, checks and undo for each step, plus the traps found along the way, are in
[the details page](k706-setup-details.md). You only need it if something doesn't match what you
see here.

**Nothing is deleted.** Every change below can be undone. The stock launcher themes are *disabled*,
not removed, and come back with one command ([details, "Undo everything"](k706-setup-details.md#undo-everything)).

## What you need

- The head unit, on Wi-Fi.
- A Mac or Linux computer on the same Wi-Fi, with **adb**, **Flutter** (with the Android SDK it
  uses; `flutter doctor` checks it) and **JDK 21**
  ([details, step 0](k706-setup-details.md#0-prerequisites)).
- Both repositories, cloned side by side:
  ```sh
  git clone git@github.com:ril3y/cart-dash.git
  git clone git@github.com:ril3y/charger-kit.git
  ```

In every command below, use your unit's address:

```sh
export ANDROID_SERIAL=192.168.1.101:9876   # your unit's IP, port 9876
PKG=com.ril3y.cartdash.cart_dash
```

## 1. Turn on adb

On the head unit:

1. **Car Settings → Factory**, enter the password **`114477`**. Android's Developer options appear.
2. **Settings → System → Developer options → USB debugging**: on.
3. Find the unit's IP address in its Wi-Fi settings, and put it in `ANDROID_SERIAL` above.

On the computer:

```sh
adb connect $ANDROID_SERIAL
adb shell id          # should print uid=0(root)
```

⚠️ Never set `persist.sys.qf.usb.debug` to `true`, and never enter factory code `77889912`: both
switch the USB port off, and the controller cable disappears. USB debugging turns itself off at
every key-off until step 4 is done; turn it back on by hand until then.

## 2. Recommended: make a backup

The vendor's firmware can't be downloaded anywhere. A copy of the unit's storage is the best chance
of getting it back if the unit is ever damaged, though restoring one has never been tried. None of
the later steps depends on it, and nothing here deletes anything; it costs time and disk space. The
commands are in [details, step 2](k706-setup-details.md#2-back-up-the-whole-unit-first-qf-).

## 3. Build and install Cart Dash

First edit [`cart_profile.json`](../../apps/cart_dash/assets/cart/cart_profile.json) for your cart:
at least `name`, `layout.infoSide` (the driver's side of the screen) and `battery`. What every
field means: [details, step 3](k706-setup-details.md#3-make-the-cart-profile-yours-cart--owners-values).

Then, from `cart-dash/apps/cart_dash`:

```sh
flutter build apk --release --target-platform android-arm64 --no-tree-shake-icons
adb install -r build/app/outputs/flutter-apk/app-release.apk
adb shell sync
adb shell am start -n $PKG/.MainActivity
```

On the head unit, if Play Protect says "Unsafe app blocked", tap **More details → Install anyway**.
When Cart Dash asks for location, tap **Allow**.

**From now on, always update with `adb install -r`, and never uninstall.** Uninstalling erases the
app's trips, charge history and settings.

## 4. Grant three permissions

```sh
adb shell pm grant $PKG android.permission.ACCESS_FINE_LOCATION
adb shell pm grant $PKG android.permission.WRITE_SECURE_SETTINGS
adb shell pm grant $PKG android.permission.READ_LOGS
```

They give Cart Dash GPS and the charger scan, let it keep adb on across key-offs, and let it show
the Bluetooth pairing code. Test the adb one: `adb shell settings put global adb_enabled 0`. adb
should come back by itself within a few seconds.

## 5. Make Cart Dash the home screen

Keep one stock launcher as a fallback. Without one, a unit whose Cart Dash fails to start is stuck
on "Android is starting…" at boot.

```sh
adb shell pm enable com.android.launcher.city
adb shell cmd package query-activities --brief -a android.intent.action.MAIN -c android.intent.category.HOME
```

The list must include `com.android.launcher.city/com.android.launcher3.Launcher`. **If it doesn't,
stop here** and leave every stock launcher enabled; see
[details, step 7](k706-setup-details.md#7-make-cart-dash-the-home-screen-qf-).

Then on the head unit, in Cart Dash: **Settings › Data sources › Use Cart Dash as the home screen**,
and choose **Cart Dash** in the list that opens. If that row isn't there, use **Car Settings →
launcher select** instead. Then:

```sh
adb shell cmd package set-home-activity $PKG/.MainActivity
# Hide the other 10 stock launcher themes (disabled, not deleted)
adb shell 'for p in $(pm list packages com.android.launcher. | cut -d: -f2); do
  [ "$p" = com.android.launcher.city ] || pm disable-user --user 0 $p; done'
```

**Check, before going on** (step 6 reboots the unit):

- the Home key opens Cart Dash;
- `adb shell getprop persist.sys.qf.launcher` prints `com.ril3y.cartdash.cart_dash`;
- `adb shell cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME`
  names Cart Dash's `MainActivity`.

## 6. Turn on Bluetooth for the charger

The unit's phone Bluetooth is a separate module. The charger needs Android's own radio, which is
off until you switch on Dual BT:

```sh
adb shell setprop persist.sys.double_bt true
adb reboot
# wait about a minute, then:
adb connect $ANDROID_SERIAL
adb shell svc bluetooth enable
```

## 7. Finish in the app

All on the head unit, in Cart Dash:

| What | Where |
|---|---|
| Wi-Fi: your home network, and your phone's hotspot if you use one | Settings › Wi-Fi |
| The charger: tap **Scan** and pick yours | Charging › Connection |
| The motor controller: plug its cable into the hub, and allow Cart Dash when Android asks about the USB device; readings appear | Controller › Live |
| Your phone: pair it, PIN `0000` if asked | Settings › Bluetooth › Add phone |
| Time zone: set automatically once the cart has a GPS fix and Wi-Fi, from the weather report for that spot (on Automatic, the default) | Settings › Time & date |

The first GPS fix can take up to an hour; park outdoors with the unit on.

Optional: map the controller's inputs (gear, park brake) with the wizard in **Controller › Changes
→ Input mapping**, then copy the results into `cart_profile.json` and rebuild
([details, step 12](k706-setup-details.md#12-controller-and-the-input-mapping-wizard-excar-cart-)).

## 8. Final check

Turn the key off, wait a minute, turn it on. Then:

- [ ] Cart Dash is on screen, and the Home key opens it.
- [ ] `adb connect $ANDROID_SERIAL` works.
- [ ] Controller › Live is updating, and Charging shows the charger.
- [ ] Map shows the cart; Weather and Tides are filled in.
- [ ] Phone music plays, and Media shows the song.

Something not right? See [details, "Troubleshooting"](k706-setup-details.md#troubleshooting).

## Optional extras

- **Hide Android's status bar** that a swipe from the top edge can pull over Cart Dash:
  [details, step 7](k706-setup-details.md#keep-androids-status-bar-and-shade-off-the-screen--owners-unit-2026-10-27-k706-values).
- **Sound:** presets, EQ and balance are in the Sound app
  ([details, step 14](k706-setup-details.md#14-sound-qf-dsp-type-k706-)).
- **Security:** adb on this unit gives anyone on the same network a root shell. On a network you
  don't trust, turn off **Settings › Data sources › Keep adb on** and USB debugging
  ([details, "Security"](k706-setup-details.md#security)).
