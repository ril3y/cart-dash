# UI redesign: critique notes (2026-10-17)

The redesign in `docs/specs/2026-10-17-ui-redesign-brief.md` was built,
rendered as goldens (`apps/cart_dash/test/goldens/`, 1280x720, ratio
1.0), and reviewed in four rounds against the brief's seven principles
and the Atlas reference. These notes cover what each round found and
what changed.

## The shell now

    StatusBar 56   battery glyph [pinned figures] · CART DASH · [alert] [links down] [status] BT clock
    CarStage 640 | ContentPane 544 | Rail 96 (Home, Media, Apps, Settings | volume)

Light first (#ECECEC, near-black ink, Atlas blue #4BB3E6). Night uses the
same layout with a charcoal palette. Montserrat 400-800 with tabular
lining figures, speed at 132 px.

## Where each fact appears (checked by a widget test on every pane)

| Fact | The one place |
|---|---|
| Speed | Inside the arch (hidden while charging, when it is 0 anyway) |
| SOC | On top of the arch; big inside the arch while charging. The status bar has a battery *glyph* only, with no number |
| Gear | The circled letter, top right of the stage |
| Pack volts and current | Battery pane, or the status bar when pinned there (Settings › Display › Top bar; pack volts by default). A pinned figure steps aside while a pane or Home widget showing it is open |
| Pinned figures | Up to 3 beside the battery glyph: pack V, pack A, MCU and motor °C, 12 V supply, key voltage, this drive's miles. Not speed, SOC, range or kW (the stage's). 24 px; faint while stale or unknown; figures that do not fit beside a long cart name drop whole, from the end |
| Brake inputs | Parking-brake telltale (P in a circle with arcs, "Parking brake") in the column under the gear while `drive.park_brake` is on and fresh; a pedal-brake telltale only while `drive.brake_pedal` is on and fresh. Each only when the active input map has verified that input (`ctrl.inputs_verified`); see docs/controller/input-maps.md |
| Limit reason | One line under MPH, only while limiting ("Limited to 25 mph", "Low battery: less power", "Running hot: less power", "At full power") |
| Fault state | The status-bar alert slot. It steps aside while Settings is open, because the Faults row and page show the faults there |
| Headlights | Headlamp glyph in the column under the gear. It steps aside while the Lighting pane is open, because that pane's switch shows the state |
| Time to full | Under the SOC in the arch while charging |
| Charger stage / plug state | Charging pane headline. The Home tile subtitle shows it only while that pane is closed |
| kW | Stage side column, left of the arch |
| ODO | One small line under the cart, only while parked |
| Now playing | Home tile or Media pane. While neither is open, a dim status-bar glyph (the app status-widget API) |

Removed: the "Driving"/"Parked"/"Charging"/"Fault" pills, both "Speed cap
25" chips, the left car card (it repeated speed, SOC and volts), boxed
stat tiles, the bottom dock, the temperature chip (heat now shows through
the limit line), and the SIM pill (now a faint 13 px marker that leaves
while moving).

## Round 1 (first render)

- The ground grid was too faint in day, with a grey haze band at the
  horizon and no visible hills. **Fix:** stronger lines, dunes rising on
  both sides, and a fade starting above the horizon.
- The car was too large: it overflowed the arch and its cropped bottom
  sat on the screen edge. **Fix:** smaller (280 px), lifted, with a
  contact shadow.
- kW and ODO collided with the arch strokes, and "Low battery: power
  reduced" was wider than the arch. **Fix:** side columns centred
  left and right of a wider arch (330 px), and shorter limit wording.
- The headlight icon was a flashlight. **Fix:** a painted low-beam
  telltale, `HeadlampIcon`.
- The now-playing glyph was accent blue, so it read as a badge. **Fix:** dim ink.
- Home rows did not fill the pane. **Fix:** row height computed from the
  pane.
- The Apps grid listed Home. Removed.
- Pack volts had disappeared from the whole UI, so the fact no longer
  appeared even once. **Fix:** live Pack V and current on the Battery
  pane.
