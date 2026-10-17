# Head unit research: HIZPO 10.1" rotatable 1-DIN (eBay 364588508619)

Date: 2026-10-17. Research only. No hardware touched, nothing installed.
Working files: `scratchpad/ebayimg/` (listing images), `scratchpad/ext/` (shallow clones of
community repos, read-only), `scratchpad/ext/rg-dump/` (text dumps from a real QF001 unit).

## TL;DR

- **This is not FYT, not Microntek, and not TopWay TS10.** It is the **"QF001" platform, also
  called ROCO K706.** The original maker is Shenzhen Jitu ("jitu2", OTA channel `jituzj02`), and
  it is sold as Hizpo, Ossuret and others. The seller's CarAPP screenshot shows
  `System Version: QF001_20220803.132640`. The AnTuTu screenshot names the device "ROCO K706". The
  seller model is 5SYT003, "S6 Series" (XDA groups the MCU files as S1-S4 and S5-S8).
- **SoC:** Unisoc UIS7862S (`ro.board.platform=ums512`, `ro.boot.hardware=uis7862s_1h10`):
  2x A75 + 6x A55, Mali GPU, 12 nm. **6 GB RAM / 64 GB.** Has a 4G LTE modem.
- **Android:** the box says "Android 12" but the unit **really runs Android 10 (API 29)**. Sources:
  XDA, plus a real QF001 `build.prop` showing `ro.build.version.sdk=29`. Target API 29.
- **Screen:** 10.1", **1280x720, 16:9, density 160 (mdpi, 1 dp = 1 px), about 58 Hz.** The panel is
  natively 720x1280 and rotated by SurfaceFlinger (`persist.sys.qf.sf.hwrotation=90`).
  **Flutter design canvas: 1280x720 logical px at devicePixelRatio 1.0.**
- **Root and dev access are excellent.** The shipped build is debuggable: `ro.debuggable=1`,
  `ro.secure=0`, `ro.adb.secure=0`. Wireless ADB listens on **TCP 9876** with no key prompt, and
  `adb root` plus `adb remount` work. Apps can be pushed into `/system/priv-app`. Magisk is also
  used by the community. The bootloader is locked and verity is enforcing, but neither blocks any
  of this because `adb root` + `disable-verity` + remount work.
- **Launcher replacement is officially supported (with a quirk).** The firmware does **not** ask
  Android which app is Home. It always starts the package in **`persist.sys.qf.launcher`**. That
  value is set by the unit's own launcher picker, or by any app that sends the broadcast
  **`com.qf.action.SET_LAUNCHER`** with its package name (no root needed). Our app must declare
  HOME/DEFAULT **and** claim that property.
- **USB serial (FTDI FT232R): very likely works.** The USB-A ports are USB host. Another QF001
  launcher already reads a CANable adapter with `usb-serial-for-android`, and that library has an
  FTDI driver. Use an `xml/device_filter` to keep the USB permission. This is not yet tested with
  FT232R on this exact unit.
- **Bluetooth is the biggest risk for the charger BLE.** Phone, music and SPP run on an
  **external BT module** (`persist.sys.btmodel.choose=sd8761`, `rw.zj.bt.type=extra`). A root
  daemon `gocsdk_zj` (Goodocom AT stack on `/dev/goc_serial`) drives it, and the factory app is
  `com.qf.bluetooth`. Android's own stack (`com.android.bluetooth`) also runs on the SoC's built-in
  WCN radio ("two radios"). One community launcher (celica-dash, written on a K706) does **BLE
  central (GATT) on Android's radio**. Another (Dashwheel) found that classic
  `BluetoothSocket.connect()` gets diverted to the goc daemon's `goc_spp` socket. So BLE GATT to
  the Lester charger will *probably* work through the normal Android API, but **this must be
  tested on the unit** (nRF Connect scan + connect) before we commit. Fallback: an ESP32 bridge
  (BLE to USB-CDC or Wi-Fi).
