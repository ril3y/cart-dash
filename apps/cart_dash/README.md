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
- Settings > Data sources switches per bus at runtime. In M0 only the
  simulators and the EXCAR TCP bridge are wired; controller replay/live and
  the live BLE charger refuse with a reason.

## Layout (UI redesign brief, `docs/specs/2026-10-17-ui-redesign-brief.md`)

Light first, after the Atlas golf-cart UI; night is the same layout on a
dark palette. Critique notes: `docs/specs/ui-redesign-notes.md`.

`ShellScaffold` (1280x720):

- **StatusBar** 56 px: battery glyph (no number: the SOC is on the arch),
  the wordmark (from `cart_profile.json`), one alert slot (red for a fault,
  amber for alarms only; tap opens Settings > Faults), link icons only
  while the charger or controller link is down, apps' status widgets,
  Bluetooth, clock. SIM/REPLAY is a faint dev marker. The wordmark and the
  marker leave while moving.
- **CarStage** 640 px, always visible: the cart on a painted perspective
  wireframe ground (`GroundGrid`) inside the arch (`StageArch`); SOC on top
  of the arch with the range estimate beside it ("88% | 31 mi"; not while
  charging, not while the SOC is unknown or stale), speed (132 px) and MPH inside, the limit reason as one quiet
  line under MPH only while `ctrl.limit_reason` is set, the circled gear
  letter, a headlamp glyph only while `body.lights` is on, kW (left) and ODO
  (right, parked only). Beside the kW number, just inside the arch's left
  leg, a thin zero-centred power line: draw grows up in ink to
  `limits.maxDrawKw`, regen grows down in green to `limits.maxRegenKw`
  (each side full at its own max); about zero or stale it is just the
  faint track and the zero tick. Charging or plugged in (and not moving): green
  arch with a rising fill (breathes during equalize/balance), SOC big in
  the arch and "Full in ..." under it.
- **ContentPane** 544 px: the open app's pane, or its glance while moving.
- **Rail** 96 px: Home, Media, Apps, Settings, then the volume slider and
  mute. No bottom dock.

Each fact appears once on screen: speed, SOC and gear on the stage, pack
volts on the Battery pane, the limit reason under MPH, fault state in the
status-bar alert slot (which steps aside while Settings is open). A widget
test counts them on every pane.

## Apps and the registry

Built-ins register through the same API mini apps will use (`AppEntry`:
id, label, icon, `pane`, optional `glance`, optional `HomeTile`, optional
`status` widget, `rail`, `locked`). `AppRegistry` keeps enable/disable and
order (shared_preferences, `registry.v1`); Home, Apps and Settings are
locked on, and Settings is always on the rail.

Moving: one rule in `BusModel.moving` (on above 1.0 mph either way, off
after 1 s under 0.3 mph). Home, Media, Charging and Lighting have glance
views; Battery, Apps and Settings show "... is available when parked". A
test checks that everything on screen while moving keeps text >= 24 px.

One SOC everywhere (`BusModel.displaySoc`): the charger's estimate while
charging or plugged in, the controller's pack SOC otherwise.

- **Home:** registry-ordered tiles (Media wide, Charging, Battery, Trip,
  Lighting), three rows a page, paged with dots when needed. Settings has
  no tile (its gear is always on the rail).
- **Media:** now playing (art, title, artist, phone, progress),
  prev/play-pause/next, phones (connected/paired) and "Add phone" (sim
  sheet only). Backed by `packages/media_source` (`MediaSource`,
  `SimMediaSource`); not vehicle data, so not on the bus. Moving: title and
  three 96 px buttons.
- **Charging:** what the charger is doing, the phase track, charger
  output V/A, AC line, Ah put in, and hold-to-confirm Start/Stop/Equalize
  (1.5 s, `IntentIssuer.minHold`, timed by cart_core's issuer from
  finger-down to release, never by the caller) that mint a
  `ConfirmedIntent`. Only the Charging pane gets the command port
  (`ChargerCommandScope`); its glance has no controls. M0: sim mode only,
  and `cart_core` logs the command without sending anything. SOC and time
  to full are on the stage.
- **Battery:** grade from `charger_health` findings, pack volts and
  current, charge-time sparkline (equalize charges marked), watering and
  equalize lines with "Log watering", the top findings.
- **Trip:** This drive and Since charge side by side: miles, energy used,
  regen recovered (green), net, Wh/mi, Ah/mi, regen share, average speed
  while moving, moving time, when each started; the range basis (SOC x
  usable kWh / Wh/mi, learned or default); "Reset this drive" with a
  confirmation. Home tile: this drive's miles and Wh/mi. See "Trip meter".
- **Lighting:** the headlights (`body.lights`) with the simulator toggle
  standing in for the head unit's ILL input.
- **Apps:** tiles for every enabled app; Edit for on/off and order.
- **Settings:** Faults (active first with remedies, history on request,
  "approx." times; the analog snapshot is never exposed), Display (theme
  Auto/Day/Night: Auto = night while the headlights are on or 19:00-07:00;
  cart colour), Charger (release), Data sources, About.

