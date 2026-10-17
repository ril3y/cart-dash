# Why the cart goes "fast to ~20 mph, then creeps to 25", and is 25 the max?

Source data: one read-only full read, `bintelli-excar/captures/dumps/2026-10-17-full.json` (TFW-P0301, 1,651 vars, key on, parked).
Metadata: `protocol/vartables_excarlive/TFW-P0301_VarTable.parameters.json`. Summary: `captures/dumps/2026-10-17-summary.md`.
No hardware was touched and nothing was written.

## TL;DR

- **Yes, it's by design. The controller is set up to do it.** The forward speed cap is **FwdSpeedLimit = 5341 rpm = 25.5 mph** (41.1 km/h, mirrored by `VehFwdSpeed`). Four things in the settings shape the run up to that cap, and all of them get stronger as speed rises:
  1. The speed command uses an **exponential "E-curve" approach**: `SpeedRefRampFilterEnable = 2 (E_CURVE)`, with `SoftDriveFilterGain` ("Speed Reach Coeff") = 0.033 against `FastDriveFilterGain` ("Start Coeff") = 0.294. The command closes in on the limit asymptotically, so the last few mph take a long time. This best matches the "climbs slowly" feel.
  2. A **speed-dependent motor current limit** stays at 350 A up to 11.5 mph, then tapers to about 211 A at 20 mph and about 167 A at 25 mph (−52 %).
  3. The **motor's rated (base) speed is 2932 rpm = 14.0 mph**. Above that speed the induction motor field-weakens, so it makes less torque per amp.
  4. **Battery power and under-voltage limits**: 9.6 kW peak and 6.7 kW continuous out, 250 A. The under-voltage cutback starts at 43.33 V, and a 48 V flooded pack can sag to about that under a high-current pull, especially when it isn't fully charged.
- **25 is not the most the controller allows. It is what the cart is configured for (and the legal LSV ceiling).** `FwdSpeedLimit` accepts **0 to 7200 rpm** (its max is `MotorParaMaxSpeedRpm / RpmScale`). 7200 rpm = **34.4 mph (55.4 km/h)**. It sits at access level 2 ("Engineer"), so it isn't a dealer-menu/user setting. 7200 rpm is a cap in the parameter table. Whether this motor, this gearing and a 48 V lead-acid pack could actually reach 34 mph is unproven and doubtful.
- **Legal:** a street-registered Beyond is a Low-Speed Vehicle. Under 49 CFR 571.3 and FMVSS No. 500 (49 CFR 571.500), an LSV's top speed must be over 20 mph and no more than 25 mph. The 25.5 mph setting matches that, allowing for tyre-size tolerance. Raising it would take the cart out of the LSV class, so it would no longer be street-legal as registered, and it could affect insurance and liability. Our tools stay read-only anyway.

## 1. Unit conversion used

mph = rpm ÷ GearRatio × π × TireDiameter × 60 ÷ 1609.344, with **GearRatio = 14.2** and **TireDiameter = 0.58 m**.
That gives **1 motor rpm = 0.004785 mph**, so 1000 rpm = 4.79 mph, 20 mph = 4181 rpm and 25 mph = 5226 rpm.
Check: 5341 rpm gives 41.1 km/h, which matches `VehFwdSpeed = 41.1 km/h` exactly. This was already noted in `2026-10-17-summary.md`.

| rpm | mph | what it is |
|---|---|---|
| 1000 | 4.8 | `SPCLowSpeed` (LS breakpoint, complex mode only) |
| 1182 | 5.7 | `RevSpeedLimit` (reverse cap) |
| ~1200 | ~5.7 | estimated point above which 65 Nm can't be held at 9.6 kW battery power |
| 2000 | 9.6 | `SPCHighSpeed` (HS breakpoint, complex mode only) |
| 2400 | 11.5 | current-limit taper starts (`CurLimitBaseMotSpeed1`) |
| 2508 / 2521 | 12.0 | `FwdSpeedLimitMSM` / `FwdSpeedLimitLSM` (medium/low-speed mode cap) |
| 2932 | 14.0 | `MotorParaNomiSpeedRpm` (motor base speed; field-weakening above) |
| 4181 | 20.0 | where the owner feels the change |
| **5341** | **25.5** | **`FwdSpeedLimit` (forward cap, high-speed mode)** |
| 7200 | 34.4 | `FwdSpeedLimit` table max = `MotorParaMaxSpeedRpm` |

