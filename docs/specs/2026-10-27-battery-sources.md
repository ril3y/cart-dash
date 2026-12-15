# Battery sources: one honest state of charge, whatever the pack

**Status:** DESIGN + step 1 BUILT (`7b90124`, installed 2026-10-27 ~11:28 EDT), 2026-10-27. Step 2 (BMS
with scan-and-pick setup) comes after the common pack data model
(`2026-10-27-pack-data-model.md`), so a BMS is one more adapter; step 3 (shunt) after.

**Owner:** "should we support batteries too? look at gh i have some dart libs that can talk to popular
batteries." and "my battery does not have a bms in it of course but others do". Then: "the setup ui
should support scanning for the battery if they have a li battery this way they can just pick it, i do
have a lossigy battery here close we can use to test" (a bench battery, not the cart's).

## Why

- The dash's SOC today is borrowed:
  - the controller's `BatBdiPercentage` while driving;
  - the charger's estimate while plugged in (`BusModel.displaySoc`).
- Neither knows the pack:
  - The controller's BDI freezes during a charge and jumps afterwards. The owner saw 42 % → 80 % on
    2026-10-26.
  - The charger guesses from its own curve.
- Other carts have lithium packs with a BMS that knows the real SOC, cell voltages and temperatures.
  Some owners add a shunt. The owner's own repos already speak to most of them:
  - `bms_core` with `jbd_bms`, `jk_bms`, `daly_bms`, `pace_bms`, `starry_bms`, `bolt_bms`,
    `renogy_bms`, `eco_battery_bms`;
  - `victron_ble` (SmartShunt / BMV / SmartLithium Instant Readout).
- **A pack with no BMS is a normal case, not a missing one.** It is the owner's own: 8 × 6 V
  flooded lead-acid, 220 Ah.

## The model: the battery is part of the cart profile

```json
"battery": {
  "chemistry": "flooded",            // flooded | agm | gel | lithium
  "nominalV": 48, "ratedAh": 220, "usableFraction": 0.5, "defaultWhPerMile": 150,
  "monitor": { "kind": "none" }      // the owner's cart
  // { "kind": "bms",   "driver": "jbd", "id": "AA:BB:CC:DD:EE:FF" }          step 2
  // { "kind": "shunt", "driver": "victron", "id": "…", "key": "<16-byte hex>" } step 3
}
```

- It's a fact about this cart, like the controller and the charger, so it lives in the cart profile
  (`hardware-profiles.md` §1), not in Settings.
- The Victron key is a secret. It goes in the per-device profile only, never the bundled asset or
  the repo.

## One SOC on the bus, from the best source available

New bus namespace `battery.*` (cart_core is the only writer, as for everything else):

| Key | Kind | Meaning |
|---|---|---|
| `battery.soc_pct` | number, % | The dash's state of charge, on the dash's scale (0 % = the usable floor, see below) |
| `battery.soc_source` | text | `bms` / `shunt` / `estimate`: who produced it |
| `battery.soc_anchor` | text | What the estimate was last pinned to: `full` (charger finished), `rest_voltage`, `controller` (BDI at first start) or `charger` (its SOC at first start) |
| `battery.ah_since_full` | number, Ah | Net amp-hours out since the last full charge (estimate only) |

- **Precedence:** BMS > shunt > estimate. Only one runs, the one the profile's `monitor` names
  (`none` → estimate).
- The raw inputs stay on the bus under their own keys (`pack.soc_pct`, `charger.soc_pct`) for
  logs and the Controller page.
- `BusModel.displaySoc` shows `battery.soc_pct` whenever it is fresh. Otherwise it falls back to
  today's charger/controller rule, so nothing regresses when no source runs (sim scenarios, a tablet
  with no cart).

### The dash's SOC scale

- 100 % is full. 0 % is the floor the owner shouldn't go below: `ratedAh × usableFraction` amp-hours
  out.
  - Lead-acid: 0.5, i.e. 110 Ah on the owner's pack, so 1 % = 1.1 Ah.
  - Lithium: about 0.9.