- **Vendor IPC is well mapped by the community:** the binders `mcu_service` (`android.qf.mcu.IMcuManager`)
  and `util_service` (`android.qf.util.IUtilEventManager`), plus a set of `com.qf.action.*`
  broadcasts and `sys.qf.*` properties. Three open-source QF001 launchers already drive radio,
  BT music and phone, keys, ACC, reverse camera and launcher choice. We can learn from them
  instead of starting from scratch.

## 1. Identification (evidence)

| Item | Value | Source |
|---|---|---|
| Listing title | 10.1" Android 12 8Core Car Stereo Single 1DIN GPS Navi WIFI DSP Rotatable Screen | eBay 364588508619 (read via the browser; WebFetch and curl got 403) |
| Seller / brand / MPN | SatNavi123 (Shenzhen); Brand **HIZPO**; MPN SWESC08092; model **5SYT003**, "S6 Series" | item specifics; description iframe `itm.ebaydesc.com/itmdesc/364588508619` |
| CPU | "ARM Coretex UIS 7862S 8 Core (8x2.0GHz)" (really 2x A75 + 6x A55) | item specifics; image `5S-CPU_01.jpg` |
| RAM/ROM | 6 GB / 64 GB | item specifics |
| Screen | 10.1", 1280x720 "QLED", capacitive. Floating panel 265x155 mm. 1-DIN chassis 178x50 mm, depth 152 mm (+45 mm mount) | specifics; `5SYT003-1_16.jpg` |
| Firmware ID | CarAPP page: `System Version: QF001_20220803.132640`, `Software Version: V1.0-220727.1200`, canbox list None/Simple/Raise/Hiworld/LZ/BSJ/Xinbas/Oudi/Binary | `5SYT003-1_14.jpg` |
| AnTuTu device name | "ROCO K706", score 215699 | `5S-CPU_01.jpg` |
| Audio | DSP BU32107EFV (or BD37534FV), amp TDA7851, radio IC TDA7708 (FM/AM/RDS) | description; `5SYT003-1_03.jpg` |
| Radios | Wi-Fi 802.11b/g/n, BT 5.0 (claimed), 4G LTE + SIM, GPS | description |
| USB | Listing says "2 USB Port". The package photo shows a **4-pin single USB lead + a 6-pin dual USB lead**, so possibly 3 USB-A jacks. Count to be confirmed on the unit. | description; `5SYT003-1_18.jpg` |
| Power | **DC 12 V (10.8-14.5 V), 10 A max** | description |
| Other | Rear camera in, AUX A/V in, sub out, video out, SWC, wired+wireless CarPlay/AA (ZLink), DVR via USB cam, "Torque Pro" OBD over BT | description |

Platform identity from a real QF001 unit (`github.com/rguilbeau/CarLauncher/hardware_dump`, copied
to `scratchpad/ext/rg-dump/`):
`ro.build.fingerprint=ROCO/K706/K706:10/QP1A.190711.020/55446:user/release-keys`,
`ro.boot.hardware.revision=QF001`, `ro.qf.platform=7862`, `ro.qf.ota.platform=786210`,
`persist.sys.qf.product.name=jitu2`, `ro.product.manufacturer=mid`, MCU
`persist.sys.qf.mcu.version=QF05.V02.10.20241021.007121`, build 2024-10-07.

XDA first post (blue_one, 2022-12-02): "These units are sold from Ossuret, Hizpo and other brands",
"The Android 12 is fake which is Android 10 in reality", original maker "shenzhen jitu technology".

## 2. Hardware facts relevant to our app

- **Display:** `DisplayDeviceInfo{... 1280 x 720 ... fps=57.999996 ... density 160}`
  (`rg-dump/display_info.txt`). The panel is native portrait (`persist.sys.qf.lcd.width.height=720x1280`,
  `persist.sys.qf.sf.hwrotation=90`), so boot logos must be 720x1280 BMPs rotated 90 degrees (XDA).
  Apps see a normal landscape 1280x720.
  At about 145 ppi on 10.1", text below about 16 px will be hard to read while driving.