## 2. The mechanism, parameter by parameter

### 2a. Speed-command shaping (the main cause of the "creep")
The controller runs in speed mode (`ControlMode = 2 SpeedMode`). Throttle position sets a target speed, and the controller ramps and filters a speed reference toward it. The motor then follows that reference through a PI(D) loop.

| Param | Value | Meaning (table description) |
|---|---|---|
| `SpdRefResponseMode` | **0 = SIMPLE** | "0: simple ACC/DEC, 1: complex ACC/DEC" |
| `SPCLowSpeed` / `SPCHighSpeed` | 1000 / 2000 rpm (4.8 / 9.6 mph) | "works only in complex mode" |
| `SpdRefFullAccTimeLS` | 4.0 s | full-throttle accel time at low speed |
| `SpdRefFullAccTimeHS` | 9.0 s | full-throttle accel time at high speed ("larger = slower") |
| `SpdRefLowAccTime` | 3.0 s | small-throttle accel time |
| `SpeedRefRampFilterEnable` ("S-Curve Start/Stop Enable") | **2 = E_CURVE** | options: 1 S_E_CURVE, 2 E_CURVE |
| `FastDriveFilterGain` ("Start Coeff") | 0.294 | |
| `SoftDriveFilterGain` ("Speed Reach Coeff") | **0.033** | ~9× smaller than the start coefficient |
| `SpeedControllerKd` | 200000 | description: "damping as the vehicle approaches top speed… if Kd too high, the vehicle may take too long to reach top speed" |
| `AccelerationLimitFunc` | 1 (on) | `SAccRateLowLimit` 300 / `SAccRateHighLimit` 1600 |

How these fit together:
- **Complex mode is off**, so the HS/LS split at 1000 and 2000 rpm is *not* active as configured. In simple mode the firmware uses a single accel time. Which one (likely the 9 s HS value, as the summary assumes, or the 4 s LS value) is **unconfirmed** and needs the firmware or a live log. If 9 s refers to 0→`FwdSpeedLimit`, the command ramp is about 590 rpm/s (2.8 mph/s), so 0→20 mph takes about 7 s. If it refers to 0→7200 rpm, the ramp is 800 rpm/s (3.8 mph/s).
- **E_CURVE** is an exponential (first-order) approach. The reference moves quickly while the gap is large ("Start Coeff" 0.294). Once it is near the target it uses the much smaller **"Speed Reach Coeff" 0.033**, and the remaining gap then decays exponentially. Each second closes only a fraction of the remaining gap, which feels like "fast, then creeps". If 0.033 is a cutoff in Hz like the neighbouring `*IIRGain` / `*FilterGain` params, the time constant is about 1/(2π·0.033) ≈ **4.8 s**, so 95 % of the final step would take about 14 s. The unit and the exact point where the coefficients switch are **not confirmed**.
- `SpeedControllerKd = 200000` adds damping near the target. The vendor's own description says this trades overshoot for a slow final approach.

### 2b. Speed-dependent motor current limit (`NIMotCurLimitEnable = 1`)

| Breakpoint | rpm | mph | `DrvMotCurLimitBSn` |
|---|---|---|---|
| 0 | 600 | 2.9 | 350.0 A |
| 1 | 2400 | 11.5 | 350.0 A |
| 2 | 3000 | 14.4 | 272.2 A |
| 3 | 3600 | 17.2 | 233.3 A |
| 4 | 4800 | 23.0 | 186.7 A |
| 5 | 6000 | 28.7 | 132.2 A |

Interpolated: **12 mph 336 A, 15 mph 263 A, 18 mph 227 A, 20 mph 211 A, 22 mph 195 A, 25 mph 167 A.**
The **taper begins at 2400 rpm = 11.5 mph**, and by 20 mph the cap is 60 % of the low-speed value. The regen table (`DrvGenCurLimitBSn`) is identical.

