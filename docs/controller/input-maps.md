# Controller input maps

Which controller variable carries the parking brake, the brake pedal, the
gear selector and the throttle switch depends on how a cart is wired, not
only on the controller firmware. On the owner's cart the configured
`HandBrakeDIPortSet = 23` is not where the lever switch is: the lever shows up
as `DISignal` bit 14. So these are hardware facts in data:

- **The cart's own inputs live in its cart profile**
  (`apps/cart_dash/assets/cart/cart_profile.json`, blocks `controller` and
  `inputs`), checked on that cart.
- **A vendor default** (ExCarLIVE logic, unverified) ships in
  `packages/excar_tables/assets/input_maps/` for any other controller.

There is no Settings override: hardware facts are not user toggles. The
cart profile is where they change (later: the input-mapping wizard writes
its `inputs` block).

Code: `packages/excar_tables/lib/src/input_map.dart` (`InputMap` parser,
decode, `selectInputMap`; pure Dart). cart_core wraps the cart's map in the
opaque `CartInputs` (packages/cart_core/lib/src/cart_inputs.dart; no
excar_tables type leaves cart_core). The app parses the profile
(`CartProfile.inputs`, apps/cart_dash/lib/src/cart_profile.dart, via
`CartInputs.fromProfile`) and passes it to `CartCore.create(cartInputs:)`.

## Cart profile blocks

```json
"controller": {
  "table": "TFW-P0301",
  "firmware": "3.1",
  "configId": 149,
  "swId": 4
},
"inputs": {
  "park_brake": {
    "var": "DISignal", "bit": 14, "activeLow": true,
    "verified": "2026-10-26",
    "source": "docs/controller/input-mapping-2026-10-26.md",
    "note": "optional"
  },
  "brake_pedal": null,
  "gear_forward": {"var": "FwdDI", "verified": "2026-10-26"},
  "gear_reverse": {"var": "RevDI", "verified": "2026-10-26"},
  "throttle_switch": {"var": "ThrottleDI", "verified": "2026-10-26"}
}
```

- `controller`: the identity the inputs apply to. Every field given must
  equal the connected controller's. `table` is a name or a list (required).
  Optional: `firmware` (`"FWVarsID.FWVarsVer"`, e.g. `"3.1"`), `configId`
  (ConfigurationID), `swId` (SWID), `swVer` (SWVer), `motId` (MotID): the
  identity words the controller reports at connect (addresses 122..139).
  There is no hardware revision: GETINFO gives only FreeMASTER
  protocol/buffer facts and "CM7 FreeMASTER", and no table variable holds a
  board revision.
- `inputs`: keys from `park_brake`, `brake_pedal`, `gear_forward`,
  `gear_reverse`, `throttle_switch`. A value is a source object, or `null` =
  **not sensed on this cart** (never shown, never guessed). An input left
  out is unknown and also not shown.
- A source decodes the variable's **raw** value (the integer in controller
  memory, before any scale; taken as unsigned for bit tests):
  - `bit` (0..31, within the variable's width): on = that bit is 1;
  - `equals` (integer): on = raw == equals;
  - neither: on = raw != 0;
  - `activeLow: true` inverts the result (with `bit` or neither; not with
    `equals`);
  - `verified`: date checked on the cart (`YYYY-MM-DD`) or `false`
    (required); `source`, `note`: free text.
- Keys starting with `_` (`_doc`) are comments. Anything else unknown is an
  error: unknown fields or inputs, a bad bit or date, `bit` with `equals`,
  `controller` without `inputs`. The bundled profile is checked by
  apps/cart_dash/test/input_map_info_test.dart.

The vendor-default file uses the same shape as a standalone map:
`{id, name, source, note, match: {...controller fields...}, inputs: {...}}`.

| map | applies to | park brake | brake pedal | status |
|---|---|---|---|---|
| cart profile (owner's cart) | TFW-P0301, firmware 3.1, configuration 149, SWID 4 | `DISignal` bit 14, active-low | not sensed | verified 2026-10-26 (wizard report) |
| `excar-vendor-default-tfw-p030x` | TFW-P0300..P0304 | `HandBrakeState == 1` | `BrakeState == 1` | unverified |

The vendor default holds only where a cart is wired as its controller is
configured. On type-0 controllers (MotorControllerNo = 0) the tables hide
`HandBrakeSwitchDI`/`HandBrakeState` and ExCarLIVE's HAND BRK LED is
unreliable; on the owner's cart `HandBrakeState` does not follow the lever.
The bit-14 rule is bench-observed, not vendor-documented, which is why it is
gated on this exact controller identity.

## Selection

On connect `ExcarBusSource` builds the identity (table, firmware,
ConfigurationID, SWID, SWVer, MotID) and calls `selectInputMap`:

1. The cart profile's inputs when the controller matches its `controller`
   block and their variables exist in the connected table.
2. Otherwise the most specific vendor default that fits (ties by id), and
   the mismatch is flagged ("The cart profile expects ...; this controller
   is ...") in Controller › Info.
3. Nothing fits: no brake inputs are published.

The variables of the active map are added to the slow poll lane
(`PollerConfig.withSlowVars`, ~1 Hz). Read-only throughout (READMEM).

Controller › Info › Inputs shows, read-only: cart profile or vendor default,
verified or unverified, the identity it applies to, any mismatch, and each
input's source with its verified date (or "Not sensed").

## Bus keys

- `drive.park_brake`, `drive.brake_pedal` (boolean, slow lane, stale after
  5 s): published only for inputs the active map has a source for.
- `ctrl.input_map`: `cart-profile`, the vendor map's id, or null.
- `ctrl.inputs_verified`: the active map's inputs with a `verified` date.

Unverified inputs are published (diagnostics can read them) but the stage
shows a telltale only for verified ones: the parking-brake telltale (P in a
circle with arcs, "Parking brake") while `drive.park_brake` is on and fresh,
and the pedal-brake telltale only if `brake_pedal` is verified (not on the
owner's cart). Gear stays on its existing `FwdDI`/`RevDI` logic for now.

## Updating a cart's inputs from a wizard report

1. Run Controller › Tools › Input mapping on the cart and export the report
   (e.g. `docs/controller/input-mapping-2026-10-26.md`). Its Interpretation
   says which variable (bit, polarity) follows each input and which inputs
   changed nothing (`null`).
2. Copy the identity from Controller › Info into the profile's `controller`
   block.
3. Edit the profile's `inputs`: `verified` = the report date, `source` = the
   report path.
4. Run `flutter test test/input_map_info_test.dart` in `apps/cart_dash`.

Next step: the wizard writes/updates the cart profile's `inputs` itself
(per-entry `verified` and `source` are there for that), so step 3 becomes a
review.
