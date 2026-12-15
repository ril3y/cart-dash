# Drop-in mini-apps (RFW) — slice 1

Cart Dash supports **drop-in mini-apps**: a folder you drop in that appears in
the Apps grid like a built-in, but is *data*, not compiled Dart. This is
**Tier 1** from `docs/research/research-pluginarch.md` — a `manifest.json` plus
a compiled [Remote Flutter Widgets](https://pub.dev/packages/rfw) (`rfw`,
pinned `1.1.4`) UI blob, rendered by the host against a registered widget
catalog and fed by a **read-only** capability API.

## The non-negotiable boundary (read this first)

A mini-app can render UI and read a *permitted, formatted* subset of the
vehicle bus. **It has no path to any write.** This is enforced structurally,
not by convention:

- The only data a mini-app sees is what the host places into its RFW
  `DynamicContent`, and that is built **solely** from
  `VehicleReadApi` (`lib/src/miniapps/vehicle_read_api.dart`) — a facade whose
  surface has **no write methods** and **no handle** to `CartCore`,
  `ChargerClient`, `ChargerTransport`, the FreeMASTER/EXCAR client, or
  `cart_core`'s command / confirmed-intent gates. There is nothing to call.
- Content is **scoped to the manifest's declared capabilities**. A value the
  app did not ask for is never even built into its content.
- The RFW format **cannot execute Dart, define new widgets, or reach any host
  object**. It can only emit *named events*, which the host maps through a tiny
  allowlist (`navigate` / `openApp` / `goHome`) in `MiniAppPane._onEvent`.
  **No event name maps to a vehicle or charger write.**
- The charger command port is handed only to the built-in Charging pane (via
  `ChargerCommandScope` in `dash_controller.dart`); mini-app panes never
  receive it.

If you extend the catalog or the event allowlist, keep this airtight: never
add an event verb or widget that can reach a setter.

## Manifest schema (`manifest.json`)

Every field is required; unknown fields are rejected. Parsed and validated by
`MiniAppManifest.parse` (`lib/src/miniapps/manifest.dart`).

```json
{
  "id": "mini.pack_peek",
  "name": "Pack Peek",
  "icon": "battery_5_bar",
  "version": "1.0.0",
  "minHostVersion": 1,
  "capabilities": ["bus.read.pack"],
  "entry": "ui.rfw"
}
```

| Field | Type | Rules |
|---|---|---|
| `id` | string | `mini.<slug>`, slug is `[a-z0-9_]+`. Namespaced away from `builtin.*`. |
| `name` | string | Non-empty; the Apps-grid label. |
| `icon` | string | A Material icon name from the curated set (`kMiniAppIconNames`), or a bundled asset path (contains `/` or ends in `.png`/`.webp`/`.jpg`). |
| `version` | string | Non-empty; the mini-app's own version. |
| `minHostVersion` | int ≥ 1 | Smallest host API version it runs on. The host is `kMiniAppHostVersion` (currently `1`); a higher value is skipped at load. |
| `capabilities` | string[] | Read scopes (below). May be empty (a static app). **No write scope exists.** |
| `entry` | string | The compiled `.rfw` filename (bare name, must end `.rfw`). |

### Capability (read-scope) grammar

Validated by `ReadScope.parse`. Anything else fails the manifest loudly.

| Capability | Grants |
|---|---|
| `bus.read` | Every readable bus key. |
| `bus.read.<namespace>` | Every key in a bus namespace: `drive`, `pack`, `charger`, `ctrl`, `body`, `fault`, `gps`, `battery`, `accessory`, `relay`, `mesh`. e.g. `bus.read.battery`. Prefer `battery.*` for anything about the pack: it is the same on every cart, whatever measures the pack (a BMS, a shunt, the charger or the controller), while `pack.*` is the controller's own view and `charger.*` is one charger's. |
| `bus.read.<namespace>.<name>` | One exact key, e.g. `bus.read.pack.voltage`. |

The keys and namespaces are those in `packages/vehicle_bus/lib/src/keys.dart`; the full key list is `docs/reference/bus-keys.md`.

## Folder layout

```
pack_peek/
  manifest.json      # the schema above
  ui.rfw             # compiled UI blob (entry)
  ui.rfwtxt          # the text source (dev only; not loaded at runtime)
  *.webp             # optional bundled images, referenced by Picture(source:)
```

## Host widget catalog