### 2c. Torque limit and motor base speed
- `TorqueLimit` = 65 Nm (table max 65), `MotorParaMaxTorque` = 65 Nm. The torque-vs-speed table (`TorqLimitBaseSpeed0-5` = 0…7000 rpm, `DrvMotTorqLimitBS0-5` = 65 Nm) is **flat**, and `NTTorqLimitEnable = 0`. So the torque cap itself does not taper with speed.
- Motor nameplate: `MotorParaNomiSpeedRpm` 2932 rpm (**14.0 mph**), `MotorParaNomiTorq` 13 Nm, `MotorParaNomiPower` 5 kW, `MotorParaNomiVolt` 32 V, `MotorParaNomiCurrent` 119 A. Above base speed the motor runs field-weakened at roughly constant power, so torque per amp falls. The 65 Nm rating is only reachable at low speed.

### 2d. Battery power, current and under-voltage limits
- `BatCurrentOutLimitEnable = 1`, `BatMaxPowerOutCurrent` 250 A ("Max 2C discharge"), `BatMaxPowerOut` **9.6 kW** peak, `BatMaxPowerOutContinue` **6.7 kW**.
- Assuming about 85 % drivetrain efficiency, 9.6 kW from the battery can only hold 65 Nm up to about 1200 rpm (≈5.7 mph). Above that the battery power limit is what caps torque: about 18.6 Nm at 20 mph and 14.9 Nm at 25 mph (13.0 / 10.4 Nm at the 6.7 kW continuous rating). Thrust at the wheel falls roughly as 1/speed: about 913 N at 20 mph versus 730 N at 25 mph. Road load is far below that (very rough estimate ~200 N), so this limit makes acceleration taper but does not by itself explain a long creep.
- **Under-voltage derate** (`BatUnderVoltageDeratingEnable = 2 UV_CUR`), filtered by `UnderVoltIIRGain` 0.03 Hz, so it is slow:

| `BatUNVDegradeVoltN` | 43.33 | 42.33 | 41.53 | 40.87 | 40.33 | 40.13 | 40.00 V |
|---|---|---|---|---|---|---|---|
| `BatUNVDegradeCoeffN` (power allowed) | 100 % | 70 % | 40 % | 20 % | 5 % | 2 % | 0 % |

  The pack read 50.41 V at rest. A flooded 48 V pack pulling about 200 A can plausibly sag 6–8 V into the 43 V region, and more as the charge drops. That would cut power during a long full-throttle pull. **This should depend on how charged the pack is.** If the creep is worse at low charge, this is a big contributor. The live derate value (`BatUNVDegradeCoeff`) read 100 % at rest.
- Other limiters were checked and are inactive: `LowSocSpeedLimit` = 10000 (above the 7200 max, so disabled), `BmsFaultMaxSpeedLimit` 7200, BMS/CAN disabled, all `*DegradeCoeff` at 100 % at rest, `EncFaultDegradingMaxSpeed` 7200.

### 2e. Where the taper begins (estimate)
- About **6 mph**: battery power starts to cap torque.
- **11.5 mph**: the motor current cap starts falling (`CurLimitBaseMotSpeed1`).
- **14 mph**: motor base speed; field-weakening starts.
- **About 20 mph and up**: these effects pile up, the speed command switches to the "Speed Reach" exponential approach and Kd damping, and any battery sag adds an under-voltage cutback. This is where the owner feels it. Reaching the 25.5 mph cap is asymptotic.

A live log would show which limiter dominates. All of these are RAM variables we can already read with READMEM_EX: `SpeedRef`, `SpeedRefRampOut`, `MotorSpeed`, `MotorTorque`, `FinalTorqueRef`, `DCCurrent`, `DCVoltage`, `BatUNVDegradeCoeff`, `FinalDegradeCoeff`, `BatPwrOutTorqLimit`, `MotPwrMotTorqLimit`, `McuTorqLimit`. How to read the log:
- `SpeedRefRampOut` running only slightly ahead of `MotorSpeed` means the speed-command shaping is limiting.
- `MotorTorque` sitting on `BatPwrOutTorqLimit` or `MotPwrMotTorqLimit` means power or current is limiting.
- `BatUNVDegradeCoeff` below 100 % means battery sag is limiting.

