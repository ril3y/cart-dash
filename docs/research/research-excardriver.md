# Research: Dart port of the EXCAR FreeMASTER driver (head-unit dashboard)

Scope: planning and analysis only. No files were modified and no hardware was touched. Repo root below is
`/Volumes/External/projects/binextool/bintelli-excar` (abbreviated `excar/`). It is not a git repository.

## TL;DR / recommendation

1. **Port only three commands:** GETINFO `0xC0`, READMEM `0x01` (probe once), and READMEM_EX `0x04`. On this
   controller (TFW-P0301, "CM7 FreeMASTER") only READMEM_EX answers. Leave READVAR out of the Dart encoder: it
   returns INVCMD here, and mcbc12 falls back to READMEM anyway. Write opcodes should not exist in the Dart code
   at all, so there is nothing to block.
2. **Use four pure-Dart packages, laid out like `chargerconnect/packages/lester_*`:**
   - `excar_protocol`: framing, stuffing, checksum, response parser, BoardInfo.
   - `excar_driver`: transaction queue, fallback latches, retries, block planner, identity, scales, faults.
   - `excar_tables`: table model, expression evaluator, decode.
   - Two thin transports: `excar_serial_desktop` (flutter_libserialport) and `excar_serial_android` (a small
     in-app plugin over mik3y/usb-serial-for-android 3.11.0).
3. **Tables:** ship slimmed per-firmware JSON assets. P0301 is 945 KB raw, 328 KB slim, about 27 KB gzipped.
   Add a small "semantic map" (speed, packV, packA, ...) so mini-apps never see RAM addresses.
4. **Poll rate:** the dashboard fast set fits in 2–3 READMEM_EX transactions. That is about 12–16 Hz with the
   FTDI default 16 ms latency timer and about 20–25 Hz with the latency set to 1–2 ms. Recommended: **10 Hz fast
   tier, 1 Hz slow tier, 0.1 Hz odometer.** The Python client's roughly 57 ms per transaction comes from its
   `read(64)` with a 50 ms timeout, not from the link.
5. **Fault-history analog fields are not garbage.** The current fields are internally consistent:
   `mot_cur` equals the RMS of the iu/iv/iw snapshot to within about 1 %. The cart has an **ACIM** motor
   (MotType 2, magnetizing current 88 A), so 40–230 A RMS at standstill in run state 6 is physically possible.
   The speed field and the `0.87 V` record are still unexplained. Treat these fields as "unverified" in the UI.

---

## 1. Minimal read-only driver surface

### 1.1 Framing (from `excar/python/excar/protocol.py`, `excar/protocol/protocol.md`, reanalysis §1)

```
host -> target   2B CMD [LEN] DATA... CS      LEN only when CMD < 0xC0
target -> host   2B STS DATA... CS            no length byte; caller knows expected size
CS  = (-sum(CMD..DATA)) & 0xFF  (sum of everything after SOB incl. CS == 0 mod 256)
stuffing: every 0x2B after the SOB is sent twice (CMD..CS), receiver drops the duplicate
STS >= 0x80 -> error, no data; STS bit 0x40 -> a length byte follows (variable replies; unused by reads)
```

Port as-is. Two encoding details:
- A READMEM size of 43 (0x2B) is itself stuffed. The checksum can also be 0x2B: the hw capture has
  `tx 2b 04 05 0c c0 00 00 00 2b 2b` (`excar/captures/hw/2026-10-17-faults.hex`, line 30). Unit-test both
  cases.
- GETINFO's cmdBuffSize is 0x2B, so the reply carries the stuffed pair `2b 2b`.

Frames this controller accepts (all verified in `excar/captures/hw/2026-10-17-live.hex`):

| op | TX | RX (OK) |
|---|---|---|
| GETINFO | `2b c0 40` | `2b 00` + 35 bytes + CS (protVer 3, cfgFlags 0, busW 1, cmdBuf 43, "CM7 FreeMASTER") |
| READMEM (16-bit addr) | `2b 01 03 <n> <aLo> <aHi> CS` | **`2b 81 7f` INVCMD** on this firmware |
| READMEM_EX | `2b 04 05 <n> <a0> <a1> <a2> <a3> CS` | `2b 00 <n bytes> CS` |