## Art and recolour

The stage art is one entry in `assets/cart/cart_profile.json` (`stage`:
image, optional body-paint mask, size, headlight points); swap the render
there. The stand-in `assets/art/stage_standin.webp` is the cart-gfx
front34 seed-302 render with the cut-out matte of
`docs/mockups/standin_cart.png`, so the existing body mask
(`hero_front34_body.webp`) still lines up; the accurate head-on render
replaces it later. `side_xray*.webp` (the see-through side view for the
pack slab) stay in the profile for a later charging view.

`tool/prepare_art.py` (Pillow + numpy + OpenCV) built the M0 masks from
the cart-gfx renders (recipes in `art/recipes/<stem>.json`).

Recolour: `RecolorableImage` (cart_ui) draws the render, then multiplies
the masked region by the chosen colour in its own layer, so shading
survives and white leaves the render untouched. Check
`test/goldens/home_red_derate_night.png` after changing a mask. If a render
is missing the vector `CartSilhouette` is drawn instead. At night the
headlight glow is drawn from the profile's lamp and beam points.

## Power sign (`limits.invertPackCurrent`)

`drive.power_kw` is `DCVoltage x DCCurrent / 1000` from the controller,
assumed draw positive and regen negative. That sign is unverified on the
real cart: every capture so far was parked. If the first real drive shows
regen as draw (the line grows up and the number stays ink while coasting
downhill or braking), set `"invertPackCurrent": true` under `limits` in
`assets/cart/cart_profile.json`. `CartProfile.packSign` is the one place
it is applied; it flips both the stage power (kW number and line) and the
Battery pane's pack current. No code change needed.

## Trip meter (`lib/src/trip/`)

`TripMeter` is pure Dart; `TripTracker` samples the `BusModel` every
100 ms (on a timer: the bus publishes only changes, so a steady cruise
sends nothing for seconds) and saves to shared_preferences (`trip.v1`)
every 30 s, at once after any reset, and on dispose. Display/accounting
only: it never sends anything to the charger or controller.

- **Distance:** the controller odometer (`ctrl.odometer_km`, 0.1 km
  steps, 1 Hz) is preferred, so trip miles agree with the ODO and survive
  dropped samples; speed is integrated between odometer steps and each
  step replaces the speed estimate. Stale/stuck odometer: speed alone.
  Backwards steps or steps faster than 65 km/h are not believed.
- **Energy:** `pack.voltage` x `pack.current` (through
  `CartProfile.packSign`, like the stage) x dt, draw as out, regen as in,
  Ah and Wh separately. Not integrated: stale values, gaps over 2 s,
  currents outside -500..700 A (the DCCurrent plausibility gate), and
  anything while `charger.charging` or `charger.ac_present` is fresh-true.
  Stale charger flags do not block (after an unplug the charger's BLE goes
  quiet and its last values go stale).
- **Auto-reset rules (assumptions):**
  - *This drive* starts over after 30 min without controller data (key
    off), when a charge completes, or by hand.
  - *Since charge* starts over when a charge completes: `charger.charging`
    went fresh-true then fresh-false having reached SOC >= 95 % (the bus
    has no "complete" phase; `charger.phase` is -1 idle or the stage
    index). If the head unit was off during the charge: the first SOC after
    a 30 min key-off gap is >= 95 % and at least 15 points above the last
    SOC before it. Partial charges reset nothing.
- **Range:** SOC x usable Wh / recent Wh/mi, net of regen. The recent
  Wh/mi is a plain average over the first 10 mi learned, then an
  exponential average by distance (window 10 mi), updated every 0.1 mi
  and kept across trips; until 1 mi has been learned the profile's
  `battery.defaultWhPerMile` (150) is used. Shown on the stage only;
  hidden while charging or when the SOC is unknown or stale.
- **Usable energy (assumption, `battery` in `cart_profile.json`):** 8 x 6 V
  flooded lead-acid, `nominalV` 48, `ratedAh` 220 (a T-105-class guess:
  check the battery label), `usableFraction` 0.5 (half the rated capacity
  between 100 % and 0 % on the dash SOC, to spare the pack): 5.28 kWh.
  Edit the profile; no code change needed.

## Assets from other packages

`tool/sync_assets.dart` copies `CartAssets.bundleFiles` (EXCAR tables,
fault tables, simulator seed) into `assets/excar/`;
`test/core_integration_test.dart` fails if a copy drifts from its source.

## Tests

`flutter test`: widget tests, an integration test against the real
`CartCore` sim, and goldens at 1280x720 (ratio 1.0): every pane parked and
(with a glance) moving, day and night, plus charging, a fault and a red
cart (`test/goldens/`, regenerate with `--update-goldens`). Tests load the
bundled Montserrat and Material Icons so goldens show real glyphs.

Fonts: Montserrat (SIL OFL 1.1, `packages/cart_ui/fonts/OFL-Montserrat.txt`),
bundled; nothing is fetched at runtime.
