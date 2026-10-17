# vehicle_bus

The Cart Dash vehicle bus. Pure Dart; it imports no driver package
(`cart_core` is the only package allowed to, see its import-boundary test).

## Pieces

| | |
|---|---|
| `Signal` | key, value, unit, quality (`live` / `stale` / `sim` / `replay`), timestamp, source |
| `Keys` | the key registry in six namespaces: `drive.*`, `pack.*`, `charger.*`, `ctrl.*`, `body.*` (`body.lights`), `fault.*`. Publishing an unknown key or a wrongly typed value throws. Each key has a unit and a max age (fast 1 s, slow 5 s, charger 20 s, event keys never age) |
| `Scope` / `ScopeSet` | read permissions from spec 5.4 (`vehicle.drive.read`, `vehicle.pack.read`, `vehicle.thermal.read`, `vehicle.faults.read`, `vehicle.ctrl.read`, `charger.status.read`, `vehicle.body.read`) with rate caps. Unknown scope strings are rejected. No scope grants a write of any kind |
| `VehicleBus` | latest values, scoped snapshots, subscriptions. Each subscriber is throttled on its own to `min(requested, scope caps, 10 Hz)`: the first change goes out at once, later ones are coalesced (newest value per key wins) until the period ends. Unchanged values do not wake subscribers. Subscribing never triggers a driver read |
| `BusWriter` | the single writer (`claimWriter()` works once; `cart_core` holds it). `sweepStale(now)` greys out values older than their key's max age; `markStale` does it for a source or namespace when a link drops |
| limit reasons | pure functions deriving `ctrl.limit_reason` |

## Limit reasons

`analyzeLimit(LimitInputs, LimitSettings)` returns the active limit in
priority order **Thermal > Battery sag > Speed cap 25 > Power limited**.
Defaults come from the owner's TFW-P0301 dump (spec Appendix A,
`docs/research/research-speed.md`):

- **Speed cap 25**: pedal >= 90 % and motor rpm >= 97 % of `FwdSpeedLimit`
  5341 rpm (25.55 mph, gear 14.2, tyre 0.58 m).
- **Power limited**: pedal >= 90 % and motor current >= 95 % of the
  speed-dependent limit (350 A to 2400 rpm, tapering to 132.2 A at
  6000 rpm), or pack current >= 95 % of 250 A, or pack power >= 95 % of
  9.6 kW.
- **Battery sag**: the under-voltage derate is active (pack below 43.33 V
  while drawing; 100 % -> 0 % between 43.33 V and 40 V), a live
  `BatUNVDegradeCoeff` below 100 %, or alarm 23 UnderVoltageCutback.
- **Thermal**: alarm 22 / 28 / 52 / 74 (thermal cutbacks), or IGBT >= 80 °C
  or motor >= 140 °C. The two temperatures are **estimates**, not
  controller settings.

`LimitReasonFilter` keeps the chip steady: a higher-priority reason shows at
once, and a shown reason stays until it has been gone for 1.5 s.

## Tests

`dart test`: 38 tests (signal model, key registry, scopes, throttling with
`fake_async`, stale sweeping, limit tables and the scripted-drive cases).
