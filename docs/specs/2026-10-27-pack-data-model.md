# One pack data model: every battery, charger and monitor speaks the same language

**Status:** steps 1-2 BUILT 2026-11-06 (`feature/pack-model`: `ee062ef`, `d8e13d7`, `a448a15`);
designed 2026-10-27. Goes **before** battery-sources step 2 (BMS), so a BMS is just one
more adapter. Where the build differs from the design below, "As built" at the end says so. Builds on `2026-10-27-battery-sources.md` (step 1 built), `2026-10-26-sessions-and-telemetry-design.md`
(cart_log) and `hardware-profiles.md`.

**Owner:** "lets make sure that the trip data and bms/battery data is not tightly coupled but generic
enough to use a common interface and same math … if the user has an ecobattery say with a bms inside
then that should have the same interface as my lester battery charger even though they are different
the default stuff should be there enough to make these assessments right?"

## What is coupled today (`feature/live-data` at `47699f1`)

| Analysis | Reads | Problem |
|---|---|---|
| Charge sessions: `ChargeDetector` (`packages/cart_log/lib/src/detector.dart`) | `charger.charging`, `charger.ac_present`, `charger.minutes_charging` | A charge only exists if a **Lester-style charger** says so. A lithium cart whose BMS sees 30 A going in records nothing. |
| Charge summary: `ChargeAnalyzer` (`charge_summary.dart`) | `charger.volts/amps/amp_hours/battery_temp_c/soc_pct/stage` | The same: the math is fine, but the inputs name one device. |
| Trip summary: `TripAnalyzer` (`trip_summary.dart`) | `pack.voltage/current/soc_pct` (the **EXCAR controller**), with `invertCurrent` passed in | Energy, sag and resistance only come from the controller. A BMS or shunt measures the pack better and is ignored. |
| Battery health: `evaluateBatteryHealth` (cart_core) | the **Lester's stored history** through `charger_health` | No Lester history means no grade at all. On the live cart today it shows "needs the charge history". |
| SOC estimate (step 1) | `pack.current`, `charger.amp_hours` | Works, but again names the devices. |
| Current sign | profile `invertPackCurrent` applied separately in `CartProfile.packSign`, `SessionLog`, `TripAnalyzer` and `BatteryEstimator` | Four places to get one sign right. |

## The rule

**Analysis code never names a device.** Trips, charges, health, range and SOC read one vocabulary:
`battery.*` for the pack. Device adapters translate what a device says into that vocabulary, once,
with explicit units and **one sign convention**. Adding a battery, charger or monitor means writing
an adapter, never touching the math.

## The common interface: `PackReading`

A plain value in cart_core (pure Dart). Every pack-facing device produces it.

| Field | Unit | Meaning | Lester charger | EXCAR controller | BMS (JBD, ECO, JK, Daly…) | Victron shunt |
|---|---|---|---|---|---|---|
| `voltage` | V | Pack voltage | ✓ (charger output) | ✓ | ✓ | ✓ |
| `current` | A, **+ into the pack**, − out | Pack current | ✓ (charge amps, +) | ✓ (draw, sign flipped here) | ✓ | ✓ |
| `state` | `charging` / `discharging` / `idle` / `full` | What the pack is doing | ✓ from charging + stage | — (current only) | ✓ from current + FETs | ✓ from current |
| `plugged` | bool | A charger is connected | ✓ AC present | — | some (charger-detect bit) | — |
| `stage` | `bulk` / `absorb` / `finish` / `float` / `equalize` / `balance` / `done` | Charger stage | ✓ | — | `balance` while balancing | — |
| `chargeAh` | Ah | Into the pack this charge (a device counter) | ✓ | — | — | — (it has consumed Ah, below) |
| `chargeElapsed` | duration | How long this charge has run (dates a charge the dash joined late) | ✓ | — | — | — |
| `soc` + `socKind` | % + `measured` / `estimated` | State of charge and how much to trust it | estimated | estimated (BDI) | measured | measured |
| `remainingAh`, `fullAh`, `designAh` | Ah | Capacity figures | — | — | ✓ | consumed Ah |
| `tempsC` | list °C | Pack temperatures | one probe | — | ✓ | SmartLithium |
| `cellsV` | list V | Cell voltages | — | — | ✓ | SmartLithium |
| `cycles`, `sohPct` | | Life | (charge count) | — | ✓ | — |
| `protections`, `chargeFet`, `dischargeFet` | | BMS state | — | — | ✓ | — |

