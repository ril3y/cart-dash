# excar_driver

Read-only driver for the EXCAR / Bintelli motor controller (FreeMASTER serial
v3, CM7 firmware, 38400 8N1). Pure Dart port of
`bintelli-excar/python/excar/{controller,session,faults,telemetry,simulator}.py`.

## Read-only by construction

- There is no method that writes controller memory.
- Every frame comes from `excar_protocol`'s whitelisted encoder and is checked
  again by `assertReadOnlyFrame` right before `SerialLink.write`
  (`TcpSerialLink` checks it a third time; the Python bridge a fourth).
- Corrupted replies are never repaired: the identical frame is resent.

## Pieces

| | |
|---|---|
| `SerialLink` | `write / read(timeout) / flush / close` |
| `ExcarController` | `getInfo`, `identify`, `loadTable`, `connect`, `readMem` (known `CM7 FreeMASTER` goes straight to READMEM_EX; an unknown firmware is probed once at connect with READMEM, falling back to READMEM_EX only on an INVCMD confirmed by a resend, latched and frozen after connect; no READVAR path), 15 attempts bulk / 3 live, chunks of cmdBuffSize-1 halved on buffer errors, `readMemVerified` (read twice, must match), `readMany` (Python `plan_blocks`), `readFaults` |
| `ExcarPoller` | fast lane ~10 Hz (DCVoltage, DCCurrent, MotorSpeed, VehSpeedKmh, ThroOpening, MotorCurrent), slow lane ~1 Hz round-robin (temps, KSI, CtrlPwrVoltage, BatBdiPercentage, FwdDI/RevDI, ActiveFault, OperatingTime, TotalMeater); plausibility gates (range, enum, jump with confirmation) and age limits mark values **stale** (last good value kept) instead of showing wrong numbers; derived speed from rpm for cross-checking |
| faults | active masks (table + ICONLive fallback), history ring (raw 28-byte records kept; analog fields `FieldConfidence.unverified`), counters |
| `SimulatedExcarLink` | fake CM7 target seeded from the owner's 2026-10-17 session (`assets/sim/`, built by `tool/build_sim_seed.dart`): READMEM -> INVCMD, READMEM_EX ok, optional bit-flip/drop noise, optional scripted 60 s drive (0 -> 25 mph, hill sag below 43.33 V with UnderVoltageCutback alarm, regen) |
| `ReplayLink` | answers each recorded request with the replies recorded after it in `.hex` captures, bit flips included |
| `TcpSerialLink` (`io.dart`) | to `tools/excar_tcp_bridge.py` on port 5331 |

## Tests

`test/replay_python_test.dart` replays the real captures and checks the
results equal the Python client's (`test/fixtures/python-expected.json`, from
`tool/make_python_expected.py`, and the Python full dump of all 1651
variables).