- Fault count appeared twice (alert slot and Settings row). **Fix:** the
  slot hides while Settings is open.
- The charging glance wrapped an orphan word. Shortened.
- The pane title was indented 4 px off the content edge. Aligned.

## Round 2

- The bottom fade on the car smeared into a ghost. **Fix:** fade only the
  last 4.5 %, and add a stronger contact shadow.
- "100%" touched the arch edges. **Fix:** scale-down fit inside the arch.
- The green charge fill was heavy in day. Lightened.
- Headlight state showed twice while the Lighting pane was open (stage
  glyph and switch). **Fix:** the stage glyph steps aside.

## Round 3

- The Charging pane had a dead band between its boxed-looking 3-column
  facts and the buttons. **Fix:** label/value rows with hairlines, no
  boxes.
- The fault effect showed the raw `ShutdownMotor`. Now "Shutdown motor".

## Round 4 (final pass)

Checked every golden against the principles. No pills or badges are left.
There are no overflow or layout exceptions in any render. Radii are 20 px on
every tile, button and rail highlight. Touch targets are 64 px or more (rail,
back, tiles, hold buttons, volume, transport, which is 96 px while moving).
While moving, everything on screen is 24 px or more, and a test covers the
whole screen. Day and night are the same layout.

## Decisions worth a second look

- **Battery glyph without a %:** the brief lists "battery icon + %", but
  principle 1 puts SOC in one place, so the number lives only on the arch.
- **No power arc:** kW is a plain readout, green during regen. A thin arc
  would repeat the number, and the brief marks the arc as optional.
- **Status widgets hide while their app is on screen.** One rule covers
  the media glyph, the fault slot (Settings) and the stage headlamp
  (Lighting).
- **Settings is a list of pages** (Faults first with its count, Display,
  Charger, Data sources, About), not one long scroll. The fault slot opens
  Faults directly.
- **The charging stage stays head-on.** The see-through side view with the
  pack slab is not used: its render has a dark studio backdrop that looks
  wrong on the light stage. Its profile entry is kept for later.
- **Moving rule:** `BusModel.moving` is on above 1.0 mph either way, and
  off after 1 s under 0.3 mph. Glance views, hidden apps and the status
  bar all use it. Charger commands keep cart_core's own stricter check.
- **BusModel subscriptions are split by rate class** (drive 10 Hz,
  pack/ctrl 5 Hz, charger/body/faults 2 Hz). The single mixed
  subscription had been running at the slowest scope cap, which held
  speed to 2 Hz.

## Still to improve

- **Art.** The stand-in is a 3/4 render with a cropped front wheel and
  rough matte edges. The brief wants a head-on cut-out: swap the `stage`
  entry in `assets/cart/cart_profile.json` (and its mask). With head-on art
  the car can sit symmetrically in the arch, like the Atlas reference.
- **Outside temperature** is not shown, because the bus has no key for
  it. The left column has room once one exists.
- **The Lighting glance** is mostly empty. It could grow a second control
  (e.g. light bar) once there is one.
- **Album art** is a placeholder gradient until a real `MediaSource`
  supplies artwork.
- **The grid is static.** A slow scroll while moving would sell speed, at
  the cost of a repaint per frame on the head unit.

## Stage, 2026-10-26 (owner requests)

- **ODO moved** from the right of the arch to one small, dim line under
  the cart ("taking up space in the middle").
- **Bigger stage** with the freed width: arch 330x470 -> 390x560, cart
  280 -> 304 px wide, charging SOC 132 -> 150 px, the SOC/range label on
  the arch 28 -> 32 px. Speed stays 132 px. The telltales (parking brake,
  brake, headlamp) stack under the gear circle so the wider arch's
  corner stays clear of them. The stage/pane split is unchanged.
- **Charge animation:** while the charger reports (fresh) that it is
  charging, two soft bands rise from the bottom of the arch to the level
  behind the cart, one every 1.3 s. One controller; only the level's own
  layer repaints. Static under reduced motion, when not charging, when
  stale, and while the app is hidden.