Response parser (`ResponseReader`, protocol.py) behaves as follows; port it as a byte-at-a-time state machine:
- SOB-SOB is a literal 0x2B. SOB followed by a non-SOB byte starts a new frame.
- The frame is complete at `1 + (ok ? expected : 0) + 1` bytes; then verify the sum.
- On a checksum mismatch, throw `ChecksumError`. The caller retries.

Two receive-side features exist in mcbc12 but are not needed:
- Echo suppression (reanalysis §1: "skips a frame whose first byte equals the last sent command"). The FT232R is
  full duplex and no echo was observed. Keep it as a flag defaulting to off.
- The `0x40` length-byte status. No read reply uses it. Parse it defensively anyway: if STS < 0x80 and
  STS & 0x40, read LEN and then the data.

### 1.2 Fallback chain (reanalysis §1, `controller.py` `read_var`/`read_mem`)

mcbc12 does READVAR16 → READVAR16_EX → READMEM → READMEM_EX, latching each refusal for the connection. For the
Dart driver:

```
connect():
  GETINFO (retry until valid; no reply => "turn key fully ON")
  if cfgFlags & 0x08 (protVer>=3): force EX
  probe READMEM 16 bytes @0x7A (identity block)
     INVCMD -> latch useEx=true; retry same read as READMEM_EX
     INVCMD again -> fatal "unsupported target"
  cache {description, fwId, fwVer} -> {useEx:true} so the next connect skips the probe
```

This saves the four INVCMD round trips the Python client spends on every connect (capture lines 5–12).
READVAR is never sent.

Do **not** set the latch from a single INVCMD that arrives in the middle of a session. INVCMD is the only
status that changes the driver's behaviour. Two bit flips could forge one, because the sum check is weak (see
§1.4). Latch only during the connect probe.

### 1.3 Chunking

- Max READMEM payload: Python uses `cmd_buff_size - 1` = **42**. mcbc12 uses `min(size, cmdBuffSize)` = **43**,
  rounded down to dataBusWdt (reanalysis §1). Use 42 until 43 is confirmed (open question Q1).
- Address advances by `n / dataBusWdt`, and dataBusWdt is 1 here.
- On STS 0x83–0x86 (CMDTOOLONG / RSPBUFFOVF / INVBUFF / INVSIZE), halve the chunk and retry, down to a floor of
  8 (`read_mem`).

### 1.4 Retries, timeouts, checksum, noise

Evidence the line is noisy:
- `research/usb-interface.md`: about 2 of 3 early GETINFO replies had single-bit 0→1 flips.
- The live capture has `rx 2b 00 00 00 02` and `rx 2b 00 00 02 00`, both caught by the checksum and retried
  (`2026-10-17-live.hex` lines 49, 70). That is roughly 2 bad frames in 26, about 8 %.

Policy:
- **Never repair a frame. Retry the identical frame.** (Owner rule, matches mcbc12.)
- The Python defaults (`retries=15`, `response_timeout=0.3 s`) can stall up to **4.5 s** per transaction. That
  suits a dump but not a dashboard.
  - **Live lane:** 3 attempts, then mark the values *stale* and move on.
  - **Bulk lane** (identify, scales, history): 15 attempts, as mcbc12 does.
- **Timeout:** end each attempt as soon as the frame is complete. The deadline is
  `wire_time(n) + latency_timer + 30 ms`, which is about 60–80 ms. Do not block on a fixed-size read: that is why
  the Python capture shows a flat ~57 ms per transaction.
- **Purge input before every send.** mcbc12 calls `PurgeComm` and Python calls `reset_input`.
- **Reconnect** after more than 3 consecutive failed transactions: close, reopen and re-identify. This matches
  the vendor's `m_fmstrErrCnt > 3 → INIT` (reanalysis §4).
