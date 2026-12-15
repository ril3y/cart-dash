# cart_setup

What a cart has, as one validated, versioned description: the traction pack
and which controller, charger, battery monitor and relay box are fitted.
Pure Dart; it imports no driver. Modularity slice 3, step (a): the model
only. Nothing in the app reads it yet.

| | |
|---|---|
| `CartSetup` | schema `cartdash.setup`, version 1. One pack, at most one of each device, each device bound to the pack. Portable: no installation ids, dates or calibration revisions (those stay on the head unit) |
| `CartSetup.fromJson` | strict: unknown fields and values are refused (`SetupFormatException` names the field); a newer version throws `SetupTooNewException` so the saved bytes can be kept untouched |
| `validateSetup` | the rules between fields: ranges, pack bindings, BMS-managed charging needs a BMS, and the relay box's USB vendor (303A) is never a controller cable |
| `setupFromLegacy` | the setup an existing install already runs, from the bundled cart profile and the old saved settings. The owner's result is pinned in `test/fixtures/owner_setup_v1.json` |
| `classifySetupChange` | what an edit changes: projections (reserve, Wh/mi), calibration (capacity, chemistry, current sign: these drop saved pack anchors), and hardware targets (restart links). A pack replacement is never inferred from a diff |

Operating modes (sim, live, off) are not part of a setup: an installed relay
box can still be switched off in Data sources.

The plan and what is still to come: `docs/still-to-do.md` (Modularity plan).
