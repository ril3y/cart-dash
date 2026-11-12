# Cart Dash input mapping

- Generated: 2026-10-27 04:44:18
- Controller table: TFW-P0301
- Baseline: 13 polls, 188 readings
- Detection: numeric: outside baseline min/max by more than max(2 × baseline range, 3 display steps, 2 % of magnitude); score = excess ÷ margin. Enum/digital: a value not seen in the baseline (score 10). A change also has to differ from the previous step to be credited to this step.

## Summary

- Shift to Reverse: IqModVoltRef: -177 → -154–-17; IdModVoltRef: 29 → -5–-1; RevDI: Off → On
- Shift to Neutral: IqModVoltRef: -177 → -184; RevDI back to rest
- Shift to Drive / Forward: IqModVoltRef: -177 → -157–-31; FwdDI: Off → On
- Brake pedal held: IdModVoltRef: 29 → 1–5; IqModVoltRef: -177 → -194–-184
- Brake released: no register responded
- Parking brake on: DISignal: 16421 → 45
- Parking brake off: DISignal back to rest
- Throttle held (gently): ThrottleDI: Off → Off, On; FwdDI back to rest
- Throttle released: no register responded
- Key off, then on: not run

## Steps

### 1. Shift to Reverse

11 polls.

- **IqModVoltRef** (IqModVoltRef, State Monitor): -177 → -154–-17  _score 45.2_
- **IdModVoltRef** (IdModVoltRef, State Monitor): 29 → -5–-1  _score 11.3_
- **RevDI** (REV DI, Monitor): Off → On  _score 10.0_

### 2. Shift to Neutral

11 polls.

- **IqModVoltRef** (IqModVoltRef, State Monitor): -177 → -184  _score 2.0_

Returned to rest:
- RevDI: On → Off (rest Off)

Still changed from an earlier step:
- IdModVoltRef: 29 → -2 (already so in the previous step)

### 3. Shift to Drive / Forward

11 polls.

- **IqModVoltRef** (IqModVoltRef, State Monitor): -177 → -157–-31  _score 41.2_
- **FwdDI** (FRD DI, Monitor): Off → On  _score 10.0_

Still changed from an earlier step:
- IdModVoltRef: 29 → -6–-3 (already so in the previous step)

### 4. Brake pedal held

11 polls.

- **IdModVoltRef** (IdModVoltRef, State Monitor): 29 → 1–5  _score 9.3_
- **IqModVoltRef** (IqModVoltRef, State Monitor): -177 → -194–-184  _score 4.8_

Still changed from an earlier step:
- FwdDI: Off → On (already so in the previous step)

### 5. Brake released

11 polls.

_No register responded._

Still changed from an earlier step:
- FwdDI: Off → On (already so in the previous step)
- IdModVoltRef: 29 → 7–10 (already so in the previous step)
- IqModVoltRef: -177 → -193–-183 (already so in the previous step)

### 6. Parking brake on

11 polls.

- **DISignal** (DI Signal, Raw Signal): 16421 → 45  _score 49.9_

Still changed from an earlier step:
- FwdDI: Off → On (already so in the previous step)
- IdModVoltRef: 29 → 11–12 (already so in the previous step)
- IqModVoltRef: -177 → -192–-179 (already so in the previous step)

### 7. Parking brake off

11 polls.

_No register responded._

Returned to rest:
- DISignal: 45 → 16429 (rest 16421)

Still changed from an earlier step:
- FwdDI: Off → On (already so in the previous step)
- IdModVoltRef: 29 → 12–14 (already so in the previous step)
- IqModVoltRef: -177 → -190–-184 (already so in the previous step)

### 8. Throttle held (gently)

11 polls.

- **ThrottleDI** (Throttle DI, Monitor): Off → Off, On  _score 10.0_

Returned to rest:
- FwdDI: On → Off (rest Off)

Still changed from an earlier step:
- ThroAI2: 161–187 → 169–32668 (already so in the previous step)
- ThroAI1: 953–977 → 947–8581 (already so in the previous step)
- SignalRawPin17: 120–224 → 216–32760 (already so in the previous step)
- ThroOpening: 0.0 % → 0.0–19.0 % (already so in the previous step)
- SignalRawPin4: 920–1000 → 984–8576 (already so in the previous step)