- This is the scale the range estimate already uses (`PackSpec.usableWh`). Range and SOC can't
  disagree.

## Step 1: the estimate (no monitor) — BUILT

Since 2026-11-06 the estimate reads only the pack model (`battery.*`,
`2026-10-27-pack-data-model.md`, "As built"): below, `pack.current` / `pack.voltage` are
`battery.current` / `battery.voltage` (any device; draw is negative there), "charging" is
`battery.state`, the charger's counter is `battery.charge_ah` (or the pack model's own count), and
a measured SOC (BMS, shunt) is passed through. A charge with no stages is full by taper.

`packages/cart_core/lib/src/battery_estimate.dart`, `BatteryEstimator`. Pure Dart, reads the bus and
publishes `battery.*`.

**Counting (coulomb counting):**
- **Driving / parked with the key on:** every 250 ms, integrates the bus's latest `pack.current`. The
  bus only notifies subscribers when a value changes, so a steady draw is read, not waited for.
  It integrates `pack.current` (draw positive, regen negative,
  after the profile's `invertPackCurrent`). 1 % = `ratedAh × usableFraction / 100` Ah.
  - A reading older than 5 s, or stale, is not integrated (link lost, key off).
- **Charging:** the charger's own counter. `charger.amp_hours` is cumulative for the current
  charge; the step since the last reading is added.
  - The step is scaled by charge efficiency: flooded 0.85, AGM/gel 0.90, lithium 0.99. Lead-acid
    turns part of the charge into gas and heat.
  - A counter that goes down means a new charge, so the baseline restarts.
  - **Capped at 99 % while charging.** Only the charger saying it's done makes 100 %.

**Anchors (where the count is pinned to a known point):**
- **Full:** the charger reports `equalize` or `balance`, or its own SOC reaches 100. (Not `finish`:
  on the Lester that is charge phase 3, still charging; equalize and balance are the post-charge
  state.) The estimate becomes 100 %, `ah_since_full` 0, anchor `full`. This is the main anchor
  for a cart that's plugged in every night.
- **Rest voltage (lead-acid only):**
  - When:
    - at the first fresh `pack.voltage` after the cart rested at least **4 h** (the gap since the
      last saved estimate) that is within 30 % of nominal and holds within 0.3 V for 2 s (the first
      reading after the controller wakes can be 35-46 V on a pack resting at 50 V, 2026-11-06; the
      EXCAR source also holds `pack.voltage` back for 3 s after each connect);
    - current under 2 A;
    - not charging;
    - and no full charge in the last **12 h** (surface charge reads high).
  - What: the open-circuit voltage gives the true SOC, and the estimate moves **half way** toward
    it. One reading is noisy, so it nudges and never jumps (except over a `controller` seed, which
    it replaces).
  - Flooded table (`kFloodedRestVolts`): 2.122 V/cell = 100 %, 2.017 V = 50 %, 1.918 V = 10 %,
    1.893 V = 0 %, in steps of 10 (the usual 12 V table ÷ 6). The pack voltage is divided by the cell
    count (`nominalV / 2`). AGM and gel use the same table for now.
  - True SOC → dash scale: `(true − (100 − usable)) / usable`, clamped 0–100.
  - Not used for lithium: its voltage curve is too flat.
- **First start, nothing saved:** the charger's SOC (anchor `charger`). The controller's BDI
  (`controller`) only after 30 s with nothing else, and never one that has not moved while more than
  0.5 Ah were counted out (the EXCAR's BDI sits at 87.5 for good, 2026-11-06). A `controller` seed
  gives way to the charger's SOC when it arrives. Nothing is published until a seed. (Seeding from
  rest voltage alone was dropped: the rest check needs the saved time off.)

**Between runs:**
- Saved every 30 s while it changes, and on stop:
  - SOC;
  - Ah since full;
  - anchor;
  - time;
  - time of the last full charge.
- Stored in the app's preferences under `battery.estimate.v1`.
- Restored at start if under 14 days old; older is treated as nothing saved.
- Self-discharge while the unit was off: flooded 0.3 %/day of capacity, AGM/gel 0.1 %, lithium 0.05 %,
  converted to the dash scale. With the owner's 50 % usable, flooded is about 0.6 %/day.

**What the owner sees:**
- The same arch SOC as before, but it no longer freezes while charging or jumps after.
- A quiet line under Battery › State of charge: "Estimate · full charge 2 h ago · 18 Ah out".

### Limits of the estimate (said plainly)

- Drift: coulomb counting drifts a few % per day of driving, which is what the anchors are for.
  A cart charged most nights stays within a few %.
- Current accuracy is the controller's `DCCurrent`. A shunt (step 2) measures it properly.
- Ageing: `ratedAh` is the new pack's figure. A worn pack runs out sooner than the dash says. Later:
  learn usable Ah from full-to-empty runs and from charge Ah.

## Step 2: BMS (`bms_core` drivers) with scan-and-pick setup — design (next)

**Setup: "Add a battery" (Settings › Battery).**
- Shown for any pack; the first line says what runs now ("Estimate: no battery monitor").
- **Scan** (one short scan, about 10 s, on this page only): lists nearby batteries the registry
  recognises, strongest first.
  - Each row: the name (e.g. `LSG-36100-2403178`), the family ("JBD · as in Lossigy"), the signal,
    and live SOC / voltage once probed.
  - Families that share a service (JBD vs ECO on FF00; Bolt / Daly / PACE on FFF0; Starry vs JK on
    FFE0) are probed before they're shown as identified, the way cellscope's `resolveDriver` does.
  - "Possible" devices (a shared service, no name match) are listed under the identified ones.
- **Pick:** connects, shows SOC, voltage, cells and temperatures for a few seconds so the owner can
  see it's the right pack, then **Use this battery**:
  - writes `monitor: {kind: bms, driver, id}` into the cart profile (the per-device copy, once the
    profile store exists; until then a DashSettings key read at start);
  - sets `chemistry: lithium` and, if the BMS reports them, `ratedAh` (full charge capacity) and
    `nominalV` (cells × 3.2 V), asking before overwriting the owner's values.
- **Forget battery** returns to the estimate.
- In normal running there is no scan: it connects straight to the saved id, and reconnects with
  backoff. Android allows 5 scan starts per 30 s for the whole app, shared with the Lester scans.

**Test battery:** the owner's bench Lossigy LiFePO4. Lossigy packs use a JBD (Xiaoxiang) BMS:
- `jbd_bms` says so in its README;
- cellscope's README lists JBD for Lossigy;
- cellscope's driver matching test uses the name `LSG-36100-2403178`;
- it advertises service FF00 (notify FF01, write FF02), names `^(LSG|xiaoxiang|JBD|LFP)`.

It isn't the cart's battery: testing on the unit puts the dash in "BMS" mode against a pack that
isn't driving the cart, so it is a bench test only. Settings › Battery › Forget returns the cart to
its estimate.

**Integration plan (from the research, 2026-10-27):**
- A new Flutter package `packages/battery_bms`:
  - depends on `bms_core`, the family drivers and `universal_ble`;
  - holds the JBD driver adapter and the ambiguity probes, both vendored from cellscope
    (`lib/bms/jbd_driver.dart`, `registry.dart` `resolveDriver`); `jbd_bms` itself ships only the
    protocol client.
- It exposes plain values to the app:
  - `scan() → Stream<List<BmsCandidate>>`;
  - `connect(id, driver)` → readings (voltage, current, SOC, remaining / full Ah, cells,
    temperatures, protections, FETs);
  - `disconnect()`.
- cart_core stays pure Dart: a `BatteryReading` value and a `BmsBatterySource` that mirrors readings
  onto `battery.*`. `bms_core` is never imported there; the import-boundary test gains the bms
  packages.
- Two Bluetooth stacks: `universal_ble` (BMS) runs beside `flutter_reactive_ble` (Lester). They use
  separate GATT client registrations. If they conflict on the K706, write a `UniversalBlePlatform`
  over reactive_ble (`UniversalBle.setInstance`); no driver changes would be needed.
- Android 10 scanning needs location permission and location on. Geolocator's permission call
  hangs on the K706, so check with `UniversalBle.hasPermissions()` first, or grant over adb (step 5
  of the setup details, `docs/head-units/k706-setup-details.md`).
- Dependencies are private git repos (`ref: main`). The build host needs GitHub credentials;
  alternatively use `path:` checkouts like charger-kit.
- Toolchain: the bms packages need Dart ≥ 3.13.5 (this Mac has 3.13.5 / Flutter 3.47.7).
- Read-only, as below.



- `BatteryRegistry` from `bms_core` builds the scan filter and picks the family by advertisement.
  The owner's drivers already cover JBD, JK, Daly, PACE, Starry (Power Queen / ANT / LiTime), Bolt,
  Renogy and ECO Battery.
- The bus gains:
  - `battery.cells_v` (list);
  - `battery.temps_c` (list);
  - `battery.cycles`;
  - `battery.soh_pct`;
  - `battery.protections` (list);
  - `battery.charge_fet` and `battery.discharge_fet`.
- Battery app: a cells view (min / max / delta, balancing).
- Notices:
  - cell imbalance;
  - a protection that's active;
  - a FET that's off. While moving, that's a safety notice: the BMS is about to cut power.
- **Bluetooth stack:**
  - Cart Dash uses `flutter_reactive_ble` (Lester); `bms_core` uses `universal_ble`.
  - Before step 3, check whether `bms_core`'s `BleLink` can run over an adapter on Cart Dash's
    stack, so the K706 has one Bluetooth stack scanning, not two.
  - If not, move Cart Dash to `universal_ble`. That's a bigger change, needing its own test on the
    unit with the Lester link.
- Read-only, like the controller:
  - no FET switching;
  - no parameter writes;
  - no BMS clock setting from the dash.
- The cart's battery is safety equipment.

## Step 3: shunt (`victron_ble`) — design

- Passive: Victron devices broadcast encrypted Instant Readout adverts (company 0x02E1). No pairing
  and no connection, so it doesn't compete with the Lester link.
- **SmartShunt / BMV** gives:
  - `battery.soc_pct` = its SOC, on the dash scale only if its own floor matches; otherwise
    converted with `usableFraction`;
  - pack current (better than the controller's);
  - consumed Ah;
  - time-to-go.
- **SmartLithium** gives cell voltages and temperature.
- Setup: Settings › Charger-style pairing page, "Add a battery monitor". Scan, pick, paste the key
  from VictronConnect. Saved into the profile's `monitor`.

## Also folded in

- **Hardware-profiles slice 10:** battery health takes chemistry and nominal voltage from the
  profile, not `Chemistry.flooded` and 48. The watering and equalize lines then follow a sealed or
  lithium pack.
- The profile's `battery` block is parsed in `apps/cart_dash/lib/src/cart_profile.dart`
  (`PackSpec`). An unknown `monitor.kind`, or one not built yet, falls back to the estimate, and
  About says so.

## Tests

`packages/cart_core/test/battery_estimate_test.dart`:
- discharge and regen counting;
- the gap rule;
- charge Ah with efficiency and the 99 % cap;
- the full anchor;
- the rest-voltage nudge, and its 12 h-after-charge block;
- restore with self-discharge, and the stale-save rule;
- the first-start seeds.

`apps/cart_dash/test`: `displaySoc` prefers `battery.soc_pct`; profile parsing of `chemistry` and
`monitor`.
