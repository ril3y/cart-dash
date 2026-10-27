# Head unit audio: Cart Dash's own EQ, balance/fader, loudness and bass

**Status:** BUILT (2026-10-27). EQ, balance/fader and loudness are in, on the QF generic path
only. The first slice was installed and works on the cart: the owner heard the changes. The
rework after that (section 9) is on branch `eq-build` and is not yet installed. Section 8
describes the first slice and how it differs from the sketch below. The reverse engineering
was read-only: pulled APKs, prefs, getprop, dumpsys and logcat.

The facts and frame layouts are in `docs/head-units/k706.md` (audio section, "Sound settings
on the generic path", and the corrected "EQ from a third-party app"). Tags as there:
**verified** = seen on the unit, **code** = read in the decompiled firmware, **inferred** =
reasoning not yet tested.

This fills the `audio()` slot of the HeadUnit abstraction (`docs/specs/head-unit-abstraction.md`),
which is being built now. Volume and mute are not in this note; they already have their own
capability (`HeadUnit.volume()`).

**Scope: the QF platform, not one model.** The Sound app, `mcu_service` and the MCU audio
commands belong to the QF firmware stack (`com.qf.*`, `mcu_service`, `persist.sys.qf.*`).
Many head-unit brands ship that stack. The `audio()` implementation therefore belongs to the
QF platform unit (`QfHeadUnit`), and the K706 is one model of it. Within the platform, the
Sound app branches on the unit's **DSP type**. Section 3 says which parts hold on every QF
unit and which depend on the DSP type. The K706 is DSP type 0, the generic MCU path, and
everything marked **verified** was seen on it.

## 1. Answer

- **How the QF platform does it.** The QF Sound app (`com.qf.soundeffect`) shapes sound by
  sending short command frames to the MCU, through `mcu_service` `RPC_SetEQData`
  (transaction 18), from its own process. On the K706 this is **verified**. On other QF
  units it is **code**: the same APK sends the frames for every DSP type.
  - The frame commands are 0x80 (16-band EQ), 0x81 (balance/fader + loudness), 0x88 (bass),
    0x89 (surround), 0x8B (subwoofer) and 0x8C (time delay).
  - QF units with an AKM DSP (AK7738 or AK7604) also program that chip through the Sound
    app's JNI library. The K706 has none, so the AKM-only pages do nothing there.
- **Its exported AIDL service doesn't help.** `EQServer.requestSyncAmpState` writes an older
  EQ model that the DSP UI doesn't use. It never sends a frame. **code**
- **Recommended QF path.** Cart Dash calls `RPC_SetEQData` itself with the same frames.
  `mcu_service` has no permission check, and Cart Dash already reaches `android.qf.*` this way
  for volume. This covers DSP type 0 (the K706) now. AKM units need the extra DSP writes
  (section 3).
- **The cost of that path.** The Sound app's saved state and screen won't know about Cart
  Dash's changes. The Sound app replays its own saved frames whenever its process starts
  (boot). So Cart Dash must own the frames it sends and re-apply them after the vendor
  replay.

## 2. Capability interface

`HeadUnit.audio()` returns `HeadUnitAudio?`, with null meaning no sound settings. Inside it,
each feature is a nullable sub-object, so a unit offers only what it really has. This is the
same rule as the rest of the abstraction (Design 2). It replaces the earlier `AudioCapability`
sketch's `eq` / `fader` members. Volume, mute and channel stay outside this capability.

```dart
// apps/cart_dash/lib/src/head_unit/audio/head_unit_audio.dart (sketch, pure Dart)
abstract class HeadUnitAudio {
  /// What the settings reach: every source the unit plays (the QF MCU path), or
  /// only audio Android itself plays (audiofx). The UI says which.
  AudioScope get scope;              // allSources | androidMediaOnly

  /// Writes need the owner's opt-in ("Cart Dash controls sound").
  bool get writesConfirmed;          // false until the live tests below pass

  BandEq?        get eq        => null;
  BalanceFader?  get balance   => null;
  Loudness?      get loudness  => null;
  BassControl?   get bass      => null;

  /// Sends the whole profile (used at start-up and after a vendor replay).
  Future<void> apply(SoundProfile p);
}

abstract class BandEq {
  List<String> get bandLabels;       // UI labels; QF generic: 16 vendor label pairs
  double get minDb, maxDb, stepDb;   // QF generic: -12, +12, 2
  List<EqPreset> get presets;        // Cart Dash's own named curves
  Future<void> setGains(List<double> db);   // one call = one frame
}
abstract class BalanceFader {        // -1.0 (left / rear) .. 0 .. +1.0 (right / front)
  int get steps;                     // QF generic: 12 each side (AKM types: 7)
  Future<void> set({required double balance, required double fader});
}
abstract class Loudness { Future<void> setOn(bool on); }
abstract class BassControl {
  int get maxGain;                   // QF: 12
  List<int?> get centreHz;           // QF: [null(OFF),54,68,86,108,134,172,214]
  bool get hasRear, hasSubwoofer;
  Future<void> set(BassSettings s);
}
```

**Model vs. hardware (owner decision, 2026-10-26).** The UI and the saved settings never use
a unit's encoding. The EQ curve is stored hardware-neutral as dB at fixed reference
frequencies (ISO octave centres 31.5 Hz … 16 kHz). Each unit resamples that curve onto its own
bands (`BandEq.bandCentresHz`, or labels where the unit has no real centres) and quantises it
to its own steps. The same goes for the other settings:
- presets are Cart Dash curves of the same kind;
- balance and fader are −1..+1;
- bass is a gain plus a frequency in Hz.

`setGains` above is the unit-side call the translator makes, not what the UI or the settings
hold. So a saved sound carries over to another head unit as closely as that unit allows, and
a new unit only needs a translator.

`SoundProfile` is Cart Dash's own record of what it wants: the neutral curve, preset name,
balance, fader, loudness and bass. It is stored in `DashSettings` beside the other settings, never in
the vendor's prefs. A unit converts it to its own encoding. Surround levels, time delay,
subwoofer and the "bass filtering" sliders are left out for now. They stay vendor-owned until
a live test shows the MCU acts on them (section 5).

## 3. QF platform implementation (`QfHeadUnit.audio()`)

The capability lives on the QF platform unit, not on a model. A `QfModel` entry such as
`k706` adds no audio code. The unit chooses a **branch** from facts it reads at start-up,
the same ones the Sound app uses.

### 3.1 How the Sound app branches (all QF units, one APK)

All of this is **code**, from `QF_DSP.apk`.

- **UI family.** The app uses the DSP UI unless the unit is the "M18" client (`ro.qf.platform`
  7862 and client product `zhuotaida_1440x720`). That client gets the old bass/mid/treble UI,
  which drives `android.media.audiofx.Equalizer` on the sessions listed in
  `Settings.System audio_session_id`. The old-UI start-up code also has a condensed
  0x80/0x81 variant for 7731-platform units.
- **DSP type.** Read the last dotted field of `persist.sys.qf.mcu.version` and take its 2nd
  character. Digits are used as they are; letters map to 10 and up. The DSP type selects:

| DSP type | Sound app UI | What it writes |
|---|---|---|
| 0 (and other values not listed) | `DSPActivity`: 5 tabs | MCU frames only |
| 1 | `DSPActivity` without Surround sound, Bass filtering or the Loudness switch | MCU frames only (fewer of them) |
| 2 = AKM AK7738 | `AK7738DSPActivity`: 7 tabs, adding Stereo enhancement and Reverb | MCU frames **plus** AK7738 register writes through `libdsp-native-lib.so` (`DspJni`, `/dev/ak7738-dsp`) |
| 3 = AKM AK7604 | `AK7604DSPActivity`: 5 tabs, AKM variants | MCU frames **plus** AK7604 writes (`/dev/ak7604-dsp`) |

The K706 is type 0 (`…004121`). **verified**

### 3.2 What holds on every QF unit vs. what depends on the DSP type

**Platform-wide (every QF DSP-UI unit, from the shared code):**

- **Transport.** `mcu_service` / `android.qf.mcu.IMcuManager`, `RPC_SetEQData` = transaction
  18, no permission check. Byte 0 is the MCU command and the rest is payload. The UART frame
  is `FF FD FE len 01 cmd … xor FF`, and `RPC_GetEQData` returns fixed defaults. These live in
  `framework.jar` / `com.qf.framework`, not in the Sound app. **code**; **verified** on the K706.
- **Command ids.** 0x80 EQ, 0x81 balance + loudness, 0x88 bass, 0x89 surround, 0x8B subwoofer,
  0x8C delay. The AKM fragments send the same ids. The AKM tabs without an MCU counterpart
  (stereo enhancement, reverb) send no frame.
- **The EQ frame (0x80).** It is built by one fragment (`EQPage1BarFrag`) on every DSP type,
  so its layout is the same everywhere. That covers the 16 nibbles, the Q bits and the preset
  byte.
  - The bar count is 32, or 48 on client `shengpai` or with `persist.sys.max.eq.items=48`.
    With 48 bars each nibble averages three bars instead of two, so read the prop.
  - On AKM types the same fragment also sends a 15-band dB curve and the preset to the DSP
    through JNI.
- **Persistence and replay.** The Sound app's prefs are in `eq_save_data.xml`, and the
  `QFInitServer` start at boot creates its process, which replays every tab's saved frame.
- **AKM wake resync.** Only AKM units also re-sync on ACC wake (`sleep_state`).
- **The `EQServer` dead end.** On every DSP-UI unit, `EQServer.requestSyncAmpState` only
  touches the old model.

**Depends on the DSP type (or client):**

- **Balance scale.** 0–24 with centre 12 on types 0 and 1. 0–14 on AKM types
  (`BALANCE_SCALE_MAX` 14).
- **Which tabs and frames exist.** Type 1 has no surround, bass-filter or loudness controls.
  The AKM types add the stereo-enhancement and reverb pages.
- **Payload layouts of 0x88, 0x89, 0x8B and 0x8C on AKM types.** These are built by
  AKM-specific fragments; only the type-0 layouts are documented (k706.md). The AK7738
  "bass filtering" default is `0,170` instead of `12,0`, which points to a different range.
  Treat AKM layouts as unknown until read.
- **Whether the MCU frames are the whole story.** On type 0 they are. On AKM types the
  audible EQ is most likely the DSP's (**inferred**), so sending MCU frames alone would leave
  the AKM chip on the vendor's curve.

### 3.3 Branches in Cart Dash

- **`mcuGeneric` (types 0 and 1).** Gate: `mcu_service` exists, the DSP UI is in use (not the
  M18 client), and the type is not 2 or 3. Implemented as below. For type 1, leave
  `loudness` null and keep surround and filters out, mirroring the hidden tabs.
- **`akm7738` / `akm7604` (types 2 and 3).** `audio()` returns null for now. A later
  implementation would send the same MCU frames (with the 0–14 balance scale) **plus** the
  DSP writes, needing three things:
  - The AKM fragments must be read for the 0x88/0x89/0x8B/0x8C layouts.
  - A way to reach the DSP from Cart Dash: open `/dev/ak77xx-dsp` itself, or find out
    whether the vendor's JNI library can be loaded outside its own app. Both are unchecked.
    The device nodes are world-writable on the K706, but the K706 has no chip behind them.
  - An AKM unit to test on.
- **`legacyEq` (M18 client).** Null. That client's own UI uses audiofx, so the generic-Android
  fallback (section 4) would be the honest equivalent, but only for Android-played audio.
- **Not QF** (no `mcu_service`). Section 4.

The branch and DSP type go in `HeadUnitIdentity` / Settings › About next to the existing QF
props, so a report from another QF unit says which branch it took.

### 3.4 The `mcuGeneric` implementation

**Native side.** Add `QfAudioChannel.kt`, the same pattern as `QfVolumeChannel.kt`:

- Use the `Landroid/qf/` hidden-API exemption, then call
  `getSystemService("mcu_service").RPC_SetEQData(byte[])` by reflection.
- Its only method is `sendFrame(bytes)`. It rejects any frame whose first byte is not one of
  the six audio commands, or whose length is wrong (0x80: 12, 0x81: 4, 0x88: 4, 0x89: 6,
  0x8B: 2, 0x8C: 6). That keeps the channel from being a general raw-MCU pipe.
- There is no read call: `RPC_GetEQData` returns fixed defaults. **code**

**Encoding** is pure Dart in `qf_audio_frames.dart`, unit-tested against the frames seen live:

- **EQ (0x80).** 16 gains → nibbles. nibble = clamp(round((dB + 12) / 2), 0, 12), so 0 dB = 6.
  Band *n* goes in the low nibble of byte 1 + n/2 if *n* is even, the high nibble if odd.
  Bytes 9 and 10 = 0 (all bands at the default Q). Byte 11 = 0 ("User").
  - Test vectors: Standard `80 66 66 66 66 66 66 66 66 0 0 1`; Rock `80 98 56 76 89 56 98 89
    76 0 0 2`. With byte 11 set the same, the encoder must reproduce both exactly.
  - The 16 band labels are the vendor's UI label pairs (20/27 Hz … 17k/20k). Mark them
    approximate: which frequencies the MCU really applies is unknown.
- **Balance/fader + loudness (0x81).** X = 12 + round(balance × 12), giving 0..24 with left = 0.
  Byte 2 = 12 + round(fader × 12), where front = +1 = 24 and rear = 0. Byte 3 = loudness 0/1.
  Centre and loudness off is `81 0C 0C 00`.
- **Bass (0x88, later).** Front and rear bytes are gain | index << 4 | 0x80. The third byte
  carries the bass-filter nibbles. Cart Dash doesn't own those yet, so it must re-send the
  last values it knows. That is a reason to leave 0x88 vendor-owned until Cart Dash can own
  the whole frame.

**Ownership and persistence** (the vendor restore must not fight Cart Dash):

- **Off by default.** Cart Dash sends nothing until the owner turns on "Cart Dash controls
  sound". Until then the vendor app owns everything, as today.
- **Ownership is per frame.** Once on, Cart Dash owns 0x80 and 0x81 completely. The vendor
  keeps 0x88, 0x89, 0x8B and 0x8C. Each vendor tab sends only its own frame, so the two never
  split a frame.
- **When Cart Dash re-applies.** It sends its owned frames at each of these times:
  - when the app starts;
  - about 20 s and 60 s after boot, after the Sound app's own replay (**inferred** timing;
    live test 2 measures it);
  - after ACC wake, if live test 3 shows the MCU forgets.