- **The checksum is weak.** It is a plain mod-256 sum.
  - Any single-bit error is detected.
  - **Two flips that add to 256 are not.** The observed flips are mostly 0→1, so two bit-7 flips (+128 +128)
    pass. Bit-6 flips in two bytes plus a bit-7 flip pass too.
  - Add cheap plausibility gates after decode:
    - Clamp-reject values outside the table MIN/MAX.
    - Reject a speed jump above X rpm in 100 ms.
    - For the history, counter and identity blocks, **read twice and require byte equality**.
  - A rejected frame counts as a retry, not a repair.

### 1.5 Session data the driver reads once (Python `Controller.identify`/`load_table`)

1. **Identity:** a single READMEM_EX of 18 bytes at 0x7A covers FrameID…EncType (u16 LE, addresses 122–139).
   On the owner's cart this gives:
   - FrameID 0, ConfigID 149, SWID 4, SWVer 201, MotID 19, MotType 2
   - **FWID 3, FWVer 1 → `TFW-P0301`**, EncType 1
2. **SCALE vars** (raw values, substituted as `U16<Name>` in formulas) and the six **POINTER** vars, read as
   blocks. Captured values from `captures/dumps/2026-10-17-full.json`:
   - VoltageScale 100, CurrentScale 10, RpmScale 1, TorqueScale 10
   - FaultStatusPointer 0x12F0, AlarmStatusPointer 0x12F8
   - FaultHistoryPointer 0x1300, AlarmHistoryPointer 0x1400
   - FaultCountersPointer 0x1500, AlarmCountersPointer 0x157C

   Cache these per `(table, identity)`, but re-read them on every connect. They are cheap: about 5
   transactions.

## 2. Packaging the var tables

Source files: `excar/protocol/vartables_excarlive/TFW-P0301_VarTable.parameters.json` and `...faults.json`. The
ExCarLIVE copy takes precedence; ICONLive (`protocol/vartables/`) is used only as a fault-name fallback for
undefined bits (`session.py`).

Sizes measured here:

| | raw | gzip -9 |
|---|---|---|
| P0301 parameters | 945 KB | 62 KB |
| all 16 excarlive files | ~9.6 MB | 472 KB |
| **P0301 slimmed** (15 keys, rows with ram_addr) | 328 KB | **27 KB** |

Rows have 25 keys:
`access, auth, conceal, description, display_name, ee_addr, enum, format, group, group_index, index, initial,
is_display, len, max, min, ram_addr, ram_addr_hex, retain, scale_formula, special, tips, type, unit, var_name`.

Proposal:
- **A build-time generator** in the excar repo (Python, offline) writes `assets/excar/tables/TFW-P03xx.json` with:
  - var_name, ram_addr, type, len, scale_formula, unit (the labels live in UNIT), special, access,
    display_name, enum, format, min, max, group, index
  - `{"schema":1, "source":"ExCarLIVE 4.4.0", "sha256":...}` metadata

  Ship P0300–P0304 at about 30 KB gz each. Add `faults/TFW-P03xx.json` (72 rows: code, FaultIndex,
  AlarmIndex, Name, EffectOfFault, Remedy, English only) plus a merged ICONLive fallback.
- **A semantic map** (`assets/excar/dash_map.json`): `{"speed_rpm":"MotorSpeed", "pack_v":"DCVoltage",
  "pack_a":"DCCurrent", "soc_pct":"BatBdiPercentage", ...}` per table. Mini-apps subscribe to semantic keys, so
  firmware differences stay inside the driver.
- **Package boundary:** `excar_tables` stays pure Dart and takes a `TableSource` interface
  (`Future<String> load(name)`):
  - the app implements it with `rootBundle.loadString`
  - tests use `File`
- **Expression evaluator:** Python uses `ast`. Dart needs a roughly 60-line recursive-descent parser for
  numbers, `U16<Name>`, `+ - * /`, unary minus and parentheses. That grammar covers every scale/MIN/MAX cell per
  `protocol/data-format.md`. `is_display` (`=`, `or`) is only needed for a parameter browser, so defer it.
