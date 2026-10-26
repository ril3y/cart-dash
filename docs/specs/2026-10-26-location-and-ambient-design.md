# Location, sun, tides and themes

**Status:** DESIGN, 2026-10-26. Not built.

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
  marina, club?
- Sun arc on Home always, or only near sunrise/sunset?
- Theme ambition: one polished Island theme first, or a theme system with a picker straight away?
