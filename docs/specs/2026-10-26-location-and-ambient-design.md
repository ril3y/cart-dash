# Location, sun, tides and themes

**Status:** DESIGN, 2026-10-26. Slices 1 (sun and moon) and 3 (themes) BUILT
2026-10-26; see [Built](#built-slices-1-and-3). Full moon tracking (slice 1b) BUILT
2026-10-26; see [Moon tracking](#moon-tracking-slice-1b). Places, tides and the head-unit
location capability are not built.

The owner's goal, in their words: make location a first-class citizen ("lots of times the cart is about
the island, the course etc"), show sunset and the sun's position on the main UI, maybe tides (an app
once the phone tether works), and possibly start on theming.

## The idea in one line

Location and time of day become **context** on the vehicle bus. **Themes** decide how that context
looks. The two stay separate: a theme never computes the sun, and the sun code never picks colours.

```
 GPS (head unit) ──► place resolver ──► place.*        ┐
 GPS + clock ──────► sun/moon (pure maths, offline) ─► sun.*  ├──► bus ──► theme + scene ──► stage, strip, widgets
 tide table (synced, cached) ─────────────────────────► tide.* ┘                     └──► apps (Tides, Map) and mini-apps
```

## 1. Sun and moon: offline, no network, cheap

- These are pure maths from latitude, longitude and the time (the NOAA solar position algorithm).
  They need no data and no internet, so they work on the island without a tether.
- Bus keys:
  - `sun.elevationDeg`, `sun.azimuthDeg`;
  - `sun.rise`, `sun.set`, `sun.goldenHourStart`, `sun.civilDusk`;
  - `sun.phase`: night / dawn / day / golden / dusk;
  - `moon.phase`, `moon.illumination`.
  - Updated once a minute.
- Fallback when there's no GPS fix: the last good fix, saved on the device. A rough position is
  fine for the sun, since 10 km moves sunset by seconds.
- **On the main UI:**
  - A sun arc: a thin horizon line with the sun dot moving along today's path, and sunset time
    and countdown ("Sunset 6:41 · in 1 h 12 m").
  - After dark it becomes the moon phase and sunrise time.
- **Real day/night:** the app's day/night palettes switch at actual civil dusk/dawn, not at a
  fixed clock time.
- **Later:**
  - "Headlights on?" hint at dusk; the ILL wire tells us if they are.
  - Sleep and dim rules that know it's night.

## 2. Places: where the cart is, in words

- A **place** is a named area: a circle or polygon with a kind (home, island, course, marina,
  club, road).
  - The owner defines places on the Map: long-press, name it, drag the radius.
  - Places are stored on the device only. Coordinates of the owner's home never go into the repo.
  - A theme or community pack can ship public places (e.g. a course's outline) as data.
- **Street name** comes from the offline map data already on the unit (OSM), so it needs no
  network.
- Bus keys:
  - `place.name`, `place.kind`, `place.street`;
  - `place.enteredAt`;
  - later `place.hole` for a course with mapped holes.
- **Where it shows:**
  - The status strip: "Bocilla Dr · Home island" instead of only the brand.
  - Trips: "Home → Marina, 2.1 mi".
  - The Map: place outlines.
- **Later uses:**
  - A per-place speed cap (owner-set, shown only; nothing is written to the controller).
  - Auto-open Map when leaving home.
  - A "course mode" layout (scorecard and hole distance) when on a course.

## 3. Tides: an app, data synced once, works offline

- Tide predictions are published ahead of time, so the app can download a year of high/low
  predictions for the nearest station once over Wi-Fi or the tether, and cache it.
  - The source is NOAA CO-OPS: free, no key.
  - After that it works offline for months.
  - The station is chosen once from the GPS position. We look up the right one for Placida
    when building; we will not guess an id here.
- Bus keys:
  - `tide.next` (high/low, time, height);
  - `tide.heightNow` (interpolated);
  - `tide.rising`.
- **Tides app:** a curve for today with "now", the next high/low, and moon phase (spring/neap).
  - It becomes a mini-app candidate once RFW mini-apps land.
  - **Home widget:** "High 4:12 pm · rising".
- **Honest limits:** these are predictions, not live water levels. Wind moves the real water.
  The app says so.

## 4. Themes: look, not logic

What a theme is: data plus assets, like the cart profile.

- **Palette:** day and night colours. It already exists as `context.palette`; this formalises it.
- **Type scale and corner style.**
- **Stage scene:** what is behind the cart.
  - Today it's the grid floor.
  - An "Island" scene would be water and sky.
  - A "Course" scene would be fairway green.
- **Scene driven by context:**
  - The sky gradient follows `sun.elevationDeg`: dawn pink, day blue, golden, dusk purple,
    night.
  - The water's shimmer can follow `tide.rising`.
  - The scene only reads bus keys, so it works in the simulator too, with a fake sun.
- **Brand mark:** BINTELLI today.

How themes are chosen:

- The owner picks a theme.
- Optionally "follow place": the Island scene at home, the Course scene on the course.
- Auto-dim and burn-in rules stay app-wide and apply to every theme. A moving sky also helps
  against burn-in.

## Head-unit tie-in

- **GPS:** today `main.dart` picks `AndroidLocationSource` with `Platform.isAndroid`.
  - In HeadUnit slice 1 it moves behind the head unit's `location` capability, auto-detected
    like the rest.
  - A unit without GPS falls back to the phone's location over the tether, or the last saved
    fix.
  - That's what makes Maps, sun and places work on any head unit.
- Sun, places and tides only read `gps.*` from the bus, so they don't care where the fix came from.

## Slices

1. **Sun on the main UI:**
   - `sun.*`/`moon.*` providers;
   - sun arc on Home;
   - day/night at real dusk/dawn.
   - Offline, small, high payoff.
2. **Places:**
   - define on the Map;
   - status-strip place and street name;
   - trip endpoints.
3. **Theme packs + scenes:** formalise the palette into a theme file; Island scene with a
   sun-driven sky; theme picker.
4. **Tides app:** station pick, yearly sync and cache, curve, Home widget. Its sync needs Wi-Fi or
   the tether (`docs/specs/wifi-preferred-networks.md`).
5. **HeadUnit location capability:** can run before or alongside 2.

## Questions for the owner

- Which places matter first: home island, the course (which one; does it have holes worth mapping),
  marina, club? *(Open.)*
- Sun arc on Home always, or only near sunrise/sunset? *(Not answered. Default built: a Home
  widget the owner places and resizes like any other; it is not on the default page.)*
- Theme ambition: one polished Island theme first, or a theme system with a picker straight away?
  *(Not answered. Default built: a small theme system with exactly two themes, Classic (today's
  look, pixel-identical, the default) and Island, and a picker in Settings › Display.)*

## Built (slices 1 and 3)

### Sun and moon: `packages/sky` (pure Dart)

No Flutter, no data, no network; the Tides app can use it as is. All times are UTC.

- `sunPosition(utc, lat, lon)` → `SunPosition(elevationDeg, azimuthDeg)`: the NOAA solar
  position algorithm (the NOAA Solar Calculator spreadsheet), elevation with NOAA's refraction.
- `SunDay.around(instant, lat, lon)`: the solar day whose noon is nearest `instant`:
  `solarNoon`, `civilDawn`, `sunrise`, `goldenHourEnd` (+6° rising), `goldenHourStart` (+6°
  setting), `sunset`, `civilDusk`, `alwaysUp` / `alwaysDown`, `elevationAt(t)`. Events are
  found by bisection on the elevation curve (−0.833°, −6°, +6°), so a polar day or night comes
  out as nulls instead of NaNs.
- `nextSunrise(after, …)`, `nextSunset(after, …)`.
- `SunPhase` (`night` / `dawn` / `golden` / `day` / `dusk`) and `sunPhase(elevation, rising:)`.
- `moonPhase(utc)` → `MoonPhase(phase 0..1, illumination, waxing, ageDays, name)`: Meeus ch. 47
  (main longitude terms) and ch. 48 (phase angle). Names: new, quarters and full within a day of
  their instant, crescents and gibbous between.
- `Sky.at(utc, lat, lon)`: all of the above in one value.
- `sunDeclinationDeg`, `equationOfTimeMinutes`, `sunLongitudeDeg`, `julianDay` (helpers).

Checked against published values (`packages/sky/test`): USNO one-day data for Washington DC
(June solstice), Tampa (December solstice and 2026-10-26) and Greenwich (March equinox), every
event within 90 s; NREL SPA's reference case (Reda & Andreas, NREL/TP-560-34302) within 0.05°;
Meeus examples 25.a, 28.b and 48.a; USNO's April 2024 moon phases (the eclipse new moon) within
0.002 of a lunation; Tromsø midsummer and midwinter. Public places only.

### Position and context: `SkyContext` (app)

- Input: a fresh `gps.*` fix; else the last good fix saved on the head unit (`sky.fix.v1`,
  rounded to 0.01°, about 1 km, saved only from **live** fixes, never simulated ones); else no
  sun data at all (the widget says "Waiting for GPS"; nothing is made up).
- Recomputed on the app's existing minute tick, and at once when the first fix arrives or the
  cart moves 5 km.
- **Not on the vehicle bus.** Only cart_core holds the bus writer and its key registry is
  vehicle data; computing the sun there would break cart_core's purity. It is exposed the way
  the other app-level context is (trip meter, power monitor): `DashController.sky`, a
  `ChangeNotifier` whose `sky` carries the values the design calls `sun.elevationDeg`,
  `sun.azimuthDeg`, `sun.rise`, `sun.set`, `sun.goldenHourStart`, `sun.civilDusk`,
  `sun.phase`, `moon.phase`, `moon.illumination`, plus `path` (the day's sun path sampled for
  drawing) and `civilNight` (a `ValueListenable` that changes only at dusk and dawn). If
  mini-apps need them, a read-only `sky.*` view can be added beside the bus later.

### Real day/night

`ThemeChoice.auto` (`autoNight` in `settings.dart`): night while the headlights are on; else
civil night (sun more than 6° down) when there is sun data; else the old 19:00–07:00 schedule.
The root only listens to `civilNight`, so the theme flips at real dusk and dawn without a
rebuild every minute. Tested at Tampa: still day at 19:10 (schedule says night) until civil dusk
19:14; still night at 07:05 (schedule says day) until civil dawn.

### Themes: `ThemePack` (cart_ui)

A theme is data: `id`, `name`, `blurb`, `day` and `night` `CartPalette`s and a `StageScene`.
`CartTheme` now carries the pack; `context.themePack` reads it. `StageBackdrop` draws the
pack's scene; the car stage uses it in place of the grid. Settings keep `themePack` (default
`classic`; an unknown id falls back to Classic). `CartPalette` gained `sun` and `moon` colours
(defaults, unused by Classic's existing widgets).

- **Classic**: `CartPalette.day` / `.night` and `GroundGrid(horizon: .6)`, exactly as before.
  Every existing golden is unchanged except three whose content changed: `settings_display_day`
  and `_night` (the new picker) and `home_picker_day` (the new widget in the list).
- **Island**: sea-glass palettes with a lagoon-teal accent (hue kept 30°+ from the charge green)
  and a scene of sky, sea and sand (`IslandScene`):
  - the sky follows the sun's elevation through keyframes: night, dusk purple / dawn pink, rose,
    sunset orange, golden, day blue (separate dawn and dusk keys);
  - colours are kept legible for the palette in force: under a day palette the sky never drops
    below a soft tint, under a night palette never rises above a deep one (unit-tested at every
    elevation), so the stage's ink always reads;
  - the sun disc and glow sit by azimuth (east left, west right) and set into the sea; at night
    stars, and the moon drawn at its phase;
  - motion: glints on the water, the sun's glitter path, foam washing at the shoreline, stars
    twinkling. One 15 fps clock, its own repaint boundary (the sky repaints about once a
    minute); off under reduced motion, while the app is hidden, and when tickers are disabled
    (the dim saver), so burn-in protection works as before.
  - The scene reads only the sun context, so the simulator's demo GPS gives it a real sun, and
    tests drive it with a fixed clock.
- **Settings › Display**: "Theme" with a live swatch per pack (its palette, its scene lit by
  the sun now, a small arch and cart), then "Day and night" (the old Auto/Day/Night).

### The scene behind the whole screen; Island v2 (2026-10-27)

Owner, on the cart: the Island theme was weak, the cart looked like it stood on the water, and
the sky, sea and beach should carry on behind the other widgets, for every theme.

- **Full-screen scene.** `ShellScenery` (car_stage.dart) draws the theme's scene under
  everything in the shell: status bar, stage, Home's widgets, panes, rail and the driving HUD
  (`SceneBehind` in shell_scaffold.dart, the first child of the shell's ground). The car stage
  draws no scene of its own and is see-through. A `SceneFrame` (fractions of the screen) lines
  the scene up with the cart: the stage's centre line on the info side (272 px, or 912 px with
  the info on the right) and the cart's wheels at the status bar plus `CarStage.cartBottom`
  (660 px). The frame depends only on the side, so opening an app never repaints the scene.
- **Cards over it.** Home's widgets are see-through tiles (`CartTile.color`,
  `glassTile` = surface at 84 %), 20 px apart; an app's pane is a card (`PaneCard`: background
  at 86 %, the Controller and Trips tables at 94 %) with 12-16 px of scene around it. Home has
  no card of its own. The pane's content keeps its old width (600 px beside the stage, 934 px
  focused). The driving HUD keeps its frosted card (background at 78 %, `SceneGlass.hud`, with
  its small blur). A tinted fill rather than a backdrop blur under every card: a blur re-runs
  on every motion frame. Contrast is tested (cart_ui `scene_test.dart`): both scenes rendered at
  20 lights for both palettes; body text keeps 7:1 over the card on the scene's brightest and
  darkest pixel (the moon's disc, the sun's core), secondary text 4.5:1 over its brightest and
  darkest region, and the same for the HUD. Island's day secondary ink went a shade darker
  (`#475A60`) for it.