- **Decode rules to port** (`decode.py`, `data-format.md`):
  - `value = raw × scale`, rounded to `format % 10` decimals
  - labels come from `n:LABEL` lines in UNIT
  - type map `UWord16 H / Word16 h / Frac16 h / UWord32 I / Word32 i / Frac32 i / acc32_t i / UWord8 B / Word8 b`
  - LE unless cfgFlags & 1

## 3. Dashboard telemetry and achievable poll rate

All rows below come from `captures/dumps/2026-10-17-full.json` (TFW-P0301, parked, key on). All are `rw=4`
(read-only).

| tier | var | addr | type | scale | parked value |
|---|---|---|---|---|---|
| fast | KSIVoltage | 0x0206 | U16 | 1/VoltageScale | 50.27 V |
| fast | **DCVoltage** (pack V) | 0x0208 | U16 | 1/VoltageScale | 50.41 V |
| fast | **DCCurrent** (pack A, signed; regen < 0) | 0x0212 | I16 | 1/CurrentScale | 0.0 A |
| fast | MotorCurrent | 0x0216 | U16 | 1/CurrentScale | 0.0 A |
| fast | MotorTorque | 0x021A | I16 | 1/TorqueScale | 0 Nm |
| fast | **MotorSpeed** | 0x021E | I16 | 1/RpmScale | 0 rpm |
| fast | BrakeOpening / **ThroOpening** | 0x0254 / 0x0256 | I16 | 1 | 0 % |
| fast | MotDirReq | 0x024E | U16 | — | 0 |
| fast | VehSpeedKmh | 0x02F2 | I16 | 1/10 | 0.0 km/h (not yet seen while moving) |
| slow | IGBTTemperature / BoardTemperature / MotorTemperature | 0x020A / 0x020E / 0x0210 | I16 | 1 | 35 / 62 / 30 °C (inside the fast block anyway) |
| slow | ActiveFault, PreChargeState, BrakeState | 0x0234, 0x023C, 0x0246 | U16 | — | 0, 4, 0 |
| slow | ChargeLinkState, LowSpeedModeState, HpdSroState | 0x0262–0x0267 | U16 | — | 0, 0, 0 |
| slow | KeyState, CarState | 0x02F8, 0x02FA | U16 | — | 3, 1 |
| slow | **BatBdiPercentage** (controller SOC) | 0x0334 | U16 | 1/100 | 96.2 % |
| slow | EMBrakeState | 0x0336 | U16 | label 1:ON | 1 |
| slow | FwdDI, RevDI, ChargeLinkDI, LowSpdModeDI, EcoModeDI | 0x01DA–0x01E3 | U16 | — | 0,0,**1**,0,0 |
| slow | ThrottleDI, BrakeDI | 0x01F8, 0x01FA | U16 | — | 0, 1 |
| slow | active fault/alarm masks | 0x12F0–0x12FF (16 B) | 4×u32 | — | 0 |
| v-slow | OperatingTime | 0x0040 | U32 | 1/3600 h | 78.8 h |
| v-slow | TotalMeater (ODO) | 0x005C | U32 | 1/10 km | 232.8 km |
| static | FwdSpeedLimit / LSM / MSM, VehFwdSpeed | 0x0A1A…, 0x0AC2 | — | — | 5341 rpm = 41.1 km/h (25.5 mph) HSM |

Speed can also be derived as `MotorSpeed / 14.2 × π × 0.58 m × 60 / 1000` km/h (gear ratio and tyre from
`captures/dumps/2026-10-17-summary.md`). This cross-checks VehSpeedKmh, which reads 0 while parked and has not
been validated in motion.

**Block plan** (≤ 42 B, gap ≤ 16, as in `Controller.plan_blocks`):

