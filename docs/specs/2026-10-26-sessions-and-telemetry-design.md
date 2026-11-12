# Sessions and telemetry: charge curves, trips, and battery analysis

**Status:** slices 1 (charges, `packages/cart_log`) and 2 (trips, see `2026-10-26-trips-app.md`)
built, 2026-10-26; slices 3–5 are design. Owner's goals, in their words: show voltage and current
graphs during a charge (like the Charger Link phone app) and keep them; log trips ("a trip is turn on,
drive, turn off"), with GPS and controller data; use both to analyse the charger, batteries and (later)
BMS performance; make it modular so new drivers (BMS, other chargers) slot in.

## Why the head unit is the right place

- The Lester charger stores only a **summary per charge** (charger-kit `ChargeCycle` says so: "the
  curve exists only if a client was connected"). The voltage/current curve has to be sampled live,
  over BLE, for the whole charge.
- On a phone that means staying near the cart for hours. The head unit is always there and always
  connected (Dual BT, 2026-10-26), so it can record every charge.
- The head unit also sees the controller (USB) and GPS at the same time, so it can join "what the
  battery took in" (charge) with "what the cart used" (trip). Nothing else can.

## What already exists (reuse, don't duplicate)

| Piece | Where | Reuse |
|---|---|---|
| Live charge-curve recorder + SQLite store (samples, cycles, history) | Charger Link app: `chargerconnect/app/lib/services/cycle_recorder.dart`, `charge_log.dart` | Move the generic parts into charger-kit so both apps share them |
| Charge graphs | Charger Link `ui/widgets/charge_graph.dart`, `telemetry_chart.dart` (fl_chart) | Same: shared chart components |
| Battery health from charger history | charger-kit `charger_health` | An analyzer in the new pipeline |
| Trip totals (this drive / since charge) | Cart Dash `lib/src/trip/trip_meter.dart` | Becomes the live view of the current trip session |
| All signals on one bus with units | `vehicle_bus` keys (`charger.volts`, `charger.amps`, `pack.*`, `drive.*`, GPS) | The recorder's only input |
| Driver selection from the cart profile | `docs/specs/hardware-profiles.md` | The charger/controller/BMS "drivers" |

## The modular pipeline

```
 drivers ──► vehicle bus ──► recorder ──► store ◄── session detectors
 (controller,   (signals +      (policy per     (SQLite)      (trip, charge, …)
  charger,       metadata)       signal)            │
  BMS, GPS,                                         ▼
  head unit)                                   analyzers ──► metrics, trends
                                                    │
                                                    ▼
                                          charts / panes / widgets / mini-apps
```

Each box only talks to its neighbours, so a new driver, detector, analyzer or chart is added without
touching the others.

### 1. Drivers publish signals with metadata

- Drivers are chosen by the cart profile (controller: `excar-usb`; charger: `lester-ble`; later BMS,
  e.g. `jbd-ble`; GPS and head-unit inputs from the head unit profile).
- Every value a driver publishes is a bus key whose `KeySpec` says its unit, kind (number / flag /
  text), lane (fast/slow) and a **recording hint** (default sample interval and change deadband).
- A driver also declares **capabilities** the UI keys off: a charger driver with `liveCurve` (volts +
  amps published while charging), `stages`, `history` (its own stored summaries), `commands`. A BMS
  driver adds `cells` (per-cell volts), `temps`, `balancing`. The Charging pane, Battery app and
  widgets show only what the active drivers provide.

### 2. Recorder

- One service subscribes to the bus and writes samples to a local store. Read-only toward hardware:
  it only observes the bus.
- **Per-signal policy:** record on change past a deadband, plus a heartbeat at most every N seconds,
  plus a faster rate while a session that cares about the signal is open (e.g. charger volts/amps
  every 5 s while charging; controller current/volts every 1 s while a trip is open).
- **Store:** SQLite in app storage (`sqlite3` with bundled libs; works on Android and the Mac dev
  build). Tables: `signals` (key, unit), `samples` (t, signal, value), `sessions`, `metrics`.
  Rough size: a charge (8 h × 4 signals × 1/5 s) ≈ 23 k rows; a 30-minute trip at 1 Hz × ~12 signals
  ≈ 22 k rows. A year of daily use fits in tens of MB; raw samples can be thinned to 1/min after
  N days while session summaries are kept forever.
- **Durability:** flush on ACC off / `READY_GO_SLEEP`, and write in small transactions so a power cut
  loses seconds, not a session.

### 3. Sessions (pluggable detectors)

A session is a time span with a type, its source, and a summary filled in when it closes.

- **Trip** (golf-cart definition): starts at **key on**, ends at **key off**. Sources, best first:
  controller key/KSI state (`KeyState`, `KSIVoltage`), controller link up/down, head unit
  `ACC_ON`/`ACC_OFF`. Parked time inside a trip stays in the trip. Carries GPS track + controller
  signals.
- **Charge:** starts when the pack is charging (`battery.state`, whatever sees it: since
  2026-11-06, `2026-10-27-pack-data-model.md`), ends when it stops or a charger reports AC
  unplugged. Start time is backdated with the Lester "minutes charging" count when the head unit
  connects mid-charge (charger-kit already does this). Carries the curve, stages, Ah, AC volts,
  battery temperature.
- **Later:** BMS balance events, fault events (point sessions holding the controller's fault
  snapshot), idle/parked drain.

### 4. Analyzers (pure Dart, versioned)

Run when a session closes, results stored as metrics so trends are cheap.

- **Trip:** distance (odometer), energy out and regen (Wh), Wh/mi, peak/average current, minimum
  voltage (sag), estimated pack resistance from voltage drop on current steps, temperatures, route.
- **Charge:** Ah and Wh in, time in each stage, peak current, end voltage, AC volts, temperature,
  and **charge factor** (Ah in ÷ Ah out since the previous charge, from the trips in between).
- **Across sessions (battery health):** usable capacity per cycle, charge-factor trend, resistance
  trend, Wh/mi trend, plus the existing `charger_health` findings from the charger's own history.

### 5. Views

- A generic **time-series chart** (multiple signals, two axes, stage/phase bands, live mode that
  scrolls) driven by a small declarative spec: `{session, signals, axes, bands}`. Built once, used by:
  - **Charging:** live curve during a charge; list of past charges; charge detail (curve + metrics).
  - **Trips app:** trip list; trip detail (map track + speed / current / voltage charts).
  - **Battery app:** trends over cycles.
  - **Home widgets:** last charge curve, last trip, sparklines.
  - **Mini-apps** later, through the read-only API (a chart catalog widget fed session data).
- Export: CSV per session (for the blog, spreadsheets, or analysis on the Mac); optional sync to the
  home server later.

## Where the code lives

- **charger-kit:** the Lester-specific curve recording stays in `lester_protocol`; the generic charge
  session + analysis moves into a shared package so Charger Link and Cart Dash use the same code.
- **New Cart Dash package (e.g. `cart_log`):** recorder, store, session detectors, analyzer interface.
  Pure Dart except the SQLite adapter.
- **cart_ui:** the chart components.
- **Drivers** (controller, charger, BMS) stay behind the cart profile's driver selection.

## Must check on the cart before building charge logging

1. **Does the head unit stay powered and awake while charging with the key off?** If the 12 V supply
   or the QF sleep (ACC off → `READY_GO_SLEEP` → deep sleep) cuts it, there is no live curve. Test:
   key off, plug in the charger, watch whether adb and Cart Dash stay alive. If it sleeps: Cart Dash on
   the vendor sleep whitelist, keep-awake while the charger reports AC, or (last resort) a wake on
   charger connect. Head-unit draw from the pack while charging is harmless; while parked unplugged
   it is not, so "stay awake" must be tied to charging.
2. Whether the controller link stays up during charging (Lester interlock), which decides whether pack
   volts/current come from the controller as well as the charger.
3. GPS fix outdoors (indoors it never got one).

## Slices

1. **Charge sessions + graphs** (most wanted): signal recording hints, recorder + store, charge
   detector, Charging pane live curve + past charges + detail. Reuses Charger Link's recorder logic.
2. **Trip sessions:** key on/off detector, controller + GPS recording, Trips list + detail with map.
   **Built** (2026-10-26): `TripDetector` / `TripAnalyzer` in `cart_log`, the Trips app (Now,
   History, detail with route, Trends), Settings › Trips minimum length. Rules, metrics and the
   resistance method: `2026-10-26-trips-app.md`. Open: head-unit ACC (`body.acc`) not published yet.
3. **Analyzers + Battery trends:** charge factor, capacity, resistance, Wh/mi; merge `charger_health`.
4. **Charts everywhere:** Home widgets, mini-app chart widget, CSV export.
5. **BMS drivers:** per-cell signals recorded and charted automatically.
