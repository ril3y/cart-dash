# Controller input maps

Which controller variable carries the parking brake, the brake pedal, the
gear selector and the throttle switch depends on how a cart is wired, not
only on the controller firmware. On the owner's cart the configured
`HandBrakeDIPortSet = 23` is not where the lever switch is: the lever shows up
as `DISignal` bit 14. So these facts live in data, one JSON file per
controller/cart, selected by the controller's identity with a manual override
(the same pattern as docs/specs/head-unit-abstraction.md).

Code: `packages/excar_tables/lib/src/input_map.dart` (parser, decode,
selection; pure Dart). Files: `packages/excar_tables/assets/input_maps/`, each
listed in `kInputMapFiles`, bundled into the app by
`apps/cart_dash/tool/sync_assets.dart`.

## Schema

```json
{
  "id": "bintelli-beyond-tfw-p0301",
  "name": "Bintelli Beyond (owner's cart, TFW-P0301)",
  "source": "docs/controller/input-mapping-2026-10-26.md",
  "note": "optional",
  "match": {"table": "TFW-P0301", "firmware": "3.1", "configId": 149, "swId": 4},
  "inputs": {
    "park_brake": {"var": "DISignal", "bit": 14, "activeLow": true,
                   "verified": "2026-10-26", "note": "optional"},
    "brake_pedal": null,
    "gear_forward": {"var": "FwdDI", "verified": "2026-10-26"}
  }
}
```

- `id`: lower-case letters, digits, `.`, `_`, `-`. Stored as the owner's pick.
- `match`: every field given must equal the controller's. `table` is a name or
  a list of names (required). Optional: `firmware` (`"FWVarsID.FWVarsVer"`,
  e.g. `"3.1"`), `configId` (ConfigurationID), `swId` (SWID), `swVer` (SWVer),
  `motId` (MotID). These are the identity words the controller reports at
  connect (addresses 122..139). There is no hardware revision: GETINFO gives
  only the FreeMASTER protocol/buffer facts and "CM7 FreeMASTER", and no
  variable in the table holds a board revision.
- `inputs`: keys from `park_brake`, `brake_pedal`, `gear_forward`,
  `gear_reverse`, `throttle_switch`. A value is a source object, or `null` =
  **not sensed on this cart** (the dash hides it, never guesses). An input
  left out is unknown and is also not shown.
- A source decodes the variable's **raw** value (the integer in controller
  memory, before any scale; Word16 taken as unsigned for bit tests):
  - `bit` (0..31, and within the variable's width): on = that bit is 1;
  - `equals` (integer): on = raw == equals;
  - neither: on = raw != 0;
  - `activeLow: true` inverts the result (with `bit` or neither; not with
    `equals`).
  - `verified`: the date it was checked on a real cart (`YYYY-MM-DD`) or
    `false`. Required.
- Parsing is strict: unknown fields, unknown inputs, a bad bit or date, or
  `bit` with `equals` are errors. `problemsOn(table)` rejects a map whose
  variables the connected table lacks or whose bit is beyond the variable.

## Shipped maps

| id | match | park brake | brake pedal | status |
|---|---|---|---|---|
| `bintelli-beyond-tfw-p0301` | TFW-P0301, firmware 3.1, configuration 149, SWID 4 | `DISignal` bit 14, active-low | not sensed | verified 2026-10-26 (wizard report) |
| `excar-vendor-default-tfw-p030x` | TFW-P0300..P0304 | `HandBrakeState == 1` | `BrakeState == 1` | unverified (ExCarLIVE logic) |

The vendor default holds only where a cart is wired as its controller is
configured. On type-0 controllers (MotorControllerNo = 0) the tables hide
`HandBrakeSwitchDI`/`HandBrakeState` and ExCarLIVE's HAND BRK LED is
unreliable; on the owner's cart `HandBrakeState` does not follow the lever.
The bit-14 rule is bench-observed, not vendor-documented.

## Selection

On connect, `ExcarBusSource` builds the identity (table, firmware, ConfigurationID,
SWID, SWVer, MotID) and calls `selectInputMap`:

1. The owner's pick (`DashSettings.inputMap`, persisted in `settings.v1` as
   `inputMap`) when it names a shipped map whose variables exist in the
   connected table. A pick that does not fit is reported and ignored.
2. Otherwise the most specific map whose `match` fits and whose variables
   exist (specificity = number of match fields; ties by id). The owner's
   cart gets its own map; any other TFW-P030x controller gets the vendor
   default.
3. No map fits: no brake inputs are published.

The variables the map names are added to the slow poll lane
(`PollerConfig.withSlowVars`, ~1 Hz); a change of pick while connected
rebuilds the poll plan between two cycles. Read-only throughout (READMEM).

Controller › Info › Inputs shows the active map, verified or unverified,
automatic or picked, and each input's source; tap it to pick a map or go
back to Automatic.

## Bus keys

- `drive.park_brake`, `drive.brake_pedal` (boolean, slow lane, stale after
  5 s): published only for inputs the active map has a source for. Inputs the
  map marks not sensed are never published (and cleared on a map change).
- `ctrl.input_map`: id of the active map (null: none).
- `ctrl.inputs_verified`: the active map's inputs with a `verified` date.

Unverified inputs are published (diagnostics can read them) but the stage
shows a telltale only for verified ones: the parking-brake telltale (P in a
circle with arcs, "Parking brake") while `drive.park_brake` is on and fresh,
and the pedal-brake telltale only if `brake_pedal` is verified (not on the
owner's cart). Gear stays on its existing `FwdDI`/`RevDI` logic for now.

## Adding a map from a wizard report

1. Run Controller › Tools › Input mapping on the cart and export the report
   (e.g. `docs/controller/input-mapping-2026-10-26.md`). Read its
   Interpretation: which variable (and bit, and polarity) follows each input,
   and which inputs changed nothing (`null`, not sensed).
2. Note the identity from Controller › Info: table, firmware, Configuration,
   Software.
3. Write `assets/input_maps/<id>.json` with a `match` pinning that identity,
   `verified` set to the report date, and `source` pointing at the report.
4. Add the file name to `kInputMapFiles`, run
   `dart run tool/sync_assets.dart` in `apps/cart_dash`, and run
   `dart test test/input_map_test.dart` in `packages/excar_tables` (it checks
   every listed map parses and fits its tables, and that no file is unlisted).

Next step: have the wizard emit this JSON directly (a "Save as input map"
action next to the Markdown export), so step 3 is a review rather than
hand-writing.