| block | span | bytes | contents |
|---|---|---|---|
| F1 | 0x0206–0x022F | 42 | KSI, DC V, temps, DC A, motor A, torque, motor rpm, shaft speeds |
| F2 | 0x0246–0x0257 | 18 | BrakeState, MotDirReq, Brake/Throttle opening |
| F3 | 0x02F2–0x02F3 | 2 | VehSpeedKmh (drop it once rpm-derived speed is verified) |
| S1 | 0x01DA–0x01FB | 34 | DIs |
| S2 | 0x0234–0x0267 | 2×≤42 | ActiveFault…HpdSroState |
| S3 | 0x02F2–0x02FB + 0x0334–0x0337 | 10 + 4 | key/car state, SOC, EMB |
| S4 | 0x12F0 | 16 | fault + alarm masks |

**Timing estimate at 38400 8N1.** One byte takes 10 bits / 38400 = 0.26 ms. A READMEM_EX transaction of n data
bytes is 9 bytes TX + (n+3) bytes RX:

| n | wire bytes | wire ms |
|---|---|---|
| 2 | 14 | 3.6 |
| 18 | 30 | 7.8 |
| 34 | 46 | 12.0 |
| 42 | 54 | 14.1 |

Per-transaction overhead:
- USB full-speed scheduling: about 1–2 ms.
- FT232R latency timer: replies shorter than 62 bytes wait for the timer. The default is 16 ms, so 8 ms on
  average and 16 ms worst case.
- Controller turnaround: unknown, guess 1–5 ms.

Resulting rates:

| configuration | per cycle | rate |
|---|---|---|
| fast tier F1+F2+F3, default 16 ms latency | ~26 ms wire + 3×(8–16) + 3×~3 ≈ 60–85 ms | **12–16 Hz** |
| fast tier, latency timer 1–2 ms | ~40 ms | **~25 Hz** |
| fast tier + 1/10 of the slow tier, with 10 % retry budget | — | **10 Hz comfortable** |

Recommendation: 10 Hz fast tier and 1 Hz slow tier (S1–S4 spread over the 10 cycles), with ODO and runtime every
10 s. Use the priority-lane pattern already used in `chargerconnect/packages/lester_protocol/lib/src/transaction_engine.dart`:
the live poll is normal priority and history/dump work is low priority, so a dump never starves the gauges.

The Python capture's ~57 ms per transaction (for example capture lines 13–28: 2-byte reads at about 58 ms
intervals) is the 50 ms pyserial `read(64)` timeout in `controller.transact`. The Dart port will not have that
cost, because it completes on frame parse.

## 4. Serial transport options

### Android (head unit, FTDI FT232R VID 0x0403 / PID 0x6001)

| option | status | FTDI | latency timer | notes |
|---|---|---|---|---|
| **mik3y/usb-serial-for-android** (Java lib) | release **3.11.0, 2026-07-18**, MIT, JitPack | FT232R/FT232H/FT2232H/FT4232H/FT230X/FT231X | **yes**: `FtdiSerialPort.setLatencyTimer()` / `getLatencyTimer()` (SET_LATENCY_TIMER_REQUEST 9) | most maintained; no first-party Flutter wrapper |
| `usb_serial` 0.5.2 (pub, bessems.dev) | published about 2 years ago; repo altera2015/usbserial last commit 2024-12-01 | yes, via felHR85/UsbSerial (last commit **2023-04-29**) | not exposed (no latency code found in felHR85 `FTDISerialDevice`) | most-used Flutter option, but stale |
| `flserial` 0.7.3 (glpro.pl) | published about 2 months ago, last commit 2026-07-20 | lists FTDI FT232 (Android USB Host via platform channel) | unknown | also covers macOS (termios) and web; single small vendor, unproven |
| `flutter_usb_serial_manager` 0.0.7 / `skio_usb_serial` beta | — | — | — | immature; skio says its Android backend is untested on real hardware |
| `flutter_libserialport` on Android | — | — | — | needs `/dev/ttyUSB*` (kernel `ftdi_sio` + root/SELinux). Possible on some rooted head units, but don't rely on it |