### 9. Throttle released

11 polls.

_No register responded._

Still changed from an earlier step:
- IdModVoltRef: 29 → 13 (already so in the previous step)
- IqModVoltRef: -177 → -193 (already so in the previous step)

### 10. Key off, then on
_Not run._

## Resting noise (baseline)

| Reading | Group | Rest band | Mean | Note |
|---|---|---|---|---|
| IvRaw | Raw Signal | -208–240 | -12.3 |  |
| IuRaw | Raw Signal | -182–122 | -15.8 |  |
| MotorVoltage | Monitor | 0.00–0.38 V | 0.035 |  |
| IwRaw | Raw Signal | -58–134 | 28.2 |  |
| SignalRawPin33 | Raw Signal | 8–104 | 59.1 |  |
| SignalRawPin17 | Raw Signal | 120–224 | 165.5 |  |
| BrakeAI1 | Raw Signal | 46–71 | 56.8 |  |
| ThroAI2 | Raw Signal | 161–187 | 175.6 |  |
| SignalRawPin4 | Raw Signal | 920–1000 | 968.6 |  |
| Thro1Signal | Monitor | 0.14–0.15 V | 0.149 |  |
| MotorTemperature | Monitor | 32–34 °C | 33.8 |  |
| ThroAI1 | Raw Signal | 953–977 | 963.1 |  |
| BoardTemperature | Monitor | 64–65 °C | 64.8 |  |
| SignalRawPin1 | Raw Signal | 15424–15576 | 15491.7 |  |
| SignalRawPin19 | Raw Signal | 11184–11280 | 11233.2 |  |
| V12Raw | Raw Signal | 23392–23464 | 23421.5 |  |
| KSIVoltage | Monitor | 49.63–49.77 V | 49.694 |  |
| SignalRawPin27 | Raw Signal | 31720–31800 | 31778.5 |  |
| SignalRawPin16 | Raw Signal | 31240–31280 | 31264.6 |  |
| AI3 | Raw Signal | 31256–31289 | 31271.8 |  |
| CtrlPwrVoltage | Monitor | 13.07–13.08 V | 13.071 |  |
| VksiRaw | Raw Signal | 15475–15484 | 15480.5 |  |
| BrakeAI2 | Raw Signal | 31779–31797 | 31785.9 |  |
| TcURaw | Raw Signal | 18632–18640 | 18634.9 |  |
| TcVRaw | Raw Signal | 18632–18640 | 18635.2 |  |
| TcWRaw | Raw Signal | 18632–18640 | 18635.2 |  |
| DCVoltage | Monitor | 49.85–49.87 V | 49.855 |  |
| DCVoltageGen | State Monitor | 49.86–49.88 V | 49.866 |  |
| VdcRaw | Raw Signal | 15666–15672 | 15667.2 |  |
| DCVoltageMot | State Monitor | 49.84–49.85 V | 49.843 |  |

## Interpretation (added 2026-10-26)

- **Parking brake = `DISignal` bit 14 (0x4000), active-low.** Rest 16421 = 0x4025; park ON → 45 = 0x002D (Forward was also on, adding bit 3 = 0x0008); park OFF → 16429 = 0x402D. Only bit 14 follows the lever. `HandBrakeSwitchDI` / `HandBrakeState` / `SignalRawPin23` did not respond, so the configured `HandBrakeDIPortSet = 23` is not the pin the lever switch is on.
- **Foot brake pedal: not sensed.** Holding the pedal changed no input; `DISignal` bit 5 (brake, raw high) stayed set and `SignalRawPin27` stayed ~31780. Only the motor-control references (`IdModVoltRef`, `IqModVoltRef`) drifted, which also drift between other steps.
- **Gear:** `FwdDI` / `RevDI` follow the selector (also `DISignal` bit 3 = forward).
- **Throttle:** `ThrottleDI` (switch, on pin 17: `SignalRawPin17` up to 32760), `ThroAI1` / `SignalRawPin4` pot up to ~8581, `ThroOpening` 0–19 %.
- `DISignal` baseline bits (0x4025): 0 (charge link), 2 (unknown, steady), 5 (brake pedal input, raw high), 14 (park brake released).
- Detector blind spot: raw pins that only read 0/1 cannot clear the "3 display steps" margin; use the recorder CSV for those.