- Every field is optional except that a source must give `voltage` or `current` to count as a pack
  source.
- **The minimum for the core assessments is `voltage` + `current` + time.** Any device that gives
  those gets charge sessions, Ah/Wh in and out, sag, resistance and an SOC estimate. Everything
  else (stage, cells, cycles, SOH) enriches the result when present, and is absent (not zero) when
  not.
- So an ECO battery's BMS and the owner's Lester charger produce the same `PackReading`. The ECO
  battery fills more fields.

## How several sources become one pack: `PackFusion` (cart_core)

- Adapters push `PackReading`s:
  - `ControllerPackAdapter` (from `pack.*`: draw positive on the bus becomes + into the pack. The
    profile's `invertPackCurrent` is applied once, earlier, where the controller's readings enter
    the bus, see "As built");
  - `ChargerPackAdapter` (from `charger.*`);
  - `BmsPackAdapter` (from `packages/battery_bms`, step 2);
  - `ShuntPackAdapter` (step 3);
  - the estimator (SOC only).
- **Per field, the freshest value from the highest-ranked source wins.** The ranks are data (a table
  in the cart profile, with defaults), not code: BMS 100, shunt 90, charger 60, controller 50,
  estimate 10. `soc` goes by `socKind`: `measured` beats `estimated`, then rank.
  - Example, owner's cart while charging: voltage/current from the charger (the controller doesn't
    see the charge current), SOC from the estimate.
  - Example, owner's cart while driving: voltage/current from the controller.
  - Example, a BMS cart: everything from the BMS. The controller's current is still on `pack.*` for
    the Controller page.
- The fusion publishes `battery.voltage`, `battery.current`, `battery.state`, `battery.plugged`,
  `battery.stage`, `battery.charge_ah` and the optional fields. Each signal's `source` names the
  adapter that won (e.g. `bms.jbd`), so provenance is on every value.
- **`battery.charge_ah` when no device counts:** the fusion integrates `battery.current > 0` while
  `state == charging`. That's the same timer-over-latest method as the estimate. A BMS cart gets
  "Ah in" without a charger counter.