**Recommendation:** write a roughly 150-line in-app Kotlin plugin over usb-serial-for-android 3.11.0, using a
MethodChannel for open/close/write/setParams and an EventChannel for RX chunks. It should:
- open 38400 8N1 and set DTR on (`transport.py`: vendor asserts DTR)
- call `setLatencyTimer(1)`
- register `USB_DEVICE_ATTACHED` with a `device_filter.xml` for 0403:6001

The launcher then gets the attach intent, and "use by default" removes the permission prompt after the first
grant. Fallback if time is short: `usb_serial` 0.5.2, accepting the 16 ms latency (still more than 10 Hz).

### macOS desktop (Mac mini dev)

- **`flutter_libserialport` 0.6.0** (jpnurmi; repo last commit 2026-06-05; Linux/macOS/Windows/Android) builds
  libserialport through Flutter's build system. Open `/dev/cu.usbserial-CCC0GAUG` (Apple's built-in FTDI driver,
  `research/usb-interface.md`) and read with `SerialPortReader.stream`.
- The latency timer is not settable through libserialport on macOS; plan for about 16 ms.
- The macOS app sandbox needs the `com.apple.security.device.serial` entitlement (or sandbox disabled for dev).
- `flserial` is the alternative if one package for both platforms is wanted.

### Android emulator on Apple Silicon

USB passthrough is impractical. Use a **TCP byte bridge** instead:
- a 20-line Dart or Python script on the Mac that forwards `/dev/cu.usbserial-*` to TCP :5331
- the emulator reaches the host at `10.0.2.2:5331`

Expect about 1 ms of extra latency. This exercises the same driver on Android with the real controller.

## 5. Transport abstraction (same driver on Mac, Android, tests)

Mirror `lester_protocol/lib/src/transport.dart`:

```dart
abstract interface class SerialLink {
  String get id;                         // "/dev/cu.usbserial-CCC0GAUG", "usb:0403:6001:CCC0GAUG", "tcp:10.0.2.2:5331"
  LinkState get state; Stream<LinkState> get states;
  Future<void> open({int baud = 38400}); // 8N1, no flow control, DTR on
  Future<void> close();
  Future<void> write(Uint8List bytes);
  Stream<Uint8List> get input;           // raw RX chunks, any size
  Future<void> purgeInput();             // drop buffered RX (PurgeComm equivalent)
}
abstract interface class SerialLinkProvider {   // discovery: list/attach/detach
  Stream<List<SerialPortInfo>> watch();         // vid/pid/serial; filter 0403:6001 "CC-CBL-EXCSE"
  SerialLink linkFor(SerialPortInfo p);
}
```

Implementations:
- `LibSerialPortLink`: desktop.
- `AndroidUsbSerialLink`: method/event channel.
- `TcpSerialLink`: emulator, bench.
- `SimulatedExcarLink`: port of `python/excar/simulator.py`, driven by the full dump so the UI demos with no cart.
- **`ReplayLink`**: feeds `captures/hw/2026-10-17-*.hex` (`<t> tx|rx <hex>`). Golden tests use these real
  frames, including the bit-flipped ones.

The driver owns one serial transaction engine (single in-flight request, priority lanes) and exposes:

```dart
class ExcarController {
  Future<ExcarInfo> connect();                 // GETINFO, identity, table, scales, pointers
  Stream<ExcarSnapshot> live({Duration fast = 100ms, Duration slow = 1s});
  Future<ExcarFaults> faults();                // masks + history + counters (bulk lane, read twice)
  Future<Map<String,num>> readVars(List<String> names);
}
```

A read-only guarantee is enforced at three layers:
1. The opcode allowlist in `encodeCommand` is {C0, C8, 01, 04} only, and nothing else can be constructed.
2. There is no write API.
3. A unit test asserts that no constructed frame has CMD ∉ allowlist.

## 6. Fault-history analog fields (known-bad decode; fix later)

