# AGENTS.md

Rules for anyone changing this repo: people and coding agents alike.

## The project in three lines

Cart Dash is a Flutter dashboard for a golf cart's Android head unit. It
reads the motor controller, charger, battery and accessories onto one
vehicle bus, and apps read the bus. It runs on one real cart today and is
being made modular so other carts only need drivers and a profile.

## Read first

1. `docs/README.md`: what to read for your task, and what is and isn't
   swappable yet.
2. `docs/architecture.md`, then `docs/safety.md` before touching anything
   that can act on the cart.
3. `docs/reference/` for exact key, scope, package and build-flag names.
   Do not guess a key name: look it up.

## Before you call a change done

- `tools/check.sh` passes: format, `analyze` with infos fatal, and every
  test (`docs/quality/README.md`). `tools/check.sh <package>` for one.
- If you changed a bus key, a scope, a package or a `--dart-define`, run
  `cd packages/repo_docs && dart run tool/gen_docs.dart` and update
  `docs/reference/dart-defines.md`; the doc tests fail otherwise.
- A bug fix comes with a test that fails without the fix.
- A current doc you made wrong is fixed in the same change. A dated record
  (`docs/specs/`, `docs/research/`, …) is not rewritten; give it a status
  banner instead.

## Design rules

- **Modular, not coded to one cart.** Generic screens read role keys
  (`battery.*`, `drive.*`), never one device's own values or a vendor rule.
  A different charger, battery or controller must work by adding a driver
  and describing the cart, not by editing apps. If a change only works for
  the owner's Lester, Tercel or K706, it belongs in that device's driver or
  `HeadUnit` class.
- **Drivers stay in the core.** Only `packages/cart_core`, `packages/cart_ble`,
  `packages/cart_mesh` and other drivers may import a driver
  (`packages/cart_core/test/import_boundary_test.dart`). That test knows
  drivers by name: add a new driver family to it. Apps read the bus.
- **No driver objects leak.** Nothing public in the main `cart_core`
  library returns a link, controller or session
  (`packages/cart_core/test/no_command_surface_test.dart`). Only the
  transport seam `packages/cart_core/lib/serial_link.dart` exports link
  types, for the app's USB link.
- **Commands only through claim-once ports**, with the checks in
  `docs/safety.md`.
- **Show what is known.** A missing or stale value is shown as missing or
  stale, never made up. Simulated values only come with a simulated source.

## Safety rules (never relax without a review)

- The controller stays read-only in the default build. Never add an opcode
  to `packages/excar_protocol/assets/opcode_whitelist.json`, a target to
  `kTuningTargets`, or any controller write, without the owner's explicit
  go-ahead and a reviewed design.
- Charger commands are Start and Stop only. Never set the charger's clock,
  profile or labels.
- Never run controller writes or the parked-test probe on the cart without
  the owner present and agreeing to that specific test.

## Hardware and repo rules

- **BattleMesh is upstream.** `packages/bm2_client` is ported from the BM2
  app; Cart Dash adapts to BM2, never the reverse. Do not edit
  `packages/bm2_client/test/parity/`: it is BM2's own tests, re-copied on
  update.
- **K706 head unit:** never read the MUSB `regdump` debug file (it reboots
  the unit). Install with `adb install -r` only; never uninstall the app,
  which deletes its logs and settings.
- `cart_core` needs charger-kit checked out beside this repo (see the root
  `README.md`).
- Do not commit `.claude/` (review notes and agent worktrees), build output,
  device dumps or secrets.
