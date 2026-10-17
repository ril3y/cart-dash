# Cart Dash UI redesign brief (2026-10-17)

Owner feedback on the M0 dash: it doesn't look like the Tesla/Atlas UI they
want, and it's cluttered — "random badges like Driving everywhere, Power
limited in weird multiple places". Target: the **Atlas golf-cart UI**
(reference image: `docs/mockups/atlas_reference.png`), adapted to our
**1280x720 landscape** head unit. Starting layout: `docs/mockups/atlas-drive.html`
(open it in a browser; the car image there is a stand-in).

## Principles (the review checks these)

1. **Each fact appears once on screen.** Speed, SOC, gear, volts, the limit
   reason, fault state: one place each. No "summary card" repeating the
   main pane.
2. **No status badges that restate the obvious.** Remove "Driving",
   "Charging" pills over the car, duplicated chips. State is shown by the
   scene itself (arch colour, car pose, the pane that's open), not labels.
3. **The limit reason shows only while it's actually limiting**, as one
   quiet line under MPH (e.g. "Limited to 25 mph", "Low battery: power
   reduced"). Never a chip, never twice, never in the status bar.
4. **Light first.** Light grey background (#ECECEC-ish), near-black ink, one
   accent (Atlas blue #4BB3E6) for the arch/active states. Green only for
   charging, amber/red only for real warnings/faults. Night = the same
   layout with a dark palette, not a different design.
5. **Few boxes.** Soft rounded tiles only for tappable things (home tiles,
   buttons). Stats are plain text, no bordered stat tiles.
6. **Calm type.** One geometric sans (Montserrat or similar, bundled with its
   OFL licence, no runtime fetch), tabular figures for numbers, weights 400–800.
   Big speed (~130 px), everything else restrained.
7. **Head-unit ergonomics:** touch targets >= 64 px; while moving, every
   visible text >= 24 px and only glance content (existing rule and test).

> **Note (2026-10-17):** the owner overruled this: all apps are available, and look the same, while moving. Only charger commands (Start/Stop/Equalize) are refused while moving.

## Layout (landscape)

- **Status bar (top, ~56 px):** battery icon + %, centred small wordmark
  (text, "CART DASH" or the cart's name — no vendor logos), Bluetooth icon,
  clock. One alert slot: an amber/red fault icon only when a fault/alarm is
  active (tap → Settings › Faults). Link-health (charger/controller) icons
  only when a link is down. The SIM/REPLAY badge becomes a small dev-only
  marker, not a bright pill.
- **Car stage (left ~640 px), always visible:** the cart on a perspective
  wireframe ground grid; the arch frame (blue, fades downward) with SOC on
  top; big speed + MPH inside; the circled gear letter (R/N/F); headlight
  icon only when lights are on; outside temp if known (else nothing);
  small ODO and kW readouts. Power can be a thin regen/power arc or line,
  not a bar in a box. (Built: a thin zero-centred line just inside the
  arch's left leg beside the kW number, draw up in ink, regen down in
  green, scaled to the profile's `maxDrawKw`/`maxRegenKw`. The regen sign
  is unverified on the real cart; `limits.invertPackCurrent` in
  `cart_profile.json` flips it without a code change.) Charging: arch turns green, SOC in the arch, time to
  full under it; the stage may switch to the side see-through view with the
  generic pack slab under the middle bench.
- **Content pane (right):** Home = paged tiles (dots): a wide Media
  now-playing tile, Charging, Lighting, Battery (and registered apps).
  Tapping a tile opens that app in this pane; the car stage stays.
- **Right rail (~96 px):** Home, Media, Apps, Settings (gear) icons, a
  separator, and a vertical volume slider with its number (sim for now).
  No bottom dock.
- **Settings:** theme, cart colour, release charger, data sources, About,
  and a **Faults** section (active faults/alarms first, history on request).
  Faults is no longer a top-level app.

## App registration (needed for Media and future mini apps)

A built-in app declares: id, label, icon, its pane builder, a glance builder
(what shows while moving), an optional home tile, and an optional status
widget (e.g. a now-playing chip). The existing registry (enable/disable,
order, can't lock yourself out) carries over; Settings is always reachable via
the rail gear. Media is the first app built on it.

> **Note (2026-10-17):** the owner overruled this: all apps are available, and look the same, while moving. Only charger commands (Start/Stop/Equalize) are refused while moving.

## Media app (M0: simulated)

Now-playing (art, title, artist, source device, progress), prev/play-pause/
next, a "Phones" list (paired/connected + "Add phone"). Behind a
`MediaSource` interface with a `SimMediaSource` for the Mac. Real Android
backend later: phone audio arrives over classic Bluetooth A2DP sink/AVRCP via
the head unit's own Bluetooth stack; we read and control it through
Android MediaSession (`MediaSessionManager`/notification listener). Not BLE.
While moving: glance view only (3 big buttons + title).

> **Note (2026-10-17):** the owner overruled this: all apps are available, and look the same, while moving. Only charger commands (Start/Stop/Equalize) are refused while moving.

## Keep

All safety rules: read-only controller; charger start/stop/equalize via
hold-to-confirm ConfirmedIntent only on the Charging pane, refused while
moving; apps that browse are hidden while moving; the 24 px moving test; one
SOC rule (`BusModel` SOC); value smoothing for live numbers.

> **Note (2026-10-17):** the owner overruled this: all apps are available, and look the same, while moving. Only charger commands (Start/Stop/Equalize) are refused while moving.
