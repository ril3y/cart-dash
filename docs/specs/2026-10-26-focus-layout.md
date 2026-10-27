# Focus layout: data-rich apps go full width

**Status:** BUILT, 2026-10-26 (branch off `feature/live-data`). Not installed on the unit.

Owner's words: *"the trips page looks a bit busy with numbers which is fine but it's such a small
screen that the full ui for the cart needs to go. If you click on trips it should hide the rest of
the app; in fact most should do this?"*

Follow-up, same day: *"the N/F/R stuff and parking brake in the center is off; it makes everything
else smaller. Move this to a header or something and increase the widget area, then perhaps shrink
the cart left side by 15%, grow the widget area."*

## 1. Layout

The head unit is 1280×720. The status bar stays at 56 px and now carries the gear letter and the
telltales at its left (section 2a).

    Home, Lighting, Apps          [ CarStage 544 | ContentPane 640 | Rail 96 ]
    an app with focus             [ Cluster 176  | ContentPane 1008         | Rail 96 ]

- A focused pane is 1008 px wide, or about 960 px inside its padding (24 px each side). Beside
  the stage it is 640 px, or about 608 px inside its padding. Before this change it was 544 px
  (about 512 px inside).
- Home never focuses. Its widgets sit beside the stage, and their two grid columns are now
  wider.
- The stage is **unmounted** while an app has focus, so its surge, breathe and headlight
  animations stop ticking. It mounts again on Home.
- On a switch, whichever arrives (the stage or the cluster) fades in and slides 8 % in from the
  left over 280 ms, easeOutCubic.
  - The pane itself swaps at once, because it is a different app anyway.
  - The first build (app start) does not animate.
  - Reduced motion (`MediaQuery.disableAnimations`) switches at once.
  - The animation wrappers stay in the tree after the animation ends, so the child is never
    remounted.
- **Exception:** Settings › Display keeps the stage, because its colour swatches recolour the
  cart there.

## 2a. Gear and telltales in the status bar

The gear circle and its telltale column used to sit at the top right of the stage, which kept the
stage at 640 px. They now lead the status bar, at its left (nearest the driver), in both layouts
(`DriveTelltales` in `status_bar.dart`):

- **Gear:** a 46 px `GearCircle`, as large as the 56 px bar allows.
- **Telltales:** each 34 px, shown only while on:
  - the parking brake, in red (`fault`);
  - the brake pedal;
  - the headlights.
- **Rules:** the stage's rules carry over unchanged. The brakes show only while they are fresh
  and the input map has verified them. The headlights step aside while Lighting is open.
- **Keys:** `status.gear`, `status.park_brake`, `status.brake` and `status.headlights`, which
  replace the old `stage.*` keys.
- **Battery glyph:** it moves to the right, beside the clock, as on a phone. This leaves the
  owner's three widest top-bar figures their room beside the wordmark. When several telltales
  are lit at once, figures drop whole from the end, as already designed for a long cart name.
- **Unchanged:** the alert slot, the weather icon, the link icons, apps' status glyphs and
  Bluetooth.

## 2b. Stage at 544 px

The stage is 15 % narrower than before (640 → 544 px). Removing the gear column freed most of
that width.

| Element | Before | After |
|---|---|---|
| Arch | x 150–540 | x 140–504 (364 px wide) |
| kW column | 150 px | 140 px |
| Cart render | 304×380 | 280×350 (same bottom, so the roof sits 30 px lower) |
| Contact shadow | | scaled to match |

- The arch's top flat edge is narrower than the SOC/range label's gap. The painter already
  handles this case.
- The charge readout keeps its size. The "Full in …" and post-charge lines ("Equalizing",
  "Balancing" in blue, from d44f44f) clear the roof by about 30 px more than before.

## 2c. Compact cluster (`lib/src/shell/focus_cluster.dart`)

The cluster is a narrow **column** rather than a top strip, for three reasons:

- **Height is the scarce axis.** Panes get 664 px of height. Charts, lists and the hold-to-confirm
  rows all need it, and a strip would take 80–100 px of it. Width, by contrast, is the thing we
  just freed up.
- **It is where the eye already goes.** The stage, with the speed in its arch, was on the left.
  The speed stays on the left at a similar height, so the driver's glance does not move.
- **The speed can stay big.** A strip would cap the digits at about 60 px. The column takes them
  at 112 px.

From top to bottom, each fact appears once (the stage is gone; the gear and the parking brake are
in the status bar, section 2a):

| Fact | Shown how |
|---|---|
| Speed | 112 px (the `speed` style), parked or moving, so nothing jumps when the cart sets off. Faint 0 when unknown. |
| MPH | Under the speed. |
| Limit reason | Up to two lines at 24 px (warn colour for the warning ones), only while something limits. |
| SOC | 40 px. While the charger reports (fresh) that it is charging, it turns green with a bolt. |
| Range | `mi`, on the stage's rule: not while plugged in or charging, and only while the SOC is known and fresh. |

Every text in the cluster is at least 24 px, because the cluster is on screen while moving.
The cluster reuses the public `SmoothNumber` and `ValueText`, plus `limitLine` and the snap
constants.

## 3. Per-app opt-in

- `AppEntry.focus` (default `false`) is the app's own default. New apps just set `focus: true` in
  their `AppEntry`.
- **On:** Media, Map, Charging, Battery, Trips, Controller, Settings, Tides, Weather and Sound.
  Sound's wide EQ layout starts at 800 px.
- **Off:** Home (never), Lighting, Apps.
- `AppRegistry.wantsFocus(id)` returns the owner's choice if there is one, else the app's default.
- `setFocus(id, on)` stores only a choice that differs from the default, as a `focus` field per
  row in `registry.v1`. Older stored rows simply lack the field.
- Owner setting: in Apps › Edit, each app row has a full-width toggle (`apps.<id>.focus`). It is
  lit in the accent colour when the app is full width.

## 4. Driving safety

- While moving, the speed is always on screen, at 112 px in the cluster or 132 px on the stage.
  The tests check this on every enabled app, day and night.
- The existing moving rules are unchanged: every app stays available while moving
  (owner decision 2026-10-17), and the status bar's wordmark and dev marker fade while moving.
- No pane had a `pane.hidden` placeholder before this change, and none has one now.

## 5. Panes at the new width

- `kWidePane = 800` (in `shell/pane.dart`) is the threshold for wide layouts. A pane gets about
  960 px focused and about 512 px beside the stage.
- **Trips › Now:** the figure table sits in a 500 px column on the left, with the live trip chart
  beside it. The table has the same rows and the same keys as before. The range-basis line now
  says "Range: SOC × …", because the range is on the stage or in the cluster.
- **Charging › Now:** the stage bar runs full width. The four hero figures (amps, volts, Ah in,
  to full) stack in a 200 px column beside the live chart. The Start/Stop row is unchanged.
- **Map:** it just gets bigger.
- **Media and every Settings page:** `PaneMaxWidth` centres them at a maximum of 820 px, so rows
  do not stretch across the screen.
- **History lists, details, Trends, Battery and Controller:** they already lay out well at
  960 px.
- **Apps grid:** it has a column per 150 px, so 4 columns at 608 px, and every tile fits without
  scrolling.
- Below 800 px, every pane lays out exactly as before. An app with focus turned off by the owner
  still gets the old layout.
