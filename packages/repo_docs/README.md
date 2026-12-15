# repo_docs

Keeps `docs/reference/` true to the code. Nothing here ships in the app.

- **Generated blocks.** `dart run tool/gen_docs.dart` (run in this folder)
  rewrites the text between `<!-- generated: NAME -->` and
  `<!-- /generated -->` in:
  - `docs/reference/bus-keys.md`, from `Keys.specs` (vehicle_bus);
  - `docs/reference/scopes.md`, from `Scope` (vehicle_bus);
  - `docs/reference/packages.md`, from every pubspec under `packages/` and
    `apps/`, with the driver rule read from
    `packages/cart_core/test/import_boundary_test.dart`.
- **Checks** (`dart test`, also run by `tools/check.sh`):
  - every generated block is current;
  - `docs/reference/dart-defines.md` lists exactly the `--dart-define`s the
    shipped code reads, each with a file that reads it;
  - the "Which code fills each namespace" table in `bus-keys.md` covers
    every namespace, with files that write the bus;
  - backticked repo paths exist in the reference pages, the guides (once
    there is a guides folder), the docs index, AGENTS.md and every README. Dated records
    (`docs/specs/`, `docs/research/`, `docs/carts/`, `docs/head-units/`) are
    not checked.