- **Island v2.** The horizon is 268 px above the cart's ground line, so the sea sits behind the
  cart's upper body; the shoreline is 160 px above it under the cart (a sandy point) and curves
  toward the viewer away from it, so the wheels always stand on sand (`IslandGeometry`, tested:
  the foam's highest wash is 120+ px above the wheels across the cart's width). Layers: a sky
  gradient through night, dawn pink / dusk purple, rose, golden and day; a far island with two
  small palms; the sea in three tones with still wave rows; a path of light on the water under
  a low sun or the moon; wet sand mirroring the sky; dry sand (moonlit at night); a dune with
  fine dune grass rising at the far sides. Motion: stars (more as the sky darkens, a gentle
  twinkle, none in the moon's glow), swells rolling in, glints, the glitter path under the sun
  or the moon, foam washing at the shore.
- **The real moon.** `SceneLight` carries the moon's altitude, azimuth and bright-limb angle
  (`sceneLightFor(sky, moon)` from `SkyContext.moon`); the moon is drawn where it is (east
  left, west right, altitude up the sky), at its phase and tilt via `paintMoon`, set into the
  sea when below the horizon, pale by day. It is nudged sideways out of the stage's readout box
  so it never sits under the speed or the kW. Without a position it falls back to a fixed spot
  at night.
- **Classic** keeps its look: the same grid (the horizon 206 px above the cart, as on the
  stage), now running on to the screen edges behind the cards, the sky its plain background.
- **Settings › Display**: each half of a theme's swatch is the screen in miniature (the scene,
  the arch and cart, Home's see-through cards), drawn at 1280 x 720 and scaled down.
- **Performance** (head unit: Unisoc, 1280 x 720). The still layers (Island's sky, sea, sand;
  Classic's grid) are drawn once into a GPU image (`CachedPaint`, `Picture.toImageSync`) and
  redrawn only when the light, palette, size or frame changes (about once a minute); every frame
  after costs one textured quad. Only Island's motion layer repaints, on one 15 fps clock, in
  its own repaint boundary: about 300 small draws a frame (190 stars at most, 4 swells, 90
  glints, 30 glitter, 2 foam strokes). The scene sits in its own boundary under the shell, so
  the widgets over it never repaint it (tested: bus updates, an app opened and closed while the
  motion runs leave the still layer's paint count unchanged). No blur over the scene except the
  HUD's small card. Reduced motion, a hidden app and the dim saver stop the clock as before.

### Sun arc Home widget: `builtin.map.sun` ("Sun and moon")

Offered by the Map app (it comes from where the cart is; tapping opens the Map). Spans 1×1,
2×1 (default), 2×2; not on the default Home page.

- Sun up: "Sunset 6:50", "in 25 m", and the arc: a thin horizon, the day's path (travelled part
  solid gold, the rest dashed, under the horizon a fading trace), rise/set ticks and a glowing
  sun dot. 2×1 adds when golden hour starts ("Golden hour 6:18", or "Golden hour now"); 2×2 has the headline "Sunset 6:50 · in 25 m", sunrise
  and sunset under the arc's ticks, dawn, golden hour, dusk, and the moon.
- After sunset: the next sunrise and its countdown, and the moon's phase (drawn) with how much
  is lit; the 2×2 arc shows tomorrow's path.
- Times are rounded to the minute, as almanacs give them.

Goldens: `island_day`, `island_golden`, `island_dusk`, `island_night`,
`island_settings_display_day`, `widget_sun_{small,wide,large}_{day,night}`.

### Moon tracking (slice 1b)

`packages/sky/lib/src/lunar.dart`, Meeus *Astronomical Algorithms* (2nd ed.): ch. 47 in full
(tables 47.A/47.B, the ELP-2000/82 truncation, about 10" in longitude), ch. 22 nutation (low
precision), ch. 12 sidereal time, ch. 11/40 topocentric parallax (rectangular, sea level),
ch. 16 refraction (Saemundsson), ch. 14 parallactic angle, ch. 48 bright limb and phase angle.
ΔT from Espenak & Meeus's polynomials.

- `moonGeocentric(utc)` / `moonGeocentricJde(jde)` → apparent λ, β, distance, α, δ, parallax.
- `moonPosition(utc, lat, lon)` → `MoonPosition`: topocentric `altitudeDeg` (with refraction)
  and `geometricAltitudeDeg`, `azimuthDeg` (from north), `distanceKm` (observer) and
  `geocentricDistanceKm`, `angularDiameterDeg`, topocentric α/δ and `hourAngleDeg`,
  `parallacticAngleDeg` (q), `brightLimbAngleDeg` (χ, from celestial north through east),
  `phaseAngleDeg`, `illumination`, `waxing`, `isUp` (upper limb over the apparent horizon).
  The drawing angle is `brightLimbScreenDeg` = q − χ: where the lit side faces, degrees
  clockwise from straight up for the observer (a renderer rotates the crescent by it; it is
  why a tropical crescent is a "boat" and a southern one is lit on the other side).
- `MoonDay.around(instant, lat, lon, {utcOffset})`: local midnight to midnight (the zone's
  offset, else mean solar time), `rise`, `set`, `transit` (+ altitude), each nullable (about
  once a month there is no moonrise, or no moonset, or no transit that day), `alwaysUp` /
  `alwaysDown`, `altitudeAt(t)`. USNO's definition: upper limb on the horizon, topocentric,
  34' refraction. 20-minute samples, then bisection to a second.
- `nextMoonrise(after, …, {within: 3 days})`, `nextMoonset(…)`: null when none in the window.
- `nextFullMoon(after)`, `nextNewMoon(after)` → `Syzygy(kind, at, distanceKm, perigeeAt/Km,
  apogeeAt/Km, perigeeFraction, isSupermoon, isMicromoon)`. The instant is where the apparent
  elongation is 0°/180° (Newton on the ch. 47 moon and the NOAA sun). **Supermoon definition**
  (Nolle 1979, as NASA quotes it): the new or full moon is within 90 % of the way from apogee
  to perigee of its own orbit, `(apogee − d) / (apogee − perigee) ≥ 0.9`, with the perigee and
  apogee nearest it in time (found on the distance curve); micromoon the mirror, `≤ 0.1`.

Accuracy against published values (`packages/sky/test/lunar_test.dart`):

- Meeus 47.a: λ, β to 1e-7°, Δ to 0.02 km, π to 1e-7°; α, δ to 0.00003° (the low-precision
  nutation). Meeus 48.a: χ 285.05° (book 285.0°), k 0.6786.
- USNO one-day data, Tampa (6 days) and Washington DC (4 days): every moonrise, moonset and
  transit within 40 s (asserted at 2 min), including Tampa 2024-12-22 with no moonrise and
  DC 2024-10-17 with no transit; Tromsø continuously below (2025-06-11) and above (2025-12-04).
- USNO phase times (Aug, Oct 2024; Apr 2024 eclipse new moon) within a minute.
- Perigee 2016-11-14 356,512 km 11:23 UTC (published 356,509 km, 11:23); 2024-10-17 357,172 km
  00:53 (published 357,175 km, 00:51). Supermoons Aug, Sep, Oct, Nov 2024 (NASA's four in a
  row); 2024-02-24 a micromoon; 2024-04-23 neither.
- The bright limb points along the great circle to the sun within 3° (Tampa, DC, Sydney,
  Tromsø; morning and evening; crescent lit lower right in Tampa, lower left in Sydney).

App side:

- `SkyContext.moon` → `MoonNow`: `position` (altitude, azimuth, illumination,
  `brightLimbDeg`, `up`), `nextRise`, `nextSet` (within 2 days), `nextFull`, `nextNew`,
  `nearFull` (a full moon within 36 h), `supermoon`, and `path` (`MoonPath`: tonight's
  altitudes from the evening's sunset to the next sunrise, 49 samples). The position is
  recomputed every minute; events, syzygies and the path only when one passes, the fix
  changes or an hour goes by.
- `MoonGlyph` (cart_ui) takes `limbDeg`; `paintMoon(…, limbDeg:)` rotates the lit side to it
  (without it the old northern view). `MoonArc` / `MoonMark`: a `SunArc` in the moon's colour
  with the moon at its phase and tilt riding it.
- Sun and moon widget, after dark: the moon at its phase and real tilt (while up), its next
  event ("Moonset 9:14" / "Moonrise 6:52"), a "Supermoon" pill (1×1: the text "Supermoon");
  2×2: a small arc of the moon's path tonight with the moon on it, and "Moonset 9:14 · rise
  7:52".
- Tides: the spring/neap chip carries the moon's phase glyph, and "· New moon" / "· Full moon"
  when the trend is spring and a syzygy is within 3 days (`springMoonLabel`, a pure lookup on
  `moonPhase`).
- Not wired yet (TODOs at the sites): the weather night icon (`weather_art.dart`) and the
  Island scene's moon should use `paintMoon` with the real phase and `limbDeg`.

Goldens regenerated: `widget_sun_small_night`, `widget_sun_wide_night`, `widget_sun_large_day`,
`widget_sun_large_night`, `tides_day`, `tides_night`.

### Not done

- Places (slice 2), tides (slice 4), the head-unit location capability (slice 5).
- No "Course" scene, no "follow place" theme choice, no tide-driven shimmer, no headlights hint.
- The moon is drawn at a fixed spot in the Island sky (its phase is real; its position is
  computed by `moonPosition` but not yet used there).
