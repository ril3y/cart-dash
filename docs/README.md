# Cart Dash docs

Start here. Pick the row that matches what you are doing.

| You want to | Read |
|---|---|
| Understand how the pieces fit | `docs/architecture.md` |
| Know what the dash may and may not do to the cart | `docs/safety.md` |
| Look up a word (bus, scope, source mode, port, …) | `docs/glossary.md` |
| Change code here (person or coding agent) | `AGENTS.md` |
| Find a bus key, a scope, a package or a build flag | `docs/reference/` |
| Write a drop-in mini app | `docs/mini-apps.md` |
| Change how the dash looks, or add a theme | `docs/themes.md` |
| See the main screens on the real dash | `docs/tour.md` |
| See what changed in a session, as a checklist | `docs/whats-new/` |
| See what is open and what landed | `docs/still-to-do.md` |
| Set up a K706 head unit | `docs/head-units/k706-setup-guide.md` |
| Get a built APK, make a release, or see what CI checks | `docs/ci.md` |
| Learn how the owner's cart is wired | `docs/carts/owner-cart.md` |

## Can it run on my cart?

Three different questions:

- **Will the app run?** On an Android head unit at or above the build's
  minimum Android version (`minSdk` in `apps/cart_dash/android/app/build.gradle.kts`),
  and on a Mac for development, with simulated data or the parts below.
  Only the ROCO K706 with this cart's parts has been checked on a real
  cart.
- **Will it show live data from my cart?** Only from the parts it has
  drivers for: a Tercel controller on the EXCAR cable, a Lester charger over
  Bluetooth, and optionally the BattleMesh relay box.
- **What has been tested on a real cart?** One combination: the owner's
  cart with those parts and a QF-platform K706 head unit.

Part by part:

| Part | Swappable now? | How, or what is missing |
|---|---|---|
| Head unit | Partly | `HeadUnit` classes with detection (`apps/cart_dash/lib/src/head_unit/`); a generic Android unit and the Mac work, with fewer features |
| Mini apps | Yes | Data, not code: `docs/mini-apps.md` |
| Built-in apps | Yes, in code | `AppEntry` in `apps/cart_dash/lib/src/registry.dart` |
| Cart art, map, pack size | Yes, as data | `apps/cart_dash/assets/cart/cart_profile.json` |
| Relay box | Optional | `RELAY_SOURCE=off`; only the BattleMesh box is supported |
| Motor controller | No | Only EXCAR/Tercel. No controller interface yet (modularity slice 7) |
| Charger | No | Only the Lester. No charger interface yet (slices 1 and 3) |
| Battery monitor / BMS | No | The pack model is generic (`battery.*`), but nothing but the controller and charger feeds it yet (slices 2 and 3) |

The plan that removes the "No" rows is the modularity plan, slices 0–7
(summarised in `docs/still-to-do.md`). Each slice will add the guide for
the extension point it creates.

## Three kinds of doc

| Kind | Where | Trust it as |
|---|---|---|
| Reference | `docs/reference/` | Current: generated from the code or checked against it by tests in `packages/repo_docs` |
| Guides and overviews | `docs/architecture.md`, `docs/safety.md`, `docs/glossary.md`, `docs/mini-apps.md`; task guides will go in docs/guides/ as each slice lands | Current as of their "Last checked" line; they cite reference pages |
| Records | `docs/specs/`, `docs/research/`, `docs/carts/`, `docs/head-units/`, `docs/controller/`, `docs/quality/` | History: what was decided or found on a date. A spec's status banner says whether it was built |

When a record and the code disagree, the code wins; fix or banner the
record.

## Keeping the docs true

- `cd packages/repo_docs && dart run tool/gen_docs.dart` regenerates the
  tables between `<!-- generated: NAME -->` markers.
- `tools/check.sh` runs the doc tests with everything else. They fail when
  a generated table drifts from the code, a build flag is missing from
  `docs/reference/dart-defines.md`, or a backticked repo path in a current
  doc does not exist.
