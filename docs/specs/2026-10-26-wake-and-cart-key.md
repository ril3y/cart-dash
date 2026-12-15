# Wake on charge, touch-to-wake with PIN, and phone keys

**Status:** DESIGN, 2026-10-26. Nothing built and nothing wired.

The owner wants three things:
1. **Plug the cart in and Android comes on.**
2. **From deep sleep, a touch on the screen wakes the UI and asks for a PIN to start the cart.**
3. **The family's phones (owner, wife, daughter) as keys:** the cart wakes and can start when a phone is
   within a few **feet**, not 50 yards.

## The facts this rests on

- The K706 sleeps on its **ACC** wire (MAIN16 G3). The full path is in
  `docs/head-units/k706.md` → "Sleep and wake" (2026-10-27, read-only research).
  - ACC low → the screen goes dark at once → `READY_GO_SLEEP` at about 21 s → non-whitelisted
    apps force-stopped at about 24 s → Wi-Fi, BT (airplane mode), location and the **USB host
    port** off → the MCU is told "sleep" at about 30 s. Then the kernel suspends (deep), most
    likely by the MCU pulsing the SoC's power-key GPIO (inferred). ACC high wakes it. **code**
  - Its MCU watches ACC, and needs **constant B+ (G2)** to sleep instead of losing power.
    It keeps the SoC suspended for the Car Settings "Sleep Time" (7 days on this unit), then
    (inferred) cuts it, so the next key-on is a cold boot.
  - Whether G2 is constant on this cart is still unmeasured (setup details to-do).
- Android cannot wake itself from that sleep: no BLE or Wi-Fi (airplane mode), no touch
  (the touch controller is not a wakeup source). Only ACC (via the MCU) and the RTC can wake it.
  - **Anything that wakes the cart must be awake on its own,** or ACC must stay high.
- **There is no QF "delay sleep" or "stay on with ACC off" setting.** "Do not sleep" in Sleep
  Time means *shut down* at key-off. An app can't cancel the sequence, and the whitelist only
  spares the process: radios and USB host go down anyway. **code**
- The cart is 48 V flooded lead-acid, 220 Ah (owner confirmed), so about 110 Ah is usable
  (`usableFraction` 0.5).
  - The 12 V side comes from a DC-DC converter. Whether it runs with the key off is unmeasured.
- The controller protocol stays **read-only**. Starting the cart is about the key/KSI circuit,
  not the controller's protocol.
  - That is a hardware change and a deliberate owner decision (see Safety).

## 1. Plug in → Android on (and stays on while charging)

- ACC must be "key **or** charging".
- The Lester charger connects over BLE, but it cannot wake a sleeping head unit, so the trigger
  has to be electrical.
- **Simplest:** an adjustable **voltage-sensing relay** on the pack.
  - A charging 48 V lead-acid pack sits well above its resting voltage, at about 53–62 V; this
    cart's charge reached 59.9 V.
  - With a threshold around 53.5 V and hysteresis, the relay pulls ACC high through a diode,
    diode-OR'd with the key-switched 12 V.
  - Cost is about $10.
  - **Unknown:** whether a resting full pack ever reaches the threshold. Measure resting
    voltage before choosing it.
- **Better, if the receptacle has one:** the charger's interlock or sense pin. To be checked on the
  cart; not assumed.
- Software side, already built:
  - the Charging screen auto-opens on the AC rising edge;
  - charge recording runs while the app is up;
  - BLE reconnects to the chosen charger.
- This also closes the charge-logging gap: the head unit currently sleeps through charges with the
  key off.

## 2. Touch-to-wake with a PIN

- **In deep sleep a touch can't wake it:** `goodix-ts` is not a wakeup device (only the RTC and the
  power-key GPIO are), and with ACC off the framework drops all touches while the backlight is off.
  **verified** / **code**