## 3. Max settable speed

| Param | Value | Allowed range (table) | Access |
|---|---|---|---|
| `FwdSpeedLimit` ("FRD Max Speed(HSM)", idx 01.01) | 5341 rpm = 25.5 mph | **0 – 7200 rpm** (`U16MotorParaMaxSpeedRpm/U16RpmScale`) = **0 – 34.4 mph** | auth 2 "Engineer", writable while running, EEPROM-retained |
| `VehFwdSpeed` ("Veh FWD Speed(HSM)") | 41.1 km/h | 0 – 100 km/h | auth 2 |
| `MotorParaMaxSpeedRpm` | **7200 rpm = 34.4 mph / 55.4 km/h** | 0 – 20000 | auth 1 |
| `FwdSpeedLimitMSM` / `LSM` | 2508 / 2521 rpm = 12.0 mph | 0 – 7200 | auth 2 (`LowSpdModeDIPortSet = 2`: a low-speed switch input exists) |
| `RevSpeedLimit` | 1182 rpm = 5.7 mph | 0 – 7200 | auth 2 |

**So 25 is a configured value, not a hard ceiling.** The table allows up to the motor maximum of 7200 rpm (34.4 mph). The motor maximum itself (`MotorParaMaxSpeedRpm`) is a motor-identity parameter, and the table lets it go up to 20000. In practice, field-weakening, the 132 A cap at 6000 rpm and 48 V lead-acid sag make it very doubtful that this drivetrain could actually reach 34 mph.

## 4. Legal side
- **49 CFR 571.3** defines a low-speed vehicle as a 4-wheeled motor vehicle, other than a truck, with GVWR under 3,000 lb and a top speed of **more than 20 mph and no more than 25 mph** on a paved level surface.
- **FMVSS No. 500 (49 CFR 571.500)** sets the LSV equipment requirements and the same 25 mph top-speed limit.
- A street-registered Bintelli Beyond is sold and titled as an LSV, so 25 mph is the legal maximum. The 5341 rpm setting gives 25.5 mph nominal. Real tyres roll at a slightly smaller diameter under load, so on-road speed is about 25 mph.
- Raising `FwdSpeedLimit` above about 25 mph would put the vehicle outside the LSV definition. It would no longer meet the standard it was registered under, and that can void the street-legal status and insurance and raise liability. Many states also set their own LSV and road rules. Bintelli and dealers set the limit at 25 for exactly this reason.

## 5. Open questions
1. Which accel time (HS 9 s or LS 4 s) the firmware uses in SIMPLE mode, and whether the time is 0→`FwdSpeedLimit` or 0→`MotorParaMaxSpeedRpm`. This needs a decompile of TFW-P0301 or a live log.
2. The units and switch point of `SoftDriveFilterGain` and `FastDriveFilterGain`. The 4.8 s time constant is an estimate.
3. How much the battery sags under a full-throttle pull at different charge levels, which decides whether the under-voltage derate is active.
4. The actual loaded tyre diameter and the GPS speed at the cap, to check the 25.5 mph nominal figure.

## 6. Recommendation
- Tell the owner: **the creep from 20 to 25 is intended.** The E-curve speed command plus the tapering current and battery-power limits deliberately ease the cart onto its 25 mph LSV cap. **25 is configured, not a hard ceiling.** The controller would accept up to 34.4 mph, but for a street-registered LSV, 25 mph is the legal maximum, and our tooling stays read-only (no writes).
- For the dash app: log the variables listed in section 2e during one full-throttle run, read-only. Show the active limiter live ("Power limited", "Battery sag derate", "Speed cap"), the way Tesla shows "power reduced". This turns the question into a useful dash feature and settles open questions 1–3 without changing any settings.
- If quicker acceleration toward 25 is ever wanted (still read-only for us; this would be dealer territory), the candidates would be `SpeedRefRampFilterEnable` and `SoftDriveFilterGain`. Raising the top speed is not recommended.