- **`battery.state` when no device says:** from the current, with hysteresis:
  - `charging` above +1 A for 10 s;
  - `discharging` below −1 A;
  - `idle` otherwise (built as `resting`);
  - `full` only from a device (charger done, BMS 100 % measured) or the estimate's full anchor
    (not built: "full" is the estimate's anchor, `battery.soc_anchor`, not a state).
- Raw device keys (`pack.*`, `charger.*`) stay on the bus for the device pages and the logs.

## The math on the common vocabulary

All in cart_log, pure Dart, versioned (the existing `SessionAnalyzer.version`):

- **Charge sessions (`ChargeDetector` v2):**
  - Opens on `battery.state == charging` (fresh); dated back by `chargeElapsed` when a device gives
    it.
  - Closes on `full`, `idle` or unplugged after the same debounce, and handles lost links and
    restarts the same way as today.
  - Works for the Lester, a BMS, a shunt, or only a controller that sees negative current.
- **Charge summary (`ChargeAnalyzer` v2):**
  - Ah in: the `charge_ah` counter, else ∫current⁺. Wh in: ∫V·I⁺.
  - Peak A, end V (while current flowed), temperatures, SOC start/end with its kind, and time per
    stage when stages exist.
  - BMS extras when present: cell spread at the end, balancing time.
  - The charger's AC line (`charger.ac_volts`) stays an optional extra: it's about the charger, not
    the pack.
- **Trip summary (`TripAnalyzer` v2):**
  - Energy from `battery.voltage × −battery.current` (draw = −current), split into out and regen.
  - Sag, rest volts, the resistance estimate, SOC start/end.
  - Controller temperatures stay `ctrl.*`: they're about the motor controller, which is its own
    generic subsystem.
  - No `invertCurrent` parameter any more.
- **Pack health (new, `PackHealth`, from the dash's own sessions, not one charger's memory):**
  - Capacity:
    - Measured `fullAh`/`sohPct` when a BMS gives them.
    - Otherwise estimated from Ah out between a full charge and the next charge, against the SOC
      drop (better with a measured SOC).
    - The trend over weeks.
  - Internal resistance trend: the median of trips' `r_pack_mohm` per week. A rising trend on
    lead-acid means sulfation or a bad cable.
  - Charge efficiency: Ah in ÷ Ah out since the last full.
  - Charge time and end-voltage trends, cell spread (when cells exist), temperature exposure.
  - Chemistry rules from the profile's `PackChemistry`, not the charger:
    - flooded: watering and equalize reminders;
    - sealed/lithium: never.
  - The Lester's stored history (`charger_health`) becomes **one optional enrichment**: an adapter
    turns its `HistoryRecord`s into the same charge records, adding charges the dash missed while
    off. It's no longer the only way to a grade.
- **SOC estimate:** reads `battery.current`, `battery.charge_ah` and `battery.state` instead of
  `pack.*`/`charger.*`. It runs only when no `measured` SOC source is fresh.

## Stored data

- Sessions already recorded keep their raw `charger.*` / `pack.*` samples. The v2 analyzers read
  `battery.*` and fall back to a fixed legacy map for v1 sessions:
  - `charger.amps` → current (+);
  - `charger.volts` → voltage;
  - `pack.current` → current (sign flipped, with the profile's invert; sessions have no meta, so
    the profile's flag as it is now, which is what v1 used when it summed up);
  - `pack.voltage` → voltage;
  - `pack.soc_pct` / `charger.soc_pct` → SOC (estimated).
- Recomputing old summaries gives the same numbers as v1. A test proves it on the stored fixtures.
- New sessions record `battery.*` (plus a few device extras for the device pages). They stop
  recording the duplicates.

## Tests that hold the line

- **Same math, different devices:**
  - One physical charge (a scripted current/voltage curve) is fed in as a Lester adapter and as a
    fake ECO BMS adapter. The charge summaries must be equal: Ah in, Wh in, duration, end V. The BMS
    one also has cells.
  - The same for a trip, as controller and as BMS.
- **No device names in the math:** an import/grep test that `cart_log` analyzers and `PackHealth`
  reference no `charger.*` / `pack.*` key except through the legacy map.
- **Fusion:**
  - rank and freshness;
  - measured-beats-estimated;
  - provenance in `source`;
  - the one sign convention.
- **Legacy:** v1 fixtures recompute to the same v1 numbers.

## Order

1. `PackReading` + `PackFusion` + controller/charger adapters, publishing `battery.*`. The UI reads
   `battery.*` (arch, Battery app, Trips, Charging) and the estimator moves onto it.
2. cart_log v2 detectors/analyzers with the legacy map, and the "same math" tests.
3. `PackHealth` from sessions. The Battery app grades the live cart without charger history.
4. Then battery-sources step 2: `packages/battery_bms` is just a `BmsPackAdapter` plus the
   scan-and-pick setup, tested on the bench Lossigy (JBD).

## As built (2026-11-06)

Code: `packages/cart_core/lib/src/pack_fusion.dart` (`PackReading`, `PackAdapter`,
`PushedPackAdapter`, `PackFusion`), `pack_adapters.dart` (`ControllerPackAdapter`,
`ChargerPackAdapter`), `packages/cart_log/lib/src/legacy.dart` (`LegacyPackMap`), `extras.dart`
(`ChargerExtras`).

- **Keys** (vehicle_bus): `battery.voltage` (V), `battery.current` (A, + into the pack),
  `battery.state` (`charging | discharging | resting`), `battery.plugged`, `battery.stage`,
  `battery.charge_ah` (Ah), `battery.charge_minutes` (min), `battery.temp_c` (°C, the warmest
  probe), `battery.device_soc_pct` / `_kind` (`measured | estimated`) / `_role`
  (`bms | shunt | charger | controller`). Cells, cycles, SOH, FETs: in `PackReading`, not on the
  bus yet (battery-sources step 2).
- **The sign, once.** `invertPackCurrent` is applied in `ExcarBusSource`, where the controller's
  readings enter the bus (`pack.current`, `drive.power_kw`, the limit check): the Controller page,
  the power meter and the pack model then agree, and `CartProfile.packSign`, the estimate's flip
  and `TripAnalyzer.invertCurrent` are gone. `ControllerPackAdapter` maps draw-positive to the
  pack's + into the pack. A BMS or shunt adapter converts its own sign.
- **Ranks** (`PackFusion.defaultRanks`, overridable): BMS 100, shunt 90, charger 60, controller
  50. A charger's voltage and current rank above the controller only while it charges (its
  `charging` flag or > 1 A); idle, it is the last resort. SOC: measured before estimated, then
  plain rank. Only fresh readings count; a field no device has fresh falls back to a device's last
  known value (stale), else null. Every value keeps its device's `source` and quality.
- **The controller says nothing while `ctrl.link` is `off` or `none`** (as the dash blanks its
  figures then).
- **State.** `charging` after 10 s above +1 A while not moving (`drive.speed_mph` ≥ 1: regen
  down a hill is never a charge), or at once when a device also says it charges; it stays
  `charging` while a device says so and nothing flows out (a charger between stages), else ends
  10 s under 0.5 A. With no current at all, a device's `charging = true` is the state; an idle
  charger alone says nothing.
- **`battery.charge_ah`**: a device counter when there is one, else the current counted from where
  it first rose above 1 A (source `battery.count`).
- **Lone voltage spikes** (`ControllerPackAdapter`): a reading more than 3 V from the last with
  under 30 A of load change is held until a second reading confirms it (40.98 V between 49.97 and
  50.07 V at 0 A on the cart's first trips, 2026-11-06).
- **The estimate** reads only `battery.*`: counts `battery.current`; while charging, the
  `battery.charge_ah` steps × efficiency (a new counter source is a new baseline); passes a
  measured SOC through (`battery.soc_source` = its role, anchor `measured`; 100 = full); full also
  at `equalize`/`balance`, a device's own 100 % while plugged, or (a charge with no stages) by
  **taper**: current ≤ `taperC` × rated Ah at ≥ `taperCellVolts` per cell for 5 min (flooded 0.02 C
  / 2.40 V, AGM/gel 0.02 C / 2.35 V, LiFePO4 0.05 C / 3.45 V). Seeds from `battery.device_soc_*`
  (the charger's only while plugged in).
- **cart_log**: `ChargeDetector` opens/closes on `battery.state` (`battery.plugged` for
  "unplugged", `battery.charge_minutes` to backdate); `ChargeAnalyzer` v2 (SOC end is the dash's
  `battery.soc_pct`; v1 took the charger's); `TripAnalyzer` (still v1: same metrics) and
  `TripDetector` on `battery.*` (the plug rule is `battery.plugged` / `battery.state`); the charge
  and trip charts plot `battery.*` (trip amps as draw). The charger's AC line is the one named
  extra. New sessions record `battery.*` (volts and amps every 2 s, sooner on a 0.1 V / 0.5 A move)
  instead of `pack.*` / `charger.*`.
- **Legacy**: `LegacyPackMap` fills each `battery.*` series a session did not record from its v1
  key (per session type) for analyzers, charts and the live series; also the start of a session
  open across the update. `test/fixtures/legacy_v1_*` (captured with the v1 code) recompute to the
  same numbers.
- **Tests**: `cart_core/test/same_math_test.dart` (one charge and one trip through controller +
  Lester, BMS only, shunt + dumb charger, controller only: same sessions, metrics and SOC),
  `no_device_names_test.dart`, `pack_fusion_test.dart`, `cart_log/test/legacy_test.dart`.
- **Not built**: `PackHealth` (step 3), the BMS driver (step 4), new charts. `ChargerExtras` and
  `LegacyPackMap` are the only device keys left in cart_log.