Layout used today (`faults.py`, `_REC = "<HHIHhHhhhhHhH"`, 9 × 28 B + lastIdx@252 + crc@254) matches the vendor
`DataAccess.FaultInfoUpdate` field list:
`excar/reversing/decompiled/ilspy/excar440/TERCEL_LIVE_V13/DataAccess.cs:1927`. The fields are:
- u16Code, (sub), u32Time, u16MCState, i16MotSpeed / RpmScale
- u16MotCur, i16MotUCur, i16MotWCur, i16DCCur, each / CurrentScale
- i16MotTemp, u16DCVolt / VoltageScale, i16IGBTTemp

The raw blocks were rebuilt here from `captures/hw/2026-10-17-faults.hex`. Every byte was present and every
frame passed the checksum.

```
alarm slot0  44 00 00 00 2d 43 04 00 06 00 da 01 b3 01 a1 fd 85 01 3b 00 1e 00 9a 13 1c 00 00 00
             code 68, t 279341, state 6, spd 474, Imot 43.5, Iu -60.7, Iw 38.9, Idc 5.9, Tm 30, Vdc 50.18, Tigbt 28
alarm slot8  ... spd 153, Imot 230.2, Iu 317.7, Iw -214.5, Idc 41.7, Vdc 49.47
fault slot1  11 00 00 00 f7 1c 04 00 06 00 45 00 3e 03 fb ff 17 fc 27 06 1e 00 57 00 1f 00 00 00
             code 17, spd 69, Imot 83.0, Iu -0.5, Iw -100.1, Idc 157.5, Vdc 0.87 (raw 87)
```

Findings:
1. **The current fields check out.** Take iv = −(iu+iw) and compute `sqrt((iu²+iv²+iw²)·2/3)/√2`:

   | record | computed | stored `mot_cur` |
   |---|---|---|
   | alarm slot 0 | 43.5 A | 43.5 A |
   | alarm slot 8 | 229.2 A | 230.2 A |
   | fault slot 1 | 81.9 A | 83.0 A |

   So the field order and CurrentScale = 10 are right for currents, and the u/w fields are an instantaneous
   phase-current snapshot.
2. **The large current while parked is plausible.**
   - The motor is an ACIM: MotType 2, `ACIMMotorMagniCurrent` 88 A, `ACIMNomiRs` present.
   - Every non-zero record has `mc_state 6` (likely PWM/run). The `mc_state 1/2` records are all zeros.
   - The likely sequence: at key-on with F/R in Forward (GearFault 68, HPD/SRO 47), the drive magnetized or
     held the motor. 40–230 A RMS at standstill and 6–42 A DC at 50 V (0.3–2 kW of losses) fit that.

   "Impossible current" is probably a wrong assumption, not a wrong decode.
3. **Speed is still suspicious.** Records show −216…474 rpm while parked; 474 rpm is about 3.6 km/h. For an ACIM
   under FOC this could be stator or synchronous speed (slip) rather than shaft speed, or encoder noise at
   standstill. Live tables have three candidates: `MotorSpeed` 0x021E, `ShaftSpeed` 0x022A and
   `ShaftSpeedActFiltered` 0x0228. Open question Q4.
4. **`dc_voltage 0.87 V` with 157.5 A** (UnderVoltage 17, fault slot 1) cannot be a terminal voltage at which
   the drive was still running. Possibilities:
   - a capture after collapse or brown-out
   - a different scale for this field
   - a firmware-side zeroing quirk

   The sibling record 3 s later shows 30.2 V @ 77.2 A, which is plausible.
5. **Time is not monotonic across slots.** Alarm ring times are 279330, 340, 349, 330, 337, 341, 346, 346, 331.
   The most consistent explanation is that OperatingTime is persisted coarsely and loses unsaved seconds at
   key-off: each of several key cycles this morning restarted at about 279330. So order by ring slot, not by
   `time_s`, and show times as "≈".
6. **Ordering bug (minor).**
   - The vendor loop starts at `lastFltIndex`, which is the newest record (fault ring: last_index 2 = newest at
     269562 s), then wraps forward. That is newest first, then oldest→.
   - `faults.chronological` starts at `last_index+1`, which gives a true oldest→newest order. That is better,
     but the docstring "order used by the vendor tool" is wrong.
   - Also mirror the vendor's `lastIdx > 8 → 0` guard.