- **Option A: "awake-dark".** After key-off, keep Android running with the screen off for N hours
  (setting). Touch then wakes the UI instantly, with no boot wait.
  - **Needs ACC held high (hardware).** Researched 2026-10-27: no QF option delays sleep, and
    ACC-off kills Wi-Fi, BLE and the USB host whatever an app does.
  - With ACC high, Android, BLE, Wi-Fi, USB and touch all keep running. Cart Dash does the dark
    part itself: a black UI plus the lowest brightness, which touches pass through.
  - The vendor also has a backlight-off mode where any touch turns the screen back on
    (`sys.qf.poweroff.state` = 1). It's entered by the backlight key; an app has no clean path
    into it (the brightness node is system-only).
  - The one possible software grace period is the Dual BT wait `persist.sys.qf.bt.sleep`, which
    delays the whole sequence. The MCU's behaviour with it is untested; see live test S7 in
    k706.md.
  - Cost is roughly 3–8 W while awake-dark, an *estimate* to measure: about 0.1–0.2 kWh a day,
    or 2–4 % of the usable pack a day.
  - Fine for an evening or a weekend, not for weeks. Deep sleep after N hours, always while
    unplugged and below a pack-voltage floor.
- **Option B: a wake button or pad** that briefly raises ACC: a small capacitive pad on the dash,
  or the key module below. A real deep-sleep resume is a few seconds; a cold boot is about 30 s.
  - Whether the K706's own power key wakes it from deep sleep is a test item (k706.md live test
    S2). Panel keys go through the MCU, so it depends on MCU firmware.
- The **PIN screen** is a Cart Dash lock screen, but **the PIN must not live only on the head unit**:
  - Today the head unit has root adb over Wi-Fi with no authentication.
  - Anyone on the same network could bypass a head-unit-only lock.
  - So the check lives in the key module, and the head unit is only its keypad.
  - **Locking down adb becomes a prerequisite.**

## 3. Phone keys, feet not yards

- **Plain BLE scanning can't do this.**
  - iPhones rotate their Bluetooth address and don't advertise anything a stranger can recognise.
  - Raw signal strength (RSSI) is noisy: a phone in a pocket can read like 20 ft away.
