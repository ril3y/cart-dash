# Head unit audio: Cart Dash's own EQ, balance/fader, loudness and bass

**Status:** DESIGN, 2026-10-27. This is reverse engineering plus a design note; there is no
app code yet. Everything on the unit was read-only: pulled APKs, prefs, getprop, dumpsys and
logcat. No sound setting was changed.

The facts and frame layouts are in `docs/head-units/k706.md` (audio section, "Sound settings
on the generic path", and the corrected "EQ from a third-party app"). Tags as there:
**verified** = seen on the unit, **code** = read in the decompiled firmware, **inferred** =
reasoning not yet tested.

This fills the `audio()` slot of the HeadUnit abstraction (`docs/specs/head-unit-abstraction.md`),
which is being built now. Volume and mute are not in this note; they already have their own
capability (`HeadUnit.volume()`).

## 1. Answer

- **How the unit does it.** The QF Sound app (`com.qf.soundeffect`) shapes sound on this unit
  by sending short command frames to the MCU, through `mcu_service` `RPC_SetEQData`
  (transaction 18), from its own process. **verified**
  - The frame commands are 0x80 (16-band EQ), 0x81 (balance/fader + loudness), 0x88 (bass),
    0x89 (surround), 0x8B (subwoofer) and 0x8C (time delay).
  - No AKM DSP is fitted, so the app's AKM-only pages do nothing here.
- **Its exported AIDL service doesn't help.** `EQServer.requestSyncAmpState` writes an older
  EQ model that this unit's UI no longer uses. It never sends a frame. **code**
- **Recommended K706 path.** Cart Dash calls `RPC_SetEQData` itself with the same frames.
  `mcu_service` has no permission check, and Cart Dash already reaches `android.qf.*` this way
  for volume.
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
  /// What the settings reach: every source the unit plays (the K706 MCU), or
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
  List<String> get bandLabels;       // UI labels; K706: 16 vendor label pairs
  double get minDb, maxDb, stepDb;   // K706: -12, +12, 2
  List<EqPreset> get presets;        // Cart Dash's own named curves
  Future<void> setGains(List<double> db);   // one call = one frame
}
abstract class BalanceFader {        // -1.0 (left / rear) .. 0 .. +1.0 (right / front)
  int get steps;                     // K706: 12 each side
  Future<void> set({required double balance, required double fader});
}
abstract class Loudness { Future<void> setOn(bool on); }
abstract class BassControl {
  int get maxGain;                   // K706: 12
  List<int?> get centreHz;           // K706: [null(OFF),54,68,86,108,134,172,214]
  bool get hasRear, hasSubwoofer;
  Future<void> set(BassSettings s);
}
```

`SoundProfile` is Cart Dash's own record of what it wants: gains, preset name, balance,
fader, loudness and bass. It is stored in `DashSettings` beside the other settings, never in
the vendor's prefs. A unit converts it to its own encoding. Surround levels, time delay,
subwoofer and the "bass filtering" sliders are left out for now. They stay vendor-owned until
a live test shows the MCU acts on them (section 5).

## 3. QF / K706 implementation (`QfHeadUnit.audio()`)

**Gate.** Offer the capability only on the QF platform's generic DSP path: the 2nd character
of the last field of `persist.sys.qf.mcu.version` is not 2 or 3 (that is, no AKM DSP), and
`mcu_service` exists. The AKM variants take the JNI path in the Sound app and would need
their own implementation; return null for them until one exists.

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

**Why not the vendor service.** On this unit `EQServer.requestSyncAmpState` stores bass,
mid and treble in the older `SoundEffectManager` model. That model reaches the MCU only when
the old non-DSP UI is active, which it isn't here. `registerClient` reports only that older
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
