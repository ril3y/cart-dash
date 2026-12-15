# vehicle_bus

The Cart Dash vehicle bus. Pure Dart; it imports no driver package (only
`cart_core`, `cart_ble`, `cart_mesh` and the driver packages themselves
may: see `packages/cart_core/test/import_boundary_test.dart`).

## Pieces

| | |
|---|---|
| `Signal` | key, value, unit, quality (`live` / `stale` / `sim` / `replay`), timestamp, source |
| `Keys` | the key registry. Publishing an unknown key or a wrongly typed value throws. Each key has a unit and a max age (event keys never age). The full list, generated from the code: `docs/reference/bus-keys.md` |
| `Scope` / `ScopeSet` | read permissions with rate caps. Unknown scope strings are rejected. No scope grants a write of any kind. The full list, generated from the code: `docs/reference/scopes.md` |
| `VehicleBus` | latest values, scoped snapshots, subscriptions. Each subscriber is throttled on its own to `min(requested, scope caps, 10 Hz)`: the first change goes out at once, later ones are coalesced (newest value per key wins) until the period ends. Unchanged values do not wake subscribers. Subscribing never triggers a driver read |
| `BusWriter` | the single writer (`claimWriter()` works once; `cart_core` holds it). `sweepStale(now)` greys out values older than their key's max age; `markStale` does it for a source or namespace when a link drops |
| limit reasons | pure functions deriving `ctrl.limit_reason` |

## Limit reasons

`analyzeLimit(LimitInputs, LimitSettings)` returns the active limit in
priority order **Thermal > Battery sag > Voltage sag > Speed cap 25 > Power
limited**.

The thresholds are one controller's (the owner's Tercel/EXCAR): the 25 mph
cap and the other `LimitSettings` defaults are not read from a cart profile
yet, so another controller would need its own values (modularity slice 7).
Defaults come from the owner's TFW-P0301 dump (spec Appendix A,
`docs/research/research-speed.md`):

- **Speed cap 25**: pedal >= 90 % and motor rpm >= 97 % of `FwdSpeedLimit`
  5341 rpm (25.55 mph, gear 14.2, tyre 0.58 m).
- **Power limited**: pedal >= 90 % and motor current >= 95 % of the
  speed-dependent limit (350 A to 2400 rpm, tapering to 132.2 A at
  6000 rpm), or pack current >= 95 % of 250 A, or pack power >= 95 % of
  9.6 kW.
- **Battery sag** (deep): the under-voltage derate takes 30 % or more of
  the power (`BatUNVDegradeCoeff`, or the derate computed from pack voltage
  while drawing, at or below `kDeepSagDeratePct` 70 %; below about 42.33 V
  with the default table), or alarm 23 UnderVoltageCutback.
- **Voltage sag** (light): any derate above that, down from 100 % (the
  pack dips between 43.33 V and about 42.33 V while drawing). On the
  owner's flooded pack a hard pull does this at 90 % charge, so it does not
  mean a low battery.
- **Thermal**: alarm 22 / 28 / 52 / 74 (thermal cutbacks), or IGBT >= 80 °C
  or motor >= 140 °C. The two temperatures are **estimates**, not
  controller settings.

`LimitReasonFilter` keeps the chip steady: a higher-priority reason shows at
once, and a shown reason stays until it has been gone for 1.5 s.

## Tests

`dart test` (signal model, key registry, scopes, throttling with
`fake_async`, stale sweeping, limit tables, the scripted-drive cases and the
charge-history model).
