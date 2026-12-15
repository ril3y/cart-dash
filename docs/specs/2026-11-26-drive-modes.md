# Drive modes (Chill / Standard / Sport / Ludicrous): options, findings, plan

> **Status: partly built, off by default.** Last checked against code: 2026-12-14, `feature/live-data` at `b3c5d7c`.
> - Built: the read-only launch capture, the guarded mode writer, the parked-test probe and the pedal offset (sections 12–14). Three write paths, each compiled in only with `CARTDASH_CONTROLLER_WRITES`:
>   - drive modes (presets and a baseline restore) from the Controller app;
>   - the parked-test probe (section 13), an operator command, which also needs `CARTDASH_PROBE_TEST`;
>   - the pedal offset (section 14), an operator command on the same file, which also needs `CARTDASH_PROBE_TEST`. Section 10's "only from the mode selector" predates it.
> - The current inventory of every write path is `docs/safety.md`.
> - "Nothing has been written to the controller" below dates from 2026-11-26 and is out of date. The owner reports that, later and with the owner present, the parked-test probe and real Chill and Sport drives were run (an owner record, not something the code shows). Their results are not written up in this doc yet.

**Status (2026-11-26):**

- **Design, revision 3** (Codex r3: "acceptable to start write-path development, disabled by default"; not approval for live writes, the parked test or the candidate tunes). Revised after Codex's reviews: `.claude/reviews/2026-11-26-drive-modes-review.txt` (verdict "revise before implementing the write-enabled path; read-only logging can proceed") and `.claude/reviews/2026-11-26-drive-modes-r2-launch-review.txt` (baseline provenance, proof of reset, explicit policy; recorder lifecycle findings C1–C3).
- **Nothing has been written to the controller.**
- The read-only launch capture (section 8, step 1) is built.

Owner decisions are dated 2026-11-26.

## 1. Why

The owner reports two things:

- A lag at the low end of the throttle.
- Wanting selectable modes, like Tesla's Chill and Sport.

The cart is driven only on a private island, never on public streets.

## 2. Owner decisions (2026-11-26)