- **What Cart Dash can't see.** It cannot see when the Sound app replays later (process
  restart, the owner using the Sound app). The prefs are private and the logcat line is not
  readable by an app.
  - Accept that. Show the profile as "applied at <time>" with a **Re-apply** button. Don't
    poll.
  - Optional later: if `/proc` shows other apps' pids on this build, watch
    `com.qf.soundeffect`'s pid and re-apply when it changes. Not checked.
- **The Sound app will be out of date.** It still shows its own saved values after Cart Dash
  changes things. The Cart Dash sound page says so in one line ("The unit's Sound app won't
  show these settings") and offers to open the Sound app for the tabs Cart Dash doesn't own.
- **Never write `eq_save_data.xml`.** Doing so needs root and would race the vendor app.
- **Turning it off** stops the sends. It does not restore the vendor state; the vendor
  replays its saved state on the next boot. Note this on the toggle. It could also tell the
  owner to open and close a vendor tab to push its frame now.

**Why not the vendor service.** On every DSP-UI QF unit `EQServer.requestSyncAmpState` stores bass,
mid and treble in the older `SoundEffectManager` model. That model reaches the MCU only when
the old non-DSP UI is active (only the M18 client). `registerClient` reports only that older
model. So binding the service would keep nothing in sync and change nothing. **code**

## 4. Generic Android fallback (`GenericAndroidHeadUnit.audio()`)

Use `android.media.audiofx` on the global output mix, session 0:

- **`Equalizer`.** Bands, centre frequencies, level range and built-in presets all come from
  the device (`getNumberOfBands`, `getCenterFreq`, `getBandLevelRange`, `getPresetName`).
- **`DynamicsProcessing`** (API 28+). Its pre-EQ gives more bands where the device supports it.
- **`BassBoost`** for `bass`, with strength only; no centre frequency or rear.
- **Loudness.** `LoudnessEnhancer` is a gain stage, not a loudness contour. Leave `loudness`
  null rather than mislabel it.
- **Balance/fader.** There is no public API for balance (the platform's `master_balance` is a
  hidden setting) and none for fader. Leave `balance` null.
- **Failure handling.** Session-0 effects are deprecated and some ROMs refuse them, or need
  `MODIFY_AUDIO_SETTINGS`. Creating one may throw. On failure, `audio()` (or that
  sub-object) is null. Effects must be re-created if the audio server restarts.
- **`scope` = `androidMediaOnly`.** These effects only process what Android itself plays.
  That includes Android-side A2DP sink audio on units whose Bluetooth audio is in Android.

**Not for QF units.** On the K706 the phone's Bluetooth audio goes through the external BT
module straight into the MCU's audio path (k706.md, "Bluetooth"), never through Android's
mixer. An audiofx EQ there would shape Cart Dash and Android apps but not the phone's music,
the main use. The MCU frames shape what the MCU outputs. Whether that includes the BT module
input is **inferred**; live test 1 checks it.

## 5. What the UI shows when a capability is missing

- **`audio()` is null** (Mac dev host, a unit with neither path): there is no Sound entry in
  Apps and no sound section in Settings. Nothing greyed out.
- **A null sub-object:** that section is hidden. On generic Android, for example, Balance/fader
  and Loudness don't appear and EQ shows the device's own bands.
- **`scope` = `androidMediaOnly`:** the page header says "Applies to audio this unit plays
  (not a phone connected by Bluetooth to the stereo)".
- **`writesConfirmed` = false:** the page is visible but read-only, showing "Not yet
  confirmed on this unit". The only control is "Open the unit's Sound app" where the unit
  has one (QF: `com.qf.soundeffect/.SoundActivity`). The owner flips it on after the live
  tests.
- **QF units:** the page links to the vendor Sound app for the vendor-owned tabs (surround,
  time delay, subwoofer, bass filtering), with a line saying Cart Dash doesn't control them.

## 6. Live tests for the owner

**Result, 2026-10-26 (owner):** in the vendor Sound app, switching EQ presets audibly changes
phone music played over Bluetooth through the external module. **verified** So frame 0x80 reaches
the amplifier path and shapes all sources, phone included. Still open: which of the other tabs
(balance was heard earlier, with L/R swapped by the cart's wiring; surround, bass, filters) have an
audible effect.


None of these have been run. Each one names the evidence that settles it. Watch with
`adb shell logcat -b all | grep -E "RPC_SetEQData|APP2MCU|control: 8"`.

1. **Which frames change the sound, and on which sources.** Play music from the phone over
   Bluetooth (the external module). In the vendor Sound app:
   - EQ: switch Standard ↔ Rock ↔ Classical, then drag a low bar and a high bar to the
     extremes.
   - Sound field setting: drag the dot to each corner, and toggle Loudness.
   - Bass Enhancement: front gain 12 with frequency 54 vs OFF.
   - Surround sound: switch it on and off.
   - Bass filtering: move both sliders end to end.

   For each, note whether the sound changes, and which UART ack (`control: 8x`) appears.
   Repeat one EQ change and one balance change with Android media playing (Cart Dash or
   YouTube). Settles: which frames the MCU acts on, and whether the MCU path covers the BT
   module.
2. **Boot replay and timing.** Reboot and start the logcat watch as soon as adb connects.
   Expect `RPC_SetEQData fromWhatPid=<Sound app pid>` lines in this order: 80, 8C, 89, 88, 8B,
   81, 88. Note how many seconds after boot they come. Settles the re-apply delay in section 3.
3. **Does the MCU keep EQ across ACC off/on?** Pick Rock and pan the balance hard left in the
   vendor app. Then turn ACC off long enough for the unit to sleep, and back on. Listen, and
   check logcat for any `RPC_SetEQData` at wake (code says none on this path). If the sound
   is back to flat or centred, Cart Dash must re-apply on wake.
4. **A third-party uid can write (the "one harmless command").** The MCU's current balance
   frame is `81 0C 0C 00`: centre, loudness off, the last one logged on 2026-10-27. Re-send
   exactly that from a debug build of Cart Dash, so nothing audible changes. Expect the log
   line with Cart Dash's pid and a `control: 81` ack.
   - Shell equivalent (root uid, so it proves less):
     `adb shell service call mcu_service 18 i32 4 i32 0x000c0c81`. That is a byte array of
     length 4 (`81 0c 0c 00`, little-endian in one int).
   - Check the current state first. If the vendor's saved balance or loudness has changed
     since, build the frame from the saved `eq_page4_balance_data_value` and loudness so it
     stays a no-op.

## 7. Open questions

- Should the first slice be EQ + balance/fader + loudness only (frames 0x80/0x81), with bass,
  surround, delay and filters left in the vendor app? This note assumes yes.
- Does the MCU use byte 11 (the preset index) of the EQ frame on its own, or only the
  nibbles? Live test 1 with a hand-built frame would show it. Until then Cart Dash sends 0
  ("User") with its own curve.
- Cart Dash presets: its own named curves (Flat, Bass+, Voice, …), not copies of the vendor
  presets.

## 8. First slice as built (2026-10-27)

Branch `eq-build`. Nothing was installed on the unit and no frame was sent.

**Model** (`lib/src/head_unit/audio/sound_profile.dart`, pure Dart). `SoundProfile` holds:

- the curve: dB at the 10 ISO octave centres 31.5 Hz … 16 kHz, clamped to ±12;
- the preset name;
- balance and fader, −1..+1, right and front positive;
- loudness.

It is saved in `DashSettings` (`settings.v1` → `sound: {control, curveDb, preset, balance,
fader, loudness}`) next to the off-by-default `soundControl` switch. Between reference points
the curve is linear in log frequency, and beyond either end it holds the end value.

Cart Dash presets (curves of the same kind):

- **Flat**: all 0.
- **Bass+**: +6/+6/+4/+2 dB up to 250 Hz.
- **Treble+**: +1/+3/+5/+6 dB from 2 kHz up.
- **Voice**: lows trimmed, 1–4 kHz lifted.
- **Outdoor**: a loudness-style smile for low volume in an open cart. This is a curve, not the
  unit's loudness switch.

Moving a handle by hand makes the curve "Custom", unless it lands back on a preset's curve.

**Capability** (`head_unit_audio.dart`). `HeadUnit.audio()` returns a `HeadUnitAudio?` with
these members:

- `scope`;
- `branch`;
- `eq`, an `EqBands` descriptor: the unit's band centres and labels, its range and step, an
  "approximate centres" flag, and a `fit` function that previews what the unit will play;
- `balance`, a `BalanceFader` descriptor;
- `hasLoudness`;
- `apply(profile, {force})`.

The sketch's per-feature setters (`setGains`, `set`, `setOn`) were folded into one `apply`.
The QF unit sends whole frames anyway. `writesConfirmed` became the owner's
`soundControl` switch, which is off by default.

**QF `mcuGeneric`** (`qf_audio.dart`). `QfHeadUnit.audio()` chooses from the identity
HeadUnitChannel already reads:

- `mcu_service`, not the M18 client, and DSP type 0 or 1 → `QfHeadUnitAudio`.
- AKM types, the M18 client, a missing MCU version, or no `mcu_service` → null.

How a profile becomes frames:

- **The 16 bands.** Each nibble's nominal centre is the middle label of the three vendor
  bars it covers: 23.5, 37, 60, 95, 150, 235, 375, 600, 950, 1.5k, 2.35k, 3.75k, 6k, 9.5k, 14k
  and 18.5k Hz. They are marked approximate.
- **Quantising.** nibble = clamp(round(6 + dB/2), 0, 12).
- **0x80.** The 16 nibbles, then Q bits 0 and preset byte 0 ("User").
- **0x81.** `[81, 12 + round(balance·12), 12 + round(fader·12), loudness]`. On DSP type 1 the
  loudness bit is always 0, and the switch is hidden.
- **Repeats.** A frame identical to the last one sent is skipped, unless the send is forced.

Encoding examples (all in `test/sound_test.dart`):

- Flat → `80 66 66 66 66 66 66 66 66 00 00 00`, centre → `81 0c 0c 00`.
- Bass+ → nibbles 9 9 9 8 8 7 6 6 6 6 6 6 6 6 6 6 → `80 99 89 78 66 66 66 66 66 00 00 00`.
- The encoder reproduces the frames logged on the K706:
  - Standard: `80 66 … 00 00 01`.
  - Rock: the vendor's first 32 bars through the vendor nibble rule → `80 98 56 76 89 56 98
    89 76 00 00 02`.
  - Balance: `81 18 0b 00` and `81 00 09 00`.

**Native** (`QfAudioChannel.kt`, `cartdash/qfaudio`). The only method is
`sendFrame{frame}`:

- It accepts exactly two frames:
  - `0x80`: 12 bytes, nibbles ≤ 12, Q bytes 0, preset byte 0.
  - `0x81`: 4 bytes, 0..24, 0..24, 0/1.
- It refuses everything else before touching the MCU service. The Dart side
  (`qfAudioFrameProblem`) applies the same rule first.
- It calls `getSystemService("mcu_service").RPC_SetEQData(byte[])` by reflection, through
  the firmware's `android.qf.mcu.McuManager`.
- The `Landroid/qf/` hidden-API exemption moved to `QfHiddenApi.kt`, which the volume channel
  now shares.

**Sync** (`sound_sync.dart`, created in main.dart from `unit.audio()`):

- Nothing is sent while the switch is off.
- Turning it on sends the whole profile.
- Edits go out at most once per 150 ms, and the last edit always goes out.
- At start the profile is sent once now, and again at 20 s and 60 s, to land after the vendor
  Sound app's boot replay. Live test 2 should confirm or adjust those times.
- Re-apply forces a send.

**UI** (`sound_page.dart`, Settings › Sound). The entry shows only when the unit has
`audio()`. The page has, in order:

- the switch, with the "out-of-date values" note;
- a status line (off, sent at, or the error) with Re-apply;
- a scope line;
- the preset chips;
- the EQ editor: the 10 neutral handles, drawn over the unit's own bands as bars showing what
  it will play;
- a line stating the unit's band count and step;
- the balance/fader pad, with Centre;
- the loudness switch.

The EQ editor and the pad take a drag from the first touch, so the page scrolls on its text,
chips and margins rather than on those two controls. Day and night use the palette, and
nothing animates (reduced motion is moot).

**Not done in this slice:**

- **Generic Android.** `audio()` is null. An audiofx session-0 EQ only reaches
  Android-played audio and some ROMs refuse it; worth it only when a non-QF unit needs it.
- **Mac dev host.** `SimHeadUnitAudio`: QF-shaped, sends nothing.
- **Vendor-owned settings.** Bass, surround, subwoofer, delay and filters stay the vendor
  app's.
- **ACC wake.** No re-apply on wake until live test 3 says it is needed.

## 9. Rework after the first install (2026-10-27, owner feedback)

Branch `eq-build`, rebased onto `feature/live-data`. It changes three things from section 8.

**No on/off switch.** The owner's words: "the button to turn it on is dumb". On QF mcuGeneric
units Cart Dash always owns the 0x80 and 0x81 frames.

- `SoundSync` sends the saved profile at start, and again at 20 s and 60 s (after the
  vendor's boot replay).
- It sends again on every edit (throttled to 150 ms) and on Re-apply.
- `DashSettings` no longer has `soundControl`. It saves `sound: {curveDb, preset, balance,
  fader, loudness}`.
- A first-slice save that still has `control` (true or false) loads as before; the flag is
  ignored and dropped on the next save.
- The page keeps a one-line note: "The unit's own Sound app won't show these settings."

**Sound is its own app** (`builtin.sound`, `SoundPane` in `sound_page.dart`), not a Settings
page.

- It is registered last in `builtInApps()`. An owner's saved order puts a new built-in last
  anyway.
- Three places open it:
  - a **Sound** button in the Media pane header;
  - its tile in the Apps grid;
  - Settings › Sound, which opens the app; its value shows the preset.
- All three are absent when the unit has no `audio()`. The registry entry still exists and
  stays enabled, so opening it directly shows "no sound settings" rather than failing.
- **Width.** A `TODO(focus-layout)` in `builtins.dart` marks where the full-width flag goes
  once the focus layout lands. `SoundPane` already has a wide layout from 800 px
  (`kSoundWideFrom`).

**One screen, no scrolling, no accidental moves.** The layout is a Column with nothing
scrollable. From the top:

- header with Re-apply;
- the status line;
- the scope and stale-values line;
- the presets as one segmented row;
- **the EQ graph, which takes all the height left over**;
- a bottom strip with the balance/fader pad on the left, and the balance read-out, Centre
  and Loudness beside it.

The strip is 196 px high in today's 512 × 636 pane and 228 px in the wide one. Tests check
that every control lies inside the pane at both 512 and 1000 px wide, and that there is no
`Scrollable` in the whole app at 1280 × 720.

How the controls respond to touch:

- **EQ handles** respond only to a **vertical** drag that **starts within 32 px of a handle**
  (`kHandleHitRadius`). The recognizer does not take part at all otherwise, so a drag that
  starts anywhere else in the graph changes nothing.
- **A tap in the graph** selects the nearest band without changing it. The read-out then
  shows "125 Hz +4 dB" with − and + buttons that step that band by 1 dB. This is also the
  accessible way to edit.
- **The balance puck** moves only by a drag that starts on it (32 px) or by a deliberate tap,
  which places it. A drag that starts anywhere else on the pad does nothing.

Goldens:

- `test/goldens/sound_app_day.png` and `sound_app_night.png`: the whole app at 1280 × 720,
  in today's 512 px pane.
- `test/goldens/sound_app_wide_day.png` and `sound_app_wide_night.png`: the pane alone at
  1000 × 636, the focus layout's size.

