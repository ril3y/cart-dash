# cart_dash

The Cart Dash launcher/dash (M0: UI mock at head-unit resolution, fed by
simulators). Flutter, macOS + Android. It reads only the vehicle bus;
`cart_core` is the one package that touches drivers (checked by
`packages/cart_core/test/import_boundary_test.dart`).

## Run (Mac)

```sh
dart run tool/sync_assets.dart          # once, and after excar_tables changes
flutter run -d macos                    # sim controller (drive) + sim charger
flutter run -d macos --dart-define=SIM_SCENARIO=charging
flutter run -d macos --dart-define=EXCAR_SOURCE=bridge --dart-define=EXCAR_BRIDGE=127.0.0.1:5331
```

- The macOS window is fixed at 1280x720 with no title bar (`window_manager`).
- `HeadUnitFrame` gives the app a 1280x720 canvas with
  `devicePixelRatio: 1.0` on any host (scaled and letterboxed if the
  window differs), so layouts and 1x art match the head unit.
- Settings > Sources switches per bus at runtime. In M0 only the
  simulators and the EXCAR TCP bridge are wired; controller replay/live and
  the live BLE charger refuse with a reason.

## Layout (spec 6.3)

`ShellScaffold`: StatusStrip 40 px (clock, lights icon when `body.lights`,
charger link, controller link, active-limit chip, fault count and alarm
count side by side, SIM/REPLAY/LIVE badge; all 24 px, link labels collapse
to icons while moving) / CarCard 440 px (always visible hero with speed in
120 px digits, gear, power bar, SOC and pack V) + AppPane 840 px / Dock
72 px (Drive, Charging, Battery, Faults, Apps, Settings).

Built-ins register through `AppRegistry` (enable/disable/order, persisted
with shared_preferences under `registry.v1`; Apps and Settings are always
on). Above 2 mph (either direction) only Drive and Charging (glance view)
stay open; Battery, Faults, Apps and Settings show a placeholder. A test
checks that every pane shown while moving, the strip, the card and the dock
keep text >= 24 px. Mini-app loading (rfw) is not in M0.

One SOC everywhere (`BusModel.displaySoc`): the charger's estimate while
charging or plugged in, the controller's pack SOC otherwise.

## Screens

- **Drive:** mph (168 px), gear, kW bar centred on zero (regen left, green),
  battery %, pack V, odometer; limit chip from `ctrl.limit_reason`;
  temperature chip only when warm (controller >= 65 °C or motor >= 110 °C:
  estimates, not controller settings). Text >= 24 px (tested), <= 3
  numbers per tile, no scrolling.
- **Charging:** see-through side view (the render in the cart's colour,
  dimmed) with one generic pack slab under the middle bench (never real
  batteries) that fills with SOC and pulses during equalize/balance, and a
  charge-port glow that breathes while charging; big %, charger V/A, AC
  volts, Ah in, time to full, phase track Bulk/Absorb/Finish/Equalize;
  hold-to-confirm Start/Stop/Equalize (1.5 s, `IntentIssuer.minHold`, timed
  by cart_core's issuer from finger-down to release, never by the caller)
  that mint a `ConfirmedIntent`. Only the Charging screen gets the command
  port (`ChargerCommandScope`). M0: sim mode only, and `cart_core` logs the
  command without sending anything. Above 2 mph it shows a glance view
  (side view and %, no controls). SOC: `BusModel.displaySoc`, so a finished
  charge still on AC shows "Charge complete".
- **Battery:** grade from `charger_health` findings (A none/info, B advice,
  C warning, D critical; `charger_health` itself has no grade), watering
  and equalize lines, compact "Log watering" row (date picker + confirm,
  saved in settings), charge-time sparkline with equalize charges marked
  (fl_chart). Sim history comes from a separate in-memory simulated charger.
- **Faults:** active faults/alarms with name, effect and remedy from the
  controller's fault table; history on request, oldest first by ring slot,
  times marked "approx."; the analog snapshot stored with each record is
  never exposed by `cart_core`, so it cannot be shown.
- **Settings:** theme Auto/Day/Night (Auto = night while the headlights are
  on, or by a fixed 19:00-07:00 schedule), cart colour swatches + hue
  slider (white default), headlights sim toggle, Release charger, sources,
  about.

## Art and recolour

`tool/prepare_art.py` (Pillow + numpy + OpenCV) builds `assets/art/` at 1x
as WebP from the chosen M0 cart-gfx renders (recipes in
`art/recipes/<stem>.json`, re-runnable with cart-gfx `rerender`):

| file | source (`art/out/...`) | size |
|---|---|---|
| `hero_front34.webp` | `front34/base/front34_base_full_s302_20261017T184227Z.png` (grey backdrop, seed 302) | 416x520 |
| `hero_front34_body.webp` | body-paint mask built by the script from that render | 416x520 |
| `side_xray.webp` | `side/base/side_base_full_s404_20261017T184846Z.png` (charcoal backdrop, seed 404) | 640x438 |
| `side_xray_body.webp` | body-paint mask built by the script from that render | 640x438 |

Hero: a GrabCut matte seeded by cart-gfx's rough cut-out, the outline, the
lower body and the roof, eroded 2 px and feathered, composited onto the
flat stage colour with a soft vignette (no halo of the old wall); the
windshield is pulled towards the stage as tinted glass. Side: the outline
under a wide feather, keeping half of the near-black studio floor, with
the borders faded to the stage so no backdrop rectangle shows. The art
ships opaque; BiRefNet on zeus would allow a true alpha cut later.

Recolour: `RecolorableImage` (cart_ui) draws the render, then multiplies
the masked region by the chosen colour in its own layer, so shading
survives and white leaves the render untouched. The body masks are
white-paint pixels inside hand-drawn panel polygons (hood/cowl, side boxes,
rear panels; never the seats, roof or grille). Check
`test/goldens/drive_red_warm_night.png` after changing them. If a render is
missing the vector `CartSilhouette` is drawn instead.

Headlight glow (blurred, parallel beams with a radial falloff, one end
point per lamp), charging and fault under-glows and the Charging pane's
pulsing charge-port glow are overlay layers placed by fractions from
`assets/cart/cart_profile.json` (per-cart config: art files, headlight
points and beams, pack slab rectangle, charge port, power-bar range).

## Assets from other packages

`tool/sync_assets.dart` copies `CartAssets.bundleFiles` (EXCAR tables,
fault tables, simulator seed) into `assets/excar/`;
`test/core_integration_test.dart` fails if a copy drifts from its source.

## Tests

`flutter test`: widget tests, an integration test against the real
`CartCore` sim, and goldens at 1280x720 (ratio 1.0) for every screen in day
and night (`test/goldens/`, regenerate with `--update-goldens`). Tests load
the bundled Inter fonts and Material Icons so goldens show real glyphs.

Fonts: Inter 4.1 (SIL OFL 1.1, `packages/cart_ui/fonts/OFL-Inter.txt`),
bundled; nothing is fetched at runtime.