- **GPU:** Mali (`ro.hardware.egl=mali`). Flutter (Impeller on Vulkan, or GLES fallback) should be
  fine on Android 10. Keep ComfyUI art pre-sized (1280x720 or smaller, WebP) to save RAM and decode time.
- **Power:** a 12 V unit, but the cart is 48 V. A **48 V to 12 V DC-DC converter** is needed: at
  least 10 A peak for the unit, more with an external amp. The unit also needs a **constant B+**
  feed and a **switched ACC** feed (key). ACC drives sleep/wake (`sys.qf.is.acc.on`,
  `com.qf.action.ACC_ON/ACC_OFF`, `com.qf.action.READY_GO_SLEEP_PRE`). The EXCAR serial link
  needs the key fully on anyway, so ACC = key-on is the natural session boundary.
- **Fan:** the unit has a fan app (`com.qf.fancontrol`). In a cart in the sun, heat is a real issue
  (UIS7862 runs hot).

## 3. USB host and the FTDI FT232R (EXCAR cable CC-CBL-EXCSE)

- The USB-A ports are **host only**. The unit's USB is not a device port, which is why ADB is
  wireless only (XDA recovery thread: "fastboot mode ... worthless without a working usb
  connection").
- **Proof that a third-party app can use USB-serial on QF001:** rguilbeau/CarLauncher reads a
  CANable (VID 0xAD50 / PID 0x60C4) with `usb-serial-for-android`. It uses `res/xml/usb_device_filter.xml`
  plus `USB_DEVICE_ATTACHED` so the "always open" permission is remembered across reboots.
- `usb-serial-for-android` (mik3y) has `FtdiSerialDriver` (FT232R etc.). The Flutter `usb_serial`
  plugin wraps the same library. 38400 8N1 is trivial. Recommendation: write the EXCAR driver
  natively (Kotlin) as a foreground service, or in Dart over a thin plugin. **Keep the
  READMEM_EX-only, read-only, retry-on-checksum rules in the transport layer.**
- Add the FT232R (VID 0x0403, PID 0x6001) to the device filter. If the app is a priv-app (we can
  push it with adb root), USB permission can be pre-granted.
- Open item: the USB ports may be shared with ZLink/CarPlay and the DVR. If ports run out, a
  powered USB hub normally works on these units, but this is not verified on QF001.

## 4. Bluetooth (affects charger and battery data over BLE)

Evidence from `rg-dump/system_properties.txt`:

- External module: `persist.sys.is.ext.bt=true`, `persist.sys.btmodel.choose=sd8761`,
  `rw.zj.bt.type=extra`, daemon `init.svc.gocsdk_zj=running`, `persist.zj.BTmac=00025B093FD6`.
- Android stack also present: `/system/app/Bluetooth/Bluetooth.apk=com.android.bluetooth`,
  `init.svc.vendor.bluetooth-1-0=running`, `ro.wcn=enabled` (the UIS7862 WCN combo has its own
  BT radio).
- celica-dash (written on a K706, `media/QfBluetooth.kt`): *"The unit has two radios. The vendor's
  external module carries the music, the calls and the CarPlay handshake ... Android's radio is
  the one this screen can pair things with."* Its `PhoneGpsBle.kt` acts as a **BLE central
  through `BluetoothAdapter.getDefaultAdapter().bluetoothLeScanner`** (GPS2IP's Location &
  Navigation GATT service).
- Dashwheel (`UnitBtModule.kt`, observed 2026-10-12): on QF firmware, *"Its
  BluetoothSocket.connect() only writes the adapter's address to the daemon's 'goc_spp' socket"*.
  Classic SPP (OBD) is diverted to the vendor module and is flaky with wireless Android Auto.
- TheCarLauncher README: *"This head unit does not use Android's own Bluetooth stack"* for
  phone and music (`/dev/goc_serial`, `com.qf.bluetooth`). Song info comes from broadcasts and
  properties.

**What this means:** the Lester charger link (`packages/lester_ble`) is BLE GATT, which on this unit should
go through Android's own radio. That is the path celica-dash uses. It probably works, but no one
has confirmed **GATT write+notify to an arbitrary peripheral** on this unit. Risks: the vendor
framework patches may also divert or interfere with GATT; BLE and the external module may
coexist badly; Android 10 BLE scans need location permission with location turned on.
**First on-device test:** install nRF Connect, scan for the Lester charger and connect, subscribe
to its notify characteristic, and read `adb shell dumpsys bluetooth_manager`. Use only passive or
read operations; the owner's charger safety rules apply, so no writes during the test.
**Fallback if BLE is broken:** an ESP32-S3 as a BLE central, bridging to USB-CDC (shares the
`usb-serial-for-android` path) or to a local Wi-Fi/UDP link. The Dart `lester_protocol` package
is transport-agnostic, so only the transport would change.

## 5. Root and developer access

- Factory menu codes (XDA first post): `8888` advanced settings, `114477` enable developer
  mode (then tap build number), `22558800` factory reset, `15935700` sleep mode off,
  `332211` temperature and clock display, `996633` export config.
- `build.prop`: `#qf patch, enable wireless adb port` gives `service.adb.tcp.port=9876`.
  Properties: `ro.debuggable=1`, `ro.secure=0`, `ro.adb.secure=0`. So `adb connect <ip>:9876`
  gives a root shell. XDA: *"wireless ADB is enabled by default with root user. The port is 9876."*
- QF001CarAppOverlay `install.bat` (patriksh): `adb connect ip:9876`, `adb root`, `adb remount`,
  `adb disable-verity`, push to `/system/app`, `cmd overlay enable`. This shows /system writes work.
- rguilbeau/CarLauncher pushes its APK to `/system/priv-app/` plus
  `/system/etc/permissions/privapp-permissions-*.xml` (needed on Android 10, or boot is blocked).
- TheCarLauncher ships a Magisk module (patch the boot image from the `.pac` firmware). Keep the
  full `.pac` and the MCU `.bin` before any change (XDA firmware thread; warning: "clear user
  data is enabled by default on update").
- XDA "Modern Car Launcher" (tested on ums512_1h10, Android 10): ActivityView app embedding
  works on "system-signed builds"; *"most of these units uses the default AOSP test keys"*.
  If that holds for our unit, an APK signed with the AOSP platform testkey could get
  `android.uid.system` and signature permissions. **Verify** by comparing the
  `framework-res.apk` certificate with the AOSP testkey before relying on it.
- Security note: anything on the same Wi-Fi/hotspot gets a root shell. Disable 9876, or keep the
  unit off untrusted networks, once development is done.

## 6. How launcher replacement works on QF001

1. Declare `MAIN` + `HOME` + `DEFAULT` on our activity (standard). Android's "default home"
   alone is **not enough**.
2. The QF firmware starts the package in **`persist.sys.qf.launcher`** at boot, on the Home key,
   and when the foreground app closes (Dashwheel `UnitLauncher.kt` comments). Set it by sending
   the **`com.qf.action.SET_LAUNCHER`** broadcast with our package name. The `com.qf.carsettings`
   service accepts it from any app, no root. Alternatively, the user picks it in Car Settings,
   or via `setprop` over the root adb. Real example: `persist.sys.qf.launcher=com.rguilbeau.carlauncher`.
3. Factory launchers are `com.android.launcher.*` priv-apps (`QF_Launcher_SimpleBlue` =
   `com.android.launcher.simple.blue`, `...black.blue`, `...city`, `...star.blue`, etc.). Older
   firmware (2022) only allowed Nova; the 2022-10-19 changelog item "Allow installation of
   third-party launchers" and the property mechanism above replaced that. **Update to current
   firmware before testing.**
4. Add our app to the **sleep whitelist** (factory settings) so it survives ACC off. Without it,
   apps are killed at standby. A priv-app install also helps.
5. Hide the system bars ourselves (`WindowInsetsController`). The firmware also has
   `persist.sys.qf.hide.navibar`.

## 7. Vendor apps and IPC a launcher must drive

Package list from a real QF001 (`rg-dump/packages_list.txt`, abridged):

| Function | Package | Notes |
|---|---|---|
| Framework / services | `com.qf.framework` (QF_Framework) | hosts system services |
| Car settings + launcher picker | `com.qf.carsettings` | receives `com.qf.action.SET_LAUNCHER` |
| Common functions (keys, radio glue) | `com.qf.commonfunc` | |
| CAN/canbox car app ("CarAPP") | `com.qf.vehicle` | `com.qf.vehicle.service.ACTION_CAN_SERVICE`, `ICanBusServiceFeature`; broadcasts `com.qf.vehicle.action.RADAR`, `.DATA_SHARE`, `.TEMP_STRING`, `.swa`, `.popup_enable` |
| Bluetooth phone/music | `com.qf.bluetooth` (priv-app) | `com.qf.bluetooth.TechBTService` (bindable: callAccept/Reject/hangUp/dial); `com.qf.bluetoothsdk.aidl.BluetoothBinder`; `com.qf.btsdk.IBTBinderPool` |
| Music player | `com.qf.musicplayer` | `com.qf.musicplayer.action.UPDATE_ACTION` |
| Video / images / files | `com.qf.videoplayer`, `com.qf.imagebrowser`, `com.sprd.fileexplorer` | |
| FM/AM radio | `com.android.fmradio.ext` (QF_FMRadioExt) | tuner over the MCU; `com.qf.radio.update_action` |
| DSP / EQ | `com.qf.soundeffect` (QF_DSP) | FOSS replacement exists: khiivl/wDSP |
| Reverse camera | `com.qf.backcar` | `com.qf.action.BACKCAR_START/STOP`, `FrontVdoActivity` |
| CarPlay / Android Auto | `com.zjinnova.zlink` (zlink5) | port 3152 is ZLink's |
| Others | `com.qf.fancontrol`, `com.qf.keystudy`, `com.qf.panelkeystudy`, `com.qf.calibrate`, `com.qf.weather2`, `com.qf.packageupgrade` (OTA), `com.qf.manual`, `com.qf.ai.bridge`, `com.txz.radio` (voice), `carnetos.usbmedia` | |

Binder services (call through `ServiceManager.getService` + reflection, no root; used by
TheCarLauncher and Dashwheel):

- `mcu_service` -> `android.qf.mcu.IMcuManager`: `RPC_SendMcuMsgData(byte cmd, byte[] data, int len)`,
  `RPC_SetChannel` (audio source routing: **2 = FM, 4 = Android media**), `RPC_SetVolumeMute`,
  `RPC_SetVolume`, `RPC_RequestMcuInfoChangedListener(IMcuListener, pkg)`. Tuner commands are
  `0xA0 [sub,p1,p2]` and RDS is `0xA2` (from OpenRadioFM, kapi21). See
  `scratchpad/ext/TheCarLauncher/.../radio/K706Tuner.java`.
- `util_service` -> `android.qf.util.IUtilEventManager` / `IUtilEventListener`: steering-wheel
  and panel keys, including the firmware's own codes (290+) that never arrive as KeyEvents (Dashwheel `HeadUnitKeys.kt`).

Broadcasts and properties (from TheCarLauncher and Dashwheel source):

- Power: `com.qf.action.ACC_ON`, `com.qf.action.ACC_OFF`, `com.qf.action.READY_GO_SLEEP_PRE`;
  property `sys.qf.is.acc.on`.
- BT music: `com.qf.action.BT.MUSIC.INFO` (`songName`, `songSinger`, `songAlbum`),
  `com.qf.action.BT.MUSIC.CONTROL` (`command` 1 prev, 2 next, 3 toggle, 4 play, 5 pause),
  `com.qf.action.BT_STATE`; properties `sys.qf.bt.music.progress` ("pos,len" ms) and
  `sys.qf.bt.is.connect`.
- Phone: `com.qf.action.PHONE_CALL_START/END`, `com.qf.action.bt.call.state`, `com.qf.action.bt.battery`.
- Media: `com.qf.action.UPDATE_MEDIA_INFO`, `com.qf.action.UPDATE_MEDIA_STATE`, `com.qf.action.VOLUME_CHANGED`, `com.qf.action.MUTE_EQ`.
- Misc: `com.qf.action.headlight_state` (day/night), `com.qf.action.BACKCAR_START/STOP`.
- Goodocom AT on `/dev/goc_serial`: `AT#MK` (song info), `MX` (paired list), `CC`/`CD`
  (connect/disconnect), `SD`/`ST` (search), `DB` (pair). **Do not read this line while
  `com.qf.bluetooth` runs**, because bytes read there are lost to the factory app.

CAN / canbox: the head unit talks to an external "canbox" decoder (Raise/Hiworld/... protocols)
on a harness UART, handled by `com.qf.vehicle`. The Bintelli has no supported canbox, so this
path brings no cart data. Our telemetry comes from the EXCAR over FTDI and from the charger
over BLE. (A future option is to emulate a canbox protocol so the stock car app shows speed and
battery, but that is not needed.)

## 8. Testing on the Mac before we have the unit wired

- **Flutter desktop (macOS) is the fastest loop.** Fix the window at **1280x720 logical** (DPR 1
  on the unit; the Mac renders at DPR 2, which is fine). Put fake EXCAR and charger sources behind
  the same Dart interfaces. Real BLE is possible on macOS via `flutter_blue_plus`, so the
  charger link can be tested on the Mac for real. The FTDI cable on macOS would need a separate
  serial backend; the hardware rules say do not open `/dev/cu.*` without the owner.
- **Android emulator:** an API 29 AVD (arm64 image on Apple Silicon), 1280x720 at 160 dpi,
  matches the unit's OS and density. It is good for testing launcher/HOME behaviour, but it
  **cannot pass through USB or the Mac's Bluetooth** (celica-dash notes "The emulator has no
  useful Bluetooth"). It is not useful for the FTDI or BLE drivers.
- **The real unit on the bench is the best target** once a 12 V supply is available: wireless
  `adb connect <ip>:9876` from the Mac, then `flutter run`. Flutter supports attaching over
  network ADB.

## 9. Community resources

- XDA [General Discussion] QF001 (ROCO K706) UIS7862s (not FYT) — 457 pages: https://xdaforums.com/t/general-discussion-qf001-roco-k706-head-units-with-uis-7862s-not-fyt-based-read-first-post-first.4525675/
- XDA [Firmware] QF001 (7862a/7862s): https://xdaforums.com/t/firmware-qf001-roco-k706-head-units-with-uis-7862a-7862s-not-fyt-based.4541261/
- XDA recovery access (Ossuret S4-S8): https://xdaforums.com/t/recovery-access-ossuret-s4-s8-uis-7862-headunits-no-fyt.4538107/
- XDA [DEV] Radio QF001: https://xdaforums.com/t/dev-radio-qf001-roco-k706-uis7862-non-fyt-android-head-units.4793821/
- XDA QF005 (UIS8581a) firmware: https://xdaforums.com/t/firmware-qf005-roco-k706-head-units-with-uis-8581a.4692447/
- XDA Modern Car Launcher (testkey and ActivityView notes): https://xdaforums.com/t/modern-car-launcher-for-android-head-units.4787249/
- GitHub LazarC11/TheCarLauncher (Java, QF001: MCU tuner, BT broadcasts, Magisk priv-app): https://github.com/LazarC11/TheCarLauncher
- GitHub deviloufr-ai/Dashwheel (Kotlin, QF adapter, launcher takeover, keys, ACC, MCU feed; `docs/unit-platforms.md` compares QF/FYT/MTCD/TS10/NWD): https://github.com/deviloufr-ai/Dashwheel
- GitHub Kaito-Yagami/celica-dash (Compose launcher on a K706, BLE central on Android's radio): https://github.com/Kaito-Yagami/celica-dash
- GitHub rguilbeau/CarLauncher (`hardware_dump/`: build.prop, getprop, package list, vendor APKs; CANable over USB): https://github.com/rguilbeau/CarLauncher
- GitHub patriksh/QF001CarAppOverlay (adb root on 9876 + RRO on `com.qf.vehicle`): https://github.com/patriksh/QF001CarAppOverlay
- GitHub kapi21/OpenRadioFM (MCU tuner protocol), kostyamat/QF-system-Radio-app-rebuild, khiivl/wDSP, khiivl/wRight, yarpiin/roco-k706-AutoSyncManager, kostyamat/BitPerfec-Audio-Qf-module-Magisk.

XDA note: XDA is behind a Bunny Shield bot check. WebFetch and curl are blocked, and bulk
crawling from the browser got rate-limited after about 70 pages, so only pages 1 to about 70 of
the general thread were searched.

## 10. Open questions (check on the real unit, read-only)

1. **BLE GATT central on Android's radio:** does a scan find the Lester charger, and do connect +
   notify work while the vendor module is paired to a phone? (nRF Connect; `dumpsys bluetooth_manager`.)
2. Exact firmware and MCU version (System info). Is it new enough for the
   `persist.sys.qf.launcher` / `SET_LAUNCHER` mechanism? Back up the `.pac` and MCU before any update.
3. Physical USB jack count, which jack ZLink uses, and whether a powered hub works. Does FT232R
   enumerate (`lsusb` / `dumpsys usb`)?
4. Is the system signed with AOSP testkeys? (Compare the `framework-res.apk` certificate.) That
   would allow system-uid features such as ActivityView embedding of mini-apps or Maps.
5. Real `getprop` / `pm list packages` / `dumpsys display` from **this** unit (2022-era S6 build
   versus the 2024 dump used here).
6. Sunlight readability of the panel in an open cart, and thermal behaviour.

## 11. Recommendation

- Treat the unit as **an Android 10 (API 29), 1280x720 @ 160 dpi, rooted-by-ADB tablet**, with
  the vendor's binder and broadcast API for radio, BT phone and music, keys and ACC.
- Build the dash/launcher in **Flutter** (one codebase for the Mac mock and the unit). Put the
  hardware access behind a small **native Kotlin plugin**:
  `QfPlatform` (mcu_service, util_service, `com.qf.action.*`, `SET_LAUNCHER`),
  `ExcarUsbSerial` (FTDI via usb-serial-for-android, read-only), and BLE through
  `flutter_blue_plus`, reusing `lester_ble` and `lester_protocol` unchanged.
- Install as a **priv-app** over `adb root` on 9876 (with a privapp-permissions XML) so the app
  survives ACC-off and gets quiet USB permission and self-update. Claim Home through
  `com.qf.action.SET_LAUNCHER`. Add the app to the sleep whitelist.
- **Before writing any BLE dashboard code**, run the BLE smoke test (open question 1). If it
  fails, plan the ESP32 bridge.
- Use the existing QF001 open-source launchers (TheCarLauncher, Dashwheel, celica-dash) as the
  reference for driving the stock audio, radio and BT apps. That covers most of the reverse
  engineering the owner planned to do.