- Design the modes: **yes**.
- **Sport top speed 30 mph** (private island; the owner's choice).
  - Separately, the 30 mph capability of the tyres, brakes, steering and drivetrain is **not verified** (section 7).
- **Writes go to RAM only for now.** There is no EEPROM save.
  - Persisting modes is a later decision (section 9).
- Document every option, and what is and isn't known, before building.
- The design and the code both go to Codex for review.

## 3. The controller and how it is tuned

- **Controller:** a Tercel motor controller (firmware table TFW-P0301), talked to over the EXCAR FTDI cable.
- **Our tools are read-only by construction.** The read opcode allowlist is exactly {C0, 01, 04} (`packages/excar_protocol/assets/opcode_whitelist.json`; C8 is refused and the bridge self-test checks it). WRITEVAR and WRITEMEM (E3/E4/F0, 02/05) cannot be built through it. *(Corrected 2026-12-14: this line used to list C8.)*
  - The one exception is the reviewed tuning write of sections 10–14: WRITEMEM_EX (0x05) to the targets in `kTuningTargets` only, compiled in only with `CARTDASH_CONTROLLER_WRITES`.
- **How the vendor tool writes** (ICONLive / ExCarLIVE, decompiled; paths are under `bintelli-excar/reversing/decompiled/ilspy/iconlive/TERCEL_LIVE_V13/`):
  - **An ordinary write** (`FmstrProtocol.cs:314-339`) is `McbWriteVar` to the parameter's RAM address, then `McbReadVar`. It writes no checksum and no dirty flag.
  - **The EEPROM save is a separate control-register command.** `StoreEEReqFunc` (`InfoProcess.cs:2274-2282`) writes 1 to `InterfaceParameterRetain`, and `FmstrStoreParValueToEE` (274-302) polls for 0xAA. It does not write each parameter's `ee_addr`. **That register stays unreachable.**
  - **Vendor bug, do not copy:** the read-confirm helper reports success when the read-back *differs* (`FmstrProtocol.cs:326-328`). The EEPROM helper can also return success after polling runs out. Our writer must raise on a mismatch and on a timeout.
- **`InterfaceParameterRetain`:**
  - The table says 0 = not kept across power-downs, and 1 = save to EEPROM now. It also mentions automatic storing.
  - It read 0 in the 17 October dump.
  - It is **read as a precondition**: anything but the expected value blocks writes. It is never changed.
- **Boot-validity flags exist.** `DirtyFlag0:3` and others hold 0xA5A5, which is checked at power-up to decide whether EEPROM is loaded. No ordinary-write path we inspected touches them; they stay unreachable.
- **What the evidence supports:** a RAM-only write is *intended* to last until the controller resets.
- **What it does not prove:**
  - that key-off actually resets the controller's logic supply;
  - that the firmware reads each value live rather than caching it;
  - that there are no firmware-side deferred or shutdown saves.

  The parked test (section 8, step 2) has to show each of these.
- **Access levels:** the table's "auth" levels (0 Admin … 3 Engineer) are probably enforced only by the app's login. **Unverified.**

## 4. Speed mode and torque mode

`ControlMode` = 2 (**SPEED**) today; 1 is **TORQUE**.

- **Speed mode:** the pedal sets a *speed* target, which the controller shapes with ramps and filters. It then applies torque, within limits, to follow it.
- **Torque mode:** the pedal sets a *torque* request, like a car's accelerator. The resulting speed depends on the load.
- **What we don't know about this firmware's torque mode:**
  - whether torque mode is more immediate here (it may filter or limit commands too);
  - how it creeps, holds on slopes, coasts and regens.

  Speed mode also cannot guarantee holding on a hill, under torque, voltage or brake limits.
- **Decision: `ControlMode` is not changed in this work.** Torque mode is a separate, later question.

## 5. Settings involved (values from the 17 October dump; a parked snapshot, not proven factory defaults)

The four proposed tuning targets are signed Word16 fields; some other rows below are UWord16. The raw value is the scaled value × 100 for %, × 1000 for s, and × `RpmScale` for rpm. `RpmScale` was 1 in this dump; read it, don't assume it.

| Parameter | Observed | Raw | Range (vendor) | Role |
|---|---|---|---|---|
| `ThroMap1` | 10 % | 1000 | 0–100 % | Throttle-curve point near ¼. The vendor text mixes "¼" and "½"; exact pedal geometry is **unknown**. |
| `ThroMap` | 35 % | 3500 | 0–100 % | Throttle-curve point at ½. |
| `ThroDeadband` / `ThroMax` | 0.5 / 3.4 V | | 0–5 V | Calibration. **Not changed.** |
| `ThroOffset` | 0 % | | 0–100 % | **Not changed.** |
| `SpdRefLowAccTime` | 3.0 s | 3000 | 0.1–30 s | "Fwd Acc Partial", which the EXCAR table names "FRD Accel Rate". It is shown in SIMPLE mode (section 6). |
| `SpdRefFullAccTimeLS` / `HS` | 4.0 / 9.0 s | | 0.1–30 s | The app only shows these in COMPLEX mode. |
| `SpdRefResponseMode` | 0 SIMPLE | | 0/1 | |
| `SpeedRefRampFilterEnable`, `Fast/SoftDriveFilterGain` | 2 E_CURVE, 0.294 / 0.033 | | | Shaping. **Not changed.** |
| `SpdRefThroOffDrvTorqBuildTime` | 500 ms | | | Group "Restraint", vendor note "Reserved". **Removed from the plan** (review 3). |
| `FwdSpeedLimit` | 5341 rpm (≈25.5 mph) | 5341 | up to 7200 rpm | Forward speed cap. 30 mph ≈ 6271 rpm (gear 14.2, tyre 0.58 m). This is a motor-speed limit, not a guarantee of vehicle speed. |
| `InterfaceParameterRetain` | 0 | | | Precondition only, never written. |

**Throttle lag, a hypothesis** to be checked with the launch capture:

- the soft curve (10 % / 35 %), plus
- the ramp and filters of speed mode.

Settings alone cannot rule out a sensor, wiring, input-filter or mechanical cause.

## 6. Open question: what sets the full-throttle ramp in SIMPLE mode?

**Unresolved.** The app shows `SpdRefFullAccTimeLS/HS` only in COMPLEX mode (`InfoProcess.cs:864-874`, `is_display`). `SpdRefLowAccTime` stays visible in SIMPLE mode, so it is a plausible SIMPLE input too.

The competing hypotheses:

- 3 s, 4 s or 9 s;
- each normalised either to `FwdSpeedLimit` or to the motor's maximum speed;
- E_CURVE, the acceleration-rate limits (`SAccRateLow/HighLimit`) and throttle filtering also shape the speed command.

We have no firmware image, so the app cannot settle this.

**The read-only launch capture** (section 8, step 1) records:

- the pedal voltage and the throttle opening;
- `SpeedRef` and `SpeedRefRampOut`;
- motor speed;
- torque and the torque references;
- pack voltage and current;
- the derate and torque-limit percentages;
- low-speed mode and direction.

Every value carries its read age. The reads in one cycle happen one after another, so they are not a simultaneous sample.

It may narrow the hypotheses. It is not promised to separate them. **We will not scan firmware memory with READMEM.** That opcode being allowed is no assurance that an address is safe to read.

### 6a. First driving capture (2026-11-26 13:22, fully charged, 4 min 15 s)

Capture: `files/launch_capture-20261126-132222-f7a70fc0.jsonl`, 1670 records, about 7 Hz. 15,698 exchanges with no errors. The tune was the same as the October dump.

- **The speed-command ramp is one rate in SIMPLE mode: 1780 rpm/s,** the same at partial and full throttle, in four separate pulls (1776–1788 rpm/s).
  - That is 5341 rpm / 3.00 s, which fits `SpdRefLowAccTime` (3.0 s) over `FwdSpeedLimit` to within 0.3 %.
  - The alternative, 7200 rpm / 4.04 s (`SpdRefFullAccTimeLS` over the motor's maximum speed), fits to about 1 %.
  - 9 s is ruled out.
  - The app showing only the partial time in SIMPLE mode also points to the 3.0 s reading. It is still a hypothesis until a parameter is changed and the slope follows.
- **At full throttle the ramp is not the limit.** The ramp reaches the cap in about 3 s; the motor takes about 17 s to reach 5341 rpm, roughly 640 rpm/s early on and tapering.
  - During every hard pull the pack current sits near 210 A at about 43 V (≈ 9.1 kW, 95 % of the 9.6 kW pack-power limit).
  - `BatUNVDegradeCoeff` falls to 67–86 %: the low-voltage derate cuts torque even on a full pack.
  - `FinalTorqueRef` is only about 34–36 % through most of each pull.
  - **So faster ramps would change little at full throttle on this pack.** Battery power and sag decide it.
- **The low end is the throttle curve and the dead band.**
  - The pedal rests at 0.15–0.16 V and does nothing until 0.5 V, about 10 % of its travel.
  - Then 0.72 V gives 5 % opening (a target of about 245 rpm, roughly 1.2 mph), 1.40 V gives 21 %, 1.95 V gives 35 % (half travel, `ThroMap`), 2.54 V gives 61 %, and 2.92 V gives 79 %.
  - In speed mode a light pedal asks for a crawl speed, so the cart creeps until the pedal goes past about half.
  - Torque itself responds within about 0.3–0.5 s of a firm press.
- **Implication for the modes:** the throttle curve (`ThroMap1`/`ThroMap`) is the lever for the low-end feel. `SpdRefLowAccTime` matters for part-throttle response. Neither will make full-throttle launches much quicker. 30 mph would need power the pack does not deliver: today it takes about 17 s to reach 25 mph at full throttle.

## 7. The modes: candidate values (not approved)

Only two quantities change:

- the curve pair (`ThroMap1`, `ThroMap`);
- the partial-throttle time (`SpdRefLowAccTime`).

Sport and Ludicrous also raise `FwdSpeedLimit`. LS/HS change only once section 6 says they matter.

Each mode is an **exact vector**, not a range:

| | Chill | Standard | Sport | Ludicrous |
|---|---|---|---|---|
| `ThroMap1` / `ThroMap` | 6 / 25 % | **recorded baseline** | 30 / 60 % | 40 / 70 % |
| `SpdRefLowAccTime` | 4.5 s | **recorded baseline** | 1.5 s | 0.8 s |
| `FwdSpeedLimit` | recorded baseline | **recorded baseline** | 6271 rpm | 6271 rpm |

**"Standard" is a recorded baseline,** not the October constants (a dealer re-tune would differ). It is also not whatever is read at a connect: after Sport is applied, an app restart or a USB reconnect without a controller reset would read Sport.

- **What a baseline is:** stored with the controller identity it belongs to (the GETINFO board info plus the identity words read at fixed addresses, the table name and the scales), with its provenance recorded.
- **Policy revision (2026-11-26, after Codex's write-path reviews): commissioning by pinned reference, not by reset evidence.** A baseline may be commissioned when the controller holds exactly a pinned reference tune that was read independently before any write (section 12). This defines "Standard = this known, observed tune" for this cart. It is **not** evidence of a reset or of a factory tune, and the reset requirement below is not claimed to be met. A baseline from reset evidence (section 8, step 2c) remains the way to re-establish Standard if the controller ever holds anything else.
- **It survives app restarts and reconnects.** It is re-established only from a verified controller reset.
- **No valid baseline for this identity:** baseline Unknown, and writes are blocked.
- **A connect reads a vector that matches no known mode:** it is shown as "Unknown tune". It is never reset, and never widens the writer's bounds.
- **Chill keeps the baseline's `FwdSpeedLimit`.** A Chill vector depends on a valid baseline.

**Unchanged in every mode:**

- calibration (dead band, max, offset);
- control mode;
- current tables (phase current: 350 A at low rpm, 132.2 A at 6000 rpm);
- pack DC limits (250 A, 9.6 kW);
- brake, regen and creep parameters;
- low-voltage and temperature derates;
- port assignments;
- motor parameters;
- EEPROM and control registers.

A different speed demand and throttle curve can still change how the cart slows when you lift off. Lift-off, reverse and low-speed mode get tested before any mode is trusted.

**Hypotheses, not findings:**

- the cart may not reach 30 mph: above about 14 mph the motor is past its base speed, and current behaviour above 6000 rpm isn't established;
- the flooded pack sags more under faster launches, so "Low voltage" alerts come sooner.
- **Missing source:** the ≈42 V / 290 A sag (from Cart Dash's 2026-11-26 trip log: the battery voltage and current signals, trip 158) needs its own timestamped capture before it is treated as observed. The capture provides that.

**At 30 mph the kinetic energy is 1.44× that at 25 mph,** at the same mass. The brake settings being unchanged says nothing about stopping distance.

**Low-speed mode (input 2): not in this design.** Switching it from a relay is a real control action. Its wiring, polarity and active state are unmapped, and a valet mode built on it would not be an enforced safety mode.

## 8. Plan

1. **Read-only launch capture. Built** (revised after Codex's review 2, findings C1–C3).
   - **To request one capture:** `adb shell touch /data/data/com.ril3y.cartdash.cart_dash/files/launch_capture.on`.
     - The controller source checks for it about once a second, between poll cycles; no key cycle is needed.
     - It consumes the request, reads a header, then adds the launch reads to the fast lane.
     - When the capture ends, the reads go back to the normal plan at the next cycle boundary, with no reconnect.
   - **How a capture ends:** after 15 minutes, at 8 MB, on `touch .../files/launch_capture.stop`, or when the link drops.
   - **The file:** each capture is its own `files/launch_capture-<yyyyMMdd-HHmmss>.jsonl`; the newest five are kept. An app restart neither restarts nor overwrites a capture.
   - **The header:** controller identity, table, scales, units, poll period, the pack-current sign convention, and a read-only snapshot of the tune (`LaunchCapture.headerParams`, including `InterfaceParameterRetain`).
   - **Each record:**
     - wall time and monotonic time;
     - how long the cycle took;
     - per variable: value, raw, and when its read was requested and completed;
     - for a value that isn't fresh: its status and note, plus the newest raw sample even if the gates rejected it.
   - **Pack current is the controller's own:** DCCurrent keeps the controller's sign and is not the dashboard's `pack.current`.
   - **The end line** carries the record count, the duration and the link counters.
   - **Load:** with the direction inputs promoted, the launch plan is 8 fast blocks and 82 data bytes, against 3 and 28 (Codex's r3 probe; derived from the current plan, not frozen). 10 Hz is a target, not demonstrated. Each record has:
     - `cms`, the poll time;
     - `pms`, the whole previous step: masks, publishing and the file write.
   - **Header read:** normal polling pauses while the header is read (verified, bulk lane); `headerReadMs` in the header shows for how long.
   - **Read ages:** they bracket the host's memory-read transaction, not the controller's own sampling instant.
   - **The end line's link counters** are deltas over the capture.
   - **Spike filters:** starting or ending a capture keeps the dashboard's plausibility history for every shared variable (`ExcarPoller.reconfigure`); only new names start cold.
   - **What the owner does:** 3 or 4 launches each at gentle, half and full throttle, plus one lift-off.
   - It writes nothing to the controller (section 6).
2. **Parked RAM test, one parameter** (only after the write design has passed a second review). It must separately show three things:
   - (a) the exact raw read-back;
   - (b) a change in behaviour: with the wheels raised, or at walking pace in a controlled space;
   - (c) the value back to baseline after a *verified* controller reset. The verification needs independent reset evidence:
     - **a trustworthy reset marker:** a RAM counter or flag the firmware restarts at power-up, to be found read-only by comparing captures across key cycles;
     - **or an established removal of the controller's logic power,** long enough to discharge.

     The link going quiet and then re-identifying is **not** proof: a USB or link failure looks the same while RAM persists. With neither kind of evidence, the test is labelled inconclusive. Even a pass shows only that this parameter and this power cycle reset; it does not prove every key-off resets the controller, or that every field is non-persistent.

   If anything unexpected happens, restore the observed baseline under the same interlocks.
3. **Mode selector** (section 10 rules), after step 2 passes.
4. **Codex review** of every change. Writes stay compiled out until reviewed.
5. **Later: persistence** (section 9).

## 9. Persisting modes (later)

- **Option A:** Cart Dash re-applies the chosen mode at key-on, RAM only.
  - It can **not** promise that an app crash restores factory settings. RAM changes stay until the controller actually resets, and an interrupted batch can leave a mixed vector.
- **Option B:** the EEPROM save (`InterfaceParameterRetain`). Not planned.
- If B is ever wanted, back up every retained parameter first.

## 10. The write design (needed before any write code)

**Policy (fixed; changing any of it needs a new review):**

- **The writable set is exactly five names:** `ThroMap1`, `ThroMap`, `SpdRefLowAccTime` and `FwdSpeedLimit` for the modes, plus `ThroOffset` (0–5 %) for the pedal offset of section 14. The code's list is `kTuningTargets` in `packages/excar_protocol/lib/src/tuning_write.dart`. *(Corrected 2026-12-14: this said four; `ThroOffset` was added with section 14.)*
- **Only the exact mode vectors in section 7,** plus a restore of the recorded baseline. No freely chosen targets. (A batch of single writes necessarily passes through intermediate vectors; section 10's ordering and states handle those.)
- **`FwdSpeedLimit` is capped at 6271 rpm.**
- **Writes only from the mode selector,** with a confirmed intent from the owner.
  - **The only exception is the parked-test probe (section 13).** It is exactly the vector 1000/3600/3000/5341 and its exact restore to the reference tune, triggered by a one-shot operator command bound to a session token. It requires the neutral direction inputs. It is built in only with `CARTDASH_CONTROLLER_WRITES` **and** `CARTDASH_PROBE_TEST`, never from the UI. It does not broaden the mode writer.
- **Nothing writes in the background.** No automatic re-apply at key-on or reconnect; option A of section 9 needs a separate review.
- **The default build is read-only.** The writer is compiled out unless the reviewed write feature is enabled, and even then the serial link's opcode enforcement stays in place for everything else.
- **`InterfaceParameterRetain`** must read the expected value (0) in the current controller session before any write batch. Its address, the `DirtyFlag*` registers and every other control register are structurally excluded: they are not in the writer's parameter list and cannot be named.

**Writer:**

- A dedicated writer bound to one supported identity:
  - firmware table TFW-P0301;
  - the GETINFO board info (protocol version, configuration flags, bus width);
  - the identity words read separately at fixed addresses (frame, configuration, software, motor and firmware IDs and versions);
  - the expected scales.
- It has a fixed, typed parameter list: name, RAM address, width, signedness, raw minimum and maximum.
- No generic or arbitrary-address write API. The normal driver and serial-link opcode enforcement stay as they are; a build flag must not turn a `SerialLink` into an unrestricted writer.
- It rejects overflow, non-finite input, unexpected units, and any change in scale or identity.

**Interlocks, re-checked before every frame, including rollback:**

- fresh telemetry, younger than one fast cycle: measured from the first interlock sample's request to the moment the frame is dispatched (section 12);
- raw signed motor speed of 0 (forward and reverse), stable for at least 2 s;
- the pedal released (throttle switch off and opening 0);
- park brake on, or a positive brake signal, as each is actually readable on this cart;
- no active fault;
- the same controller session, with no key transition since the interlock was checked.

If any of these can't be read reliably, the operation is refused. **Residual risk:** the pedal could move between the check and a write. The first tests stay parked and controlled.

**Sequencing:**

- Writes go one at a time, and every reply is matched to its request.
- **Throttle maps keep `ThroOffset` ≤ `ThroMap1` ≤ `ThroMap` ≤ 100 %** at every intermediate step and every rollback step.
  - For any transition, compute a write order that satisfies this, rather than assuming the new curve is higher or lower: when one point moves up and the other down, which goes first depends on the values.
  - If no single-write order keeps the invariant, the transition is refused.
- **Before any change, check the calibration:**
  - it is valid: 0 ≤ `ThroDeadband` < `ThroMax` ≤ 5 V;
  - it is unchanged: `ThroDeadband`, `ThroMax` and `ThroOffset` raw values equal the baseline's.

**States** (the dash shows the state and the mode):

| State | Meaning |
|---|---|
| Verified(mode) | A fresh read of the full vector matches that mode. |
| Applying | Writes in progress. |
| Mixed / Unknown | Any partial or mismatched vector, or a timeout after a write (it may have taken effect), or a rollback left incomplete. |
| Unavailable | Not connected, interlocks not met, or an unsupported identity. |

- A mode is shown only after a fresh full-vector read matches it.

**Rollback:**

- Before writing, snapshot the verified current vector.
- On failure, roll back to *that snapshot*, but only while the interlocks still hold.
- **No retry or rollback after:**
  - the cart moves;
  - telemetry goes stale;
  - a disconnect or key transition;
  - the controller's identity changes.

  In those cases the state becomes Unknown. **Queued writes are never replayed after a reconnect.**
- At every connect, read the vector and identify the actual state. Don't assume Standard.

**Diagnostics:** every frame, read-back, state change and refusal goes to the diagnostics log.

**Tests required:**

- a read that succeeds but doesn't match (unlike the vendor helper);
- each partial-write boundary;
- a timeout after the value was applied;
- stale, moving and reverse input;
- disconnect and reconnect with no replay;
- overflow and scaling;
- monotonic intermediate maps;
- the read-only default still unable to put a forbidden frame on the serial link.

## 11. Done / not done

| Item | State |
|---|---|
| TFW-P0301 table decoded; 17 October parked dump | done |
| Vendor write and save paths, and the vendor read-confirm bug | identified (decompiled app; Codex review) |
| Throttle-lag cause | **measured:** low end = dead band plus soft curve in speed mode; full throttle = pack power and low-voltage derate, not the ramp (section 6a) |
| What sets the ramp in SIMPLE mode | **strong evidence:** one rate of 1780 rpm/s = 3.0 s over `FwdSpeedLimit` (section 6a); not proven |
| RAM-only write lasts until a controller reset; consumed live | **not demonstrated** |
| Read-only launch capture (driver, core, app, tests) | **built and revised** (Codex reviews 2 and 3 fixed); not yet run on the cart |
| Baseline with provenance; reset marker | specified (sections 7 and 8); marker **not yet identified** |
| Write design, section 10 | **built, disabled by default**; Codex write-path reviews 1 and 2 addressed (section 12); awaiting re-review |
| How the write path is built | see "Implementation" below |
| Torque mode, low-speed input wiring, access-level enforcement | not explored |
| Any controller write | **none** |

## 12. Implementation (2026-11-26, disabled by default; revised after Codex's write-path review)

**Protocol (`excar_protocol/tuning_write.dart`):** a separate library, not exported by `excar_protocol`.
- `encodeTuningWrite` builds only WRITEMEM_EX, size 2, to four fixed TFW-P0301 addresses (`ThroMap1` 0x08FC, `ThroMap` 0x08FE, `SpdRefLowAccTime` 0x0A2C, `FwdSpeedLimit` 0x0A1A). It has hard raw envelopes; the `FwdSpeedLimit` ceiling is 6271.
- `assertTuningWriteFrame` is the link guard: it accepts only a canonical frame.
- `encodeCommand` and the read-only whitelist are unchanged.
- **Unverified:** whether this firmware accepts WRITEMEM_EX, and the shape of its reply.

**Driver:**
- `TuningWriteLink`, an optional capability of a link.
- `ExcarController.writeTuning(frame, beforeSend:)`:
  - one queue slot holds the pre-send check (`SlotReader`: direct reads, each block read twice) and the frame, with nothing interleaved;
  - one attempt, never resent;
  - anything after the frame starts out (transport error, timeout, bad checksum) is `ExcarWriteOutcomeUnknown`.
- `inSlot` runs a group of reads back to back.
- Only INVCMD counts as "not executed".

**Core:**
- **The pinned controller profile (`kOwnerControllerProfile`):**
  - table TFW-P0301;
  - GETINFO protVer 3, cfgFlags 0, dataBusWidth 1;
  - identity frame 0, config 149, software 4.201, motor 19 type 2, firmware 3.1, encoder 1;
  - RpmScale 1;
  - targets Word16, 2 bytes;
  - the reference tune 1000/3500/3000/5341 with calibration 3277/22282/0.

  Anything else fails closed.
- **Commissioning (a deliberate decision, not reset-proven):** a baseline is recorded only if all of these hold:
  - Cart Dash has never written;
  - the store is durable and healthy;
  - the controller matches the profile;
  - the vector and calibration equal the reference tune.

  The reference tune was read independently on 2026-10-17 (the Python dump) and 2026-11-26 (Cart Dash capture headers), before any write. A recorded baseline must also lie inside the writable envelope.
- **Sessions:** every `TuningIo` call takes a `TuningSession` naming one source and one generation. A source refuses sessions it didn't make, or from an earlier generation. The `CurrentTuningIo` proxy only creates sessions from the current source; every call goes to the session's owner, never to a newer source.
- **Interlocks:**
  - motor 0 with a gap-aware standstill of at least 2 s (from poll, read and slot samples; a gap over 500 ms restarts it);
  - pedal 0;
  - verified throttle switch off;
  - verified park brake on;
  - no active fault;
  - **age at most one fast poll cycle (100 ms):** measured from the first interlock sample's request to the moment of dispatch.

  Snapshot reads take the signals in one slot. Before every frame, in the write's own slot:
  1. link preparation (drain, flush);
  2. single reads of the signals, back to back and each checksummed (about four exchanges);
  3. the service's guard;
  4. a synchronous dispatch check (same session, and the samples still younger than one cycle), with no await between it and the frame.

  If the link can't do that in time, every write is refused.
- **Standstill:** a `StandstillTracker` on one monotonic clock. Each sample carries its request and completion times. The gap is this sample's completion minus the previous request; standstill counts from the first still sample's completion. Out-of-order, unknown or moving samples reset it.
- **Batch:**
  - before each frame, the full vector must equal the expected intermediate vector;
  - after every frame, whatever the reply, the vector is read back with the interlocks, and no field other than the one written may change;
  - an interlock, session or unexplained change (including any change after INVCMD, and any mismatch at the final verification) **latches**: no further writes, no rollback;
  - after a latch the state is Standard only if the last vector seen still equals the starting one; otherwise Mixed;
  - an ordinary failure (INVCMD with nothing changed, an unknown reply, the written value not sticking) rolls back to the pre-change snapshot, in the same session, starting only from the exact vector that read back, under the same checks. Any stop during the rollback leaves Mixed.
- **Store:**
  - `TuningBaselineStore` exposes `durable` and `fault`;
  - writes need a durable, healthy store;
  - `markWritten` is persisted before the first frame.

**App:**
- `kControllerWrites` (`--dart-define=CARTDASH_CONTROLLER_WRITES=true`, default false), and only with the controller live.
- `TuningBaselineFile`:
  - atomic writes (temporary file, then rename);
  - memory changes only after the write succeeds;
  - a strict schema (version 1);
  - any problem becomes a latched fault that blocks writes.

  Without an app-support directory, the core's memory store is not durable, so writes are blocked.
- `claimDriveModes()` is claim-once and provided only around the Controller pane.
- **Controller › Mode:** the confirmation dialog states the limits (conditional rollback, possible mixed values, an unverified key-off reset).

## 13. Parked-test proposal (revision 2, after Codex's probe review; nothing authorized)

Codex reviewed revision 1 (`.claude/reviews/2026-11-26-parked-probe-review.txt`) and asked for the changes below.

**Nothing here runs until:**
- the probe code has been reviewed;
- Codex approves this plan;
- the owner authorizes running it.

The normal build stays read-only.

### Goal (each a separate go/no-go)

- **A.** Does this CM7 firmware accept WRITEMEM_EX?
- **B.** Does a written value read back?
- **C.** Does the controller-reported throttle opening follow it?
- **D.** Is reversion observed across one deliberate key operation?

None of these is evidence of torque response, driving behaviour or safety.

### The probe: a fixed, test-only exception to section 10

- **Exactly one target vector:** `1000/3600/3000/5341` (`ThroMap` 35 % → 36 %; the map order is kept, the speed cap unchanged).
- **It may be applied only when:**
  - the controller is the pinned profile;
  - a commissioned baseline exists;
  - the current full vector **and** calibration equal the reference tune exactly.
- **No general increments:** no "baseline + n", no parameter or value taken from the request, no other probe vectors.
- **`restore` writes the baseline back.** It may act only when the current full vector is **exactly** the probe vector. A Mixed or unknown vector is never permission to overwrite.
- **Same rules as the modes:** both are new operations through `DriveModeService`, with session binding, interlocks, every frame read back, and latching. A latched stop stays latched; recovery afterwards is a new operator command.
- **Gated twice:** the write-enabled build flag **and** a separate test flag (`--dart-define=CARTDASH_PROBE_TEST=true`). Neither the normal build nor normal modes can reach it. Section 10's selector-only policy names this as its only exception.
- **Implemented:**
  - `DriveModeService.applyProbe(token)` and `restoreProbe(token)` (`cart_core`), through the shared guarded `_change`, with neutral as an extra guard at the snapshot, in-slot and dispatch;
  - `DriveModeProbe`, the state shown while the probe is in place; modes are blocked then;
  - `ProbeCommandFile` (app).

### The trigger: a one-shot operator command, never deferred or replayed

- **The session token and operation generation:** the app publishes `files/probe_test.session`, `{"token", "generation", "at"}`.
  - The token is unpredictable (64 random bits per controller source, plus the link generation) and changes at every connect, reconnect or app start.
  - The generation goes up by one when any refresh, mode change or probe command starts and again when it ends. A command made before or during any operation is therefore refused, even one that started and ended between two polls.
- **Arming:** `files/probe_test.arm`, `{"token", "generation", "at"}`. Valid for at most 10 minutes, and not newer than the command.
- **The command:** `files/probe_cmd.json`, `{"id", "op": "probe" | "restore", "token", "generation", "at"}`.
- **Acceptance:** both files are read separately, then both are **deleted before anything runs**. If either can't be deleted, nothing runs, and that fault blocks every later command in this app run. The command's id is reserved next, before any other check, so a refused id never runs later. A command then runs only if all of these hold:
  - both parse;
  - both name the current token and generation, and the service checks both again as it starts;
  - the timestamps are not in the future and not older than the app start;
  - the command is at most 30 s old;
  - its `id` has not been seen in this run;
  - it starts within 2 s (monotonic) of acceptance.

  Arming and command files present at startup are discarded. A command that appears while any operation runs is consumed and refused at once. Everything refused is logged with its reason.
- **Evidence:** each command's steps (start with session, identity, full vector, calibration and retain; every frame with its result and whether it was sent; every read-back; stop; rollback; final) are buffered in memory while it runs, so there is no disk I/O near a dispatch. They are written to `probe_test.log` under the command id when it returns. Each step carries its own wall-clock and monotonic time, for alignment with the launch trace. **Limit:** a crash or hang mid-operation can leave only the `accepted` line.
- **No waiting:** a refused command (interlocks, state) is never retried, never waits for the cart to become eligible, and never replays after a reconnect, app restart or key cycle.
- **Outcomes:** each `id`'s accepted, refused and completed outcome is logged to the drive-mode log (the evidence below).

### Added interlock for the probe and restore: direction neutral

- **Required:** fresh `FwdDI = 0` **and** `RevDI = 0` in the pre-frame snapshot, in the in-slot guard and at the dispatch check, alongside every existing interlock.
- **Not a demonstrated torque inhibit:** it is the controller's reported direction inputs. Physical precautions stay independent of the telemetry.
- **Freshness:** the added reads must fit the 100 ms dispatch bound; if they don't, refuse. The bound is never relaxed.

### Preconditions (owner)

- Level private ground, wheels chocked, park brake on.
- Direction selector in neutral.
- Charger unplugged, key on.
- Controller › Mode showing "Standard" (the baseline commissioned from the reference tune).
- A read-only launch capture running throughout.
- **Before relying on the vendor tool as a recovery option:** confirm that ICONLive / ExCarLIVE, the programming cable and a known procedure are actually available. Do not assume the tool can write this firmware safely, or what its EEPROM save implies.

### Steps

1. **Read-only check:** full vector, calibration, retain, identity and interlocks, including neutral. Expected: 1000/3500/3000/5341, 3277/22282/0, retain 0, the pinned identity, all clear. Abort if anything differs.
2. **Baseline trace (C, before):** the owner presses the pedal slowly through about a quarter to three-quarters travel and back, three times, in neutral, then releases it. This records raw pedal readings against `ThroOpening` at the reference tune.
3. **Release and settle:** pedal released, throttle switch off, opening 0, and the standstill interval re-established (at least 2 s), before any write.
4. **Probe (A, B):** a one-shot `probe` command. Expected:
   - an ACK;
   - the full read-back `1000/3600/3000/5341`;
   - state "probe verified".

   Outcomes:
   - **INVCMD with an unchanged full-vector read-back:** the firmware refused the write. Stop, and report exactly that.
   - **Anything else unexpected:** stop and go to Recovery.
5. **Probe trace (C, after):** the same pedal sweeps in neutral, then release and settle as in step 3.
6. **Restore:** a one-shot `restore` command. Expected: the full read-back `1000/3500/3000/5341` and Standard.
7. **Restored trace (C, control):** the same pedal sweeps, then release and settle.
   - **Comparison:** `ThroOpening` at matched raw pedal readings, in small bins with repeated stable samples, across baseline, probe and restored, with calibration unchanged and direction, brake and motor speed logged.
   - **Resolution:** the expected difference is one output count at half pedal (`ThroOpening` reports whole percents), so the result may well be **inconclusive**. That is acceptable; the probe is never increased automatically. A reproducible baseline → probe → restored pattern supports consumption by the reported throttle path only. No change is inconclusive, not proof the parameter is ignored.
   - **No powered or driving fallback** in this plan. Any such test is a separate proposal.
8. **Key operation (D):**
   - a one-shot `probe` command, with a verified read-back of 3600; the probe operation is then finished;
   - **an intentional boundary:** no operation or command survives it, and the app must not auto-restore, replay or re-commission;
   - the owner turns the key off, waits 60 s (the dash should show the controller link "off"), and turns it on;
   - on reconnect, read the **full** vector, calibration, retain and identity, not `ThroMap` alone;
   - log that no restore, replay or re-commissioning ran.

   How to report it:
   - **3500:** "After a verified 3600 read-back, the parameter was observed at 3500 following this key operation, with no intervening software restore. This demonstrates observed reversion in this sequence; the reset/persistence mechanism remains unproven unless independent reset evidence was recorded."
   - **3600:** no observed reversion; persistent storage and no-reset both remain possible. Then a fresh one-shot `restore` in the new session, with every prerequisite re-established, and stop. No modes until it is understood.
   - Neither outcome generalizes to other fields or other cycles.
9. **Close:** record the final full vector (restored, or the unresolved state) **before** ending. Then reinstall the read-only build. Reinstalling removes write capability; it does **not** restore controller RAM.

A mode change (Chill first) is a **separate** later proposal.

### Abort and recovery

- **Abort on:**
  - any refusal other than an INVCMD whose full-vector read-back is unchanged;
  - Mixed;
  - an unexpected read-back;
  - a new controller fault;
  - any motion;
  - any key or link change, except the intentional boundary in step 8, after the probe operation has finished;
  - anything the owner doesn't like.

  Mixed or uncertain is a stop condition, never a reason to bypass the writer's checks.
- **Recovery, all conditional:**
  1. read the full vector;
  2. if it is exactly the probe vector and every interlock holds, a fresh one-shot `restore`;
  3. a key operation is an **unproven** recovery attempt, not a guaranteed fallback;
  4. the vendor tool, only if confirmed available beforehand (Preconditions).
- **Reporting:** the exact values observed, with no claim about driving safety.

### Evidence kept

- The launch capture files (with their header tune snapshots).
- The drive-mode log: each command `id` and its outcome, each frame, read-back and session; the absence of auto-restore, replay and re-commissioning across the step 8 boundary.
- `relay_diag.log`.
- `tuning_baseline.json` before and after.
- A results note added here.

## 14. Pedal offset (proposal and test implementation, 2026-11-26)

- **Why:** the owner feels dead play at the start of the pedal. The pedal rests at 0.15 V, the dead band is 0.50 V (`ThroDeadband` 3277), and the throttle offset is 0 % (`ThroOffset` 0), so output starts from nothing just past the dead band. The vendor table describes `ThroOffset` as "the initial controller output generated when the throttle is first rotated out of the neutral deadband… for heavy vehicles, increasing the offset may improve controllability by reducing the amount of throttle required to start the vehicle moving."
- **What:** one setting, separate from the modes. `ThroOffset` (0x08FA, % × 100) goes from the baseline's 0 to exactly 400 (4 %), or back to exactly 0.
  - **Protocol:** a fifth target with a 0–500 envelope.
  - **Core:** `CalibrationParam.throOffset` is not a `TuningParam`, so the modes' vectors, orders and loops never include it.
- **Rules:**
  - The controller must be in a known mode, neutral, with every interlock satisfied; every observation is judged, before the frame, in the slot and at the read-back.
  - Only the exact from-value is accepted. The offset must not exceed the first map point. The write mark is persisted first.
  - One frame, then a read-back: the mode settings, dead band, max and retain must be unchanged. Any unexplained change, or a safety failure seen after the frame, latches Mixed.
  - Modes keep working with the offset at 0 or 400. Any other offset, dead-band or max value still blocks every write.
  - Admission is separate from consistency. A 0 or 400 offset lets an operation start, but inside one operation (pre-frame reads, read-backs, the final check, rollback entry and rollback) the calibration must stay exactly what it was at the start. A move between 0 and 400 that nobody wrote latches Mixed.
  - Outcomes stay distinct. INVCMD with the offset changed is a contradiction (Mixed). Unknown is reported as unknown even when the read-back shows the target. OK with nothing changed counts as not changed, the same as a mode write that does not stick.
- **Expected effect, unverified:** higher mapped output just past the dead band. It does **not** remove the pedal travel before the dead band (0.15 to 0.50 V). Whether 4 % improves the feel is for the parked check and a drive to show.
- **Not changed:** the dead band. The vendor says to set it where the pedal switch (`ThrottleDI`) closes, and that point has not been measured yet; a read-only recording with `ThrottleDI` comes first.
- **Trigger, for now:** the probe test's one-shot command, ops `offset-on` and `offset-off`, built in only with `CARTDASH_PROBE_TEST`.
- **Key-off, a hypothesis:** writes are expected to be RAM-only. `ThroMap` and a partial mode vector were each observed back at their reference values after a key operation, but that has not been observed for `ThroOffset`. Recovery does not depend on it: `offset-off` restores exactly 0, but only if its own guards, dispatch and read-back succeed, so it is a conditional recovery, not a guaranteed one. Read the full calibration back after a key operation before relying on it. Keeping the setting would need the re-apply-at-key-on design, which is not built yet.
- **Status, 2026-11-26 night: on hold at the owner's request.**
  - Code-reviewed by Codex (2026-11-26-offset-review.txt, then r2, closed). The test build with it was installed.
  - **Never run on the cart:** no `offset-on` was sent, and `ThroOffset` reads 0.
  - Next when resumed: the parked `offset-on`, a Test-tab run against the 35 % run, a drive, then `offset-off`.
  - A read-only `ThrottleDI` recording is still needed before any dead-band work.