- What works (the Tesla-style phone key):
  1. The **cart key module** advertises a GATT service.
  2. Each family phone runs a small background feature in the existing **Charger Link** Flutter phone
     app, or a sibling app.
     - It keeps a *pending connection* to the module. iOS completes it in the background when the
       cart comes into range (CoreBluetooth background mode with state restoration); Android
       uses a companion-device or foreground service.
  3. Once connected, the module authenticates the phone: a challenge-response with a per-phone key,
     enrolled once by scanning a QR code from Cart Dash.
  4. The module reads **RSSI on the live connection**, which is steadier than advertising RSSI. It
     averages over 1–2 s and applies a threshold calibrated per phone at enrolment ("hold your phone
     at the seat"), with hysteresis.
- **Presence wakes; an action starts.**
  - A near phone wakes the UI, which is harmless if it's wrong.
  - **Starting needs a deliberate act in the seat:** tap Start on the screen, or press the brake
    pedal if it's ever sensed. This limits the cost of RSSI errors.
- **Precise option, later:** UWB ranging, accurate to centimetres. iPhone 11+ supports Apple's Nearby
  Interaction with third-party UWB accessories (e.g. a Qorvo DWM3001-class module). It's more
  hardware, but true distance.
- **No-phone option:** **NFC fobs or cards** (e.g. a PN532 reader behind the dash). Tap to wake and
  start; range is inherently a few cm. Good for a family member without the app, or as a backup.

## The cart key module

A small always-on board, e.g. ESP32-C3/S3 or nRF52840. It is the thing that's awake.

- **Power:** a low-quiescent 48 V buck straight from the pack, fused, with its own pack low-voltage
  cutoff (it never flattens the pack). Estimated draw is a few mA at 48 V when duty-cycled; measure it.
- **Inputs:**
  - pack voltage (charging detect);
  - key-switch state;
  - a wake pad;
  - optional NFC.
- **Outputs (relays or MOSFETs):**
  - ACC wake (diode-OR with the key);
  - DC-DC converter enable, if the 12 V side is off with the key off;
  - optionally a **KSI enable** relay (see Safety).
- **Talks to the head unit** when awake, over USB serial (the head unit already hosts the FTDI
  controller cable through a hub) or BLE. It holds the PIN hash, enrolled phones and fobs, and an
  access log.

### Owner direction (2026-10-26): nRF boards with BLE as the physical keys, driving a relay

- **In the cart: an nRF52840 board**, e.g. Seeed XIAO nRF52840 or Adafruit Feather nRF52840. Both are
  USB-flashable (UF2). It runs the key logic and drives the outputs above.
  - **Power it from the pack through a low-quiescent 60 V-rated buck,** not a LiPo.
    - Florida cart interiors in sun go past the roughly 60 °C limit for LiPo cells. That's a
      swelling and fire risk.
    - The 220 Ah pack can run a few-mA board for years.
    - For a backup, use a supercap or LiFePO4.
- **Keys you carry: small nRF52 fobs with a button,** coin cell (CR2032, about a year). A LiPo isn't
  needed and is a poor fit in a pocket.
  - **Pressing the fob button is the deliberate act.** The cart wakes and enables only when an
    enrolled fob both **presses** and reads **near** (RSSI threshold calibrated at enrolment).
    That gives "feet, not yards" without trusting RSSI alone, like a car remote.
  - **Security:**
    - LE Secure Connections bonding at enrolment (in Cart Dash, cart module in pairing mode).
    - Each press is a challenge-response (AES-CCM on the nRF), so a recorded press can't be
      replayed and a cloned beacon can't start the cart.
    - One fob per family member, each revocable from Cart Dash.
  - The phone key (above) can come later through the same module; fobs need no app.
- **The relay "turning on the key":** contacts wired **in parallel** with the key switch on the
  controller's KSI line, so key OR module.
  - **KSI is at pack voltage (48 V nominal, 62 V charging):**
    - Use a relay or high-side MOSFET rated ≥ 80 V DC. Common 30 V DC hobby relays aren't safe
      to break 48–62 V DC.
    - Fuse it.
    - Measure KSI current first (expected low; the controller's logic input).
  - The latch and the never-off-while-moving rules below apply.

## Safety (why the KSI part is a separate decision)

- **Losing KSI while moving shuts the controller down.**
  - This cart has no electromagnetic brake (`EMBrakeEnable` = 0), so regen and drive vanish at speed.
  - Rule: the module **never removes enable while moving**. Once enabled, it latches, and only
    releases after the cart is stopped, parked and timed out, or the physical key is turned off.
  - A head-unit crash must not affect the latch.
- **Keep the physical key as the master.**
  - **Parallel** (key OR module) means a module failure never strands you, but the key alone
    still starts the cart.
  - **Series** (key AND module) is a real immobilizer, but a module fault needs a bypass.
  - This is the owner's choice. Start with parallel.
- **Cart Dash's controller protocol stays read-only.** The module switches the key circuit, like
  a key does.
- It may affect a dealer warranty. It's the owner's cart, and the owner's call.

## Phases

0. **Measure on the cart (no changes):**
   - Is G2 B+ constant?
   - Is the 12 V converter live with the key off?
   - Head-unit current in deep sleep and awake with the screen off (k706.md live test S6).
   - The converter's quiescent draw.
   - Resting full-pack voltage.
   - Does the K706 power key wake it from deep sleep? (k706.md live test S2)
   - Charger receptacle pins (interlock?).
1. **Research the QF sleep path (read-only, software): DONE 2026-10-27** (k706.md "Sleep and
   wake").
   - **Result: "awake-dark" needs hardware (ACC held high).** There is no QF ACC-off delay or
     stay-on mode, and the sleep path tears down Wi-Fi, BT, location and USB host regardless of
     the whitelist.
   - Cart Dash can observe:
     - `ACC_OFF` (t = 0) and `READY_GO_SLEEP` (about 21 s);
     - `sys.qf.is.acc.on`, `Settings.Global sleep_state`, `Settings.System acc_state`;
     - the 12 V supply (`sys.qf.update_battery_power`, ×0.1 V inferred).
   - Still open, as live tests in k706.md:
     - S1: the sleep sequence and the power-key-GPIO inference;
     - S2: the panel power key from deep sleep;
     - S3: resume vs cold-boot time;
     - S5: reverse/CAN as wake sources;
     - S6: sleep current, and the MCU power cut after Sleep Time;
     - S7: the optional `persist.sys.qf.bt.sleep` grace-period experiment.
2. **Wake on charge:** the voltage-sensing relay into ACC. Software: stay awake while charging, plus
   a cool-down, then sleep.
   - "Stay awake while charging" means ACC stays high until the cool-down ends. The head unit
     can't hold itself up.
   - Releasing ACC then runs the normal QF sleep path, about 30 s to suspend.
3. **Lock screen plus PIN** on Cart Dash, backed by the module, after adb is locked down.
4. **Cart key module:** wake pad, PIN, NFC fobs; then phone keys in the phone app; then optional
   KSI enable, with the safety rules above.