Mini-app `.rfwtxt` imports `core.widgets` (RFW's built-ins: `Container`,
`Column`, `Row`, `Padding`, `SizedBox`, `Center`, `Expanded`, `Spacer`,
`SingleChildScrollView`, …) and `cartdash` (our catalog, in
`lib/src/miniapps/catalog.dart`), which reuses `cart_ui` styling. Catalog names never shadow `core.widgets`
(core has its own unstyled `Text`/`Image`, so ours are `Label`/`Picture`):

| Widget | Purpose / key args |
|---|---|
| `Tile` | Tesla-style tappable card. `child`, `onTap` (event), `padding`. |
| `Panel` | Non-tappable soft surface. `child`, `padding`. |
| `Stat` | Labeled value. `label`, `value` (string), `stale` (bool). |
| `Label` | Styled text. `text`, `style` (`title`/`body`/`small`/`caption`/`numberXL`/`numberL`/`numberM`/`speed`), `tone`, `align`. |
| `Gauge` | 270° arc gauge (host `CustomPaint`). `value`, `min`, `max`, `label`, `unit`, `stale`. |
| `Bar` | Horizontal bar gauge. `value`, `min`, `max`, `stale`. |
| `Picture` | Bundled image, resolved **inside the app folder only**. `source`, `width`, `height`. |
| `VStack` / `HStack` | Column / row with `spacing`, `cross`, `main`. |

RFW cannot define new widgets, so gauges (and any custom painting) are host
widgets added here, not authored in the mini-app.

### Reading bus values in `.rfwtxt`

Permitted values arrive under `data.bus.<namespace>.<name>`:

- `.value` — the raw value (numbers normalised to double; good for gauges)
- `.text` — formatted string with unit, e.g. `50.4 V`, `96 %`, `—` when absent
- `.unit` (left out for a key without one, such as `accessory.*`), `.stale` (bool), `.present` (bool)
- `.value` is left out while the key has no value (RFW data cannot hold null)

`data.host.{id,name,version}` is also available.

```
Stat(label: "Pack voltage", value: data.bus.pack.voltage.text,
     stale: data.bus.pack.voltage.stale)
Gauge(value: data.bus.pack.soc_pct.value, min: 0.0, max: 100.0, unit: "%")
```

### Host-safe events

```
Tile(onTap: event "navigate" { app: "builtin.battery" }, child: ...)
```

Allowed verbs: `navigate` / `openApp` (`{ app: "<app id>" }`) and `goHome`.
Everything else is logged and ignored.

## Where mini-apps are loaded from

At startup (`_discoverMiniApps` in `lib/main.dart`), `MiniAppLoader` scans, in
order (a later dir overrides an earlier one on an id clash):

1. `<app-support>/mini_apps/` — bundled/installed apps. Bundled samples are
   copied here by `installBundledMiniApps` when missing or when the bundled
   manifest `version` differs (bump `version` when you change a sample, or
   devices keep the old copy).
2. `/sdcard/CartDash/apps/` — **drop-in**, Android only.

Bad folders are skipped with a logged reason and never crash the scan.

> **Slice 1 limitation:** discovery runs **once at startup**. Hot re-scan on a
> folder change (watch the dir, re-discover without restart) is a later slice.

## Adding / authoring a mini-app

1. Create a folder with `manifest.json` and a `ui.rfwtxt`.
2. Author the UI using the catalog above.
3. Compile the text source to the binary blob:

   ```sh
   cd apps/cart_dash
   dart run tool/compile_miniapp.dart sample_miniapps/pack_peek/ui.rfwtxt
   # writes sample_miniapps/pack_peek/ui.rfw
   ```

   (Parsing the text format is a build-time step; the runtime only ever decodes
   the binary blob.)
4. Put the folder where the loader looks:
   - **On device:** push it to `/sdcard/CartDash/apps/<slug>/`
     (`adb push pack_peek /sdcard/CartDash/apps/`).
   - **Bundled:** drop it under `apps/cart_dash/sample_miniapps/<slug>/`, add
     its folder to `pubspec.yaml` `assets:`, and add its id to the
     `installBundledMiniApps(... ids: [...])` call in `main.dart`.

## The sample: Pack Peek

`apps/cart_dash/sample_miniapps/pack_peek/` shows the traction pack live — SOC
on an arc gauge, pack voltage/current as stats, and a tile that navigates to
the built-in Battery app. It declares only `bus.read.pack`, proving the whole
loop (manifest → loader → catalog → read-only data → render → safe event) end
to end. With the controller link down, values render stale rather than empty.

## Left for later slices

- Hot re-scan of folders without an app restart.
- Optional sandboxed logic (`dart_eval` `.evc` / QuickJS), per the research doc.
- Install-from-store (signed zip download + verify), per the research doc.
- Finer per-widget asset bundling and an in-app capability-grant prompt.