7. **Port rule:** keep the raw 28-byte record and all raw words in the Dart model. Expose decoded analog fields
   with `confidence: unverified` (except code, time, state and the currents). Read the 256-byte block twice and
   require equality before showing it, because of the weak checksum. Do not show RPM or Vdc from history on the
   main dashboard.

## 7. Open questions

- **Q1** Does READMEM_EX accept 43-byte reads (mcbc12 does `min(size, cmdBuffSize)`), or only 42? Test with one
  read when the owner next connects.
- **Q2** Actual controller turnaround and FT232R latency on macOS and on the head unit. Measure with the Dart
  replay/timing log on the first live session to settle the 10 vs 20 Hz question.
- **Q3** Does `VehSpeedKmh` populate while driving? If so, drop the rpm-derived speed or use it as a cross-check.
- **Q4** History speed and `0.87 V` semantics. Compare against a live `MotorSpeed`/`ShaftSpeed`/`DCVoltage`
  recording during the next naturally occurring alarm, such as key-on in Forward. Do not induce faults.
- **Q5** Head unit specifics: Android version, whether it has USB host/OTG on the port the cable uses, power to
  the FT232R (bus-powered 90 mA), and whether the stock firmware lets a launcher keep the USB permission across
  reboots.
- **Q6** Noise source (2/3 bad GETINFO on the first try vs. about 8 % later via hub). The head unit shares the
  cart's 12 V/48 V ground with the controller, so an isolated USB adapter or ferrite may be needed. Don't build
  any hardware until the pinout and levels are known (`research/physical-layer.md`).

## 8. Side note on the 25 mph question (from data already captured)

`FwdSpeedLimit` (HSM) is 5341 rpm, which with ratio 14.2 and tyre 0.58 m gives **VehFwdSpeed 41.1 km/h ≈
25.5 mph**. The full-throttle acceleration ramp is 9 s in HSM (`captures/dumps/2026-10-17-summary.md`). A fast
run to about 20 mph followed by a slow creep to 25 is consistent with the ACIM's torque falling off at high rpm
(the motor current limit tapers to 132 A at 6000 rpm), on top of the configured ramp. 25.5 mph is the
programmed cap. Raising it would need a write, which is out of scope and blocked.

## Sources

- excar/python/excar/{protocol,controller,transport,session,faults,decode,vartable,telemetry}.py
- excar/protocol/protocol.md, excar/protocol/data-format.md
- excar/reversing/reanalysis-2026-10-17.md, excar/reversing/fault-recovery.md
- excar/reversing/decompiled/ilspy/excar440/TERCEL_LIVE_V13/DataAccess.cs:1927 (FaultInfoUpdate)
- excar/research/usb-interface.md
- excar/captures/hw/2026-10-17-{live,faults,dump}.hex, excar/captures/dumps/2026-10-17-full.json, -summary.md
- excar/protocol/vartables_excarlive/TFW-P0301_VarTable.{parameters,faults}.json
- chargerconnect/packages/lester_protocol/lib/src/{transport,transaction_engine}.dart
- [usb_serial on pub.dev](https://pub.dev/packages/usb_serial)
- [flutter_libserialport on pub.dev](https://pub.dev/packages/flutter_libserialport)
- [flserial on pub.dev](https://pub.dev/packages/flserial)
- [mik3y/usb-serial-for-android](https://github.com/mik3y/usb-serial-for-android) (FtdiSerialDriver.java setLatencyTimer; release 3.11.0, 2026-07-18 via GitHub API)
- [felHR85/UsbSerial](https://github.com/felHR85/UsbSerial) (last commit 2023-04-29)
- [flutter_usb_serial_manager](https://pub.dev/packages/flutter_usb_serial_manager), [skio_usb_serial](https://pub.dev/packages/skio_usb_serial), [flusbserial](https://pub.dev/packages/flusbserial)
