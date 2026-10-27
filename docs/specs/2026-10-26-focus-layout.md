# Focus layout: data-rich apps go full width

**Status:** BUILT, 2026-10-26 (branch off `feature/live-data`). Not installed on the unit.

Owner's words: *"the trips page looks a bit busy with numbers which is fine but it's such a small
screen that the full ui for the cart needs to go. If you click on trips it should hide the rest of
the app; in fact most should do this?"*

## 1. Layout

The head unit is 1280×720. The status bar stays at 56 px.

    Home, Lighting, Apps          [ CarStage 640 | ContentPane 544 | Rail 96 ]
    an app with focus             [ Cluster 176  | ContentPane 1008         | Rail 96 ]

- A focused pane is 1008 px wide, or about 960 px inside its padding (24 px each side). Beside
  the stage it is 544 px, or about 512 px inside its padding.
- Home never focuses. Its widgets sit beside the stage, and its golden is unchanged.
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

## 2. Compact cluster (`lib/src/shell/focus_cluster.dart`)

The cluster is a narrow **column** rather than a top strip, for three reasons:

- **Height is the scarce axis.** Panes get 664 px of height. Charts, lists and the hold-to-confirm
  rows all need it, and a strip would take 80–100 px of it. Width, by contrast, is the thing we
  just freed up.
- **It is where the eye already goes.** The stage, with the speed in its arch, was on the left.
  The speed stays on the left at a similar height, so the driver's glance does not move.
- **The speed can stay big.** A strip would cap the digits at about 60 px. The column takes them
  at 112 px.

From top to bottom, each fact appears once (the stage is gone):

| Fact | Shown how |
|---|---|
| Gear | Circled letter (`GearCircle`). |
| Parking brake | `ParkingBrakeIcon` in `fault` red, beside the gear. The stage's rule applies: only while `drive.park_brake` is on and fresh, and the input map has verified it (`ctrl.inputs_verified`). |
| Speed | 112 px (the `speed` style), parked or moving, so nothing jumps when the cart sets off. Faint 0 when unknown. |
| MPH | Under the speed. |
| Limit reason | Up to two lines at 24 px (warn colour for the warning ones), only while something limits. |
| SOC | 40 px. While the charger reports (fresh) that it is charging, it turns green with a bolt. |
| Range | `mi`, on the stage's rule: not while plugged in or charging, and only while the SOC is known and fresh. |

Every text in the cluster is at least 24 px, because the cluster is on screen while moving.
`car_stage.dart` is not touched; the cluster reuses the public `GearCircle`, `ParkingBrakeIcon`,
`SmoothNumber` and `ValueText`, plus `limitLine` and the snap constants.

## 3. Per-app opt-in

- `AppEntry.focus` (default `false`) is the app's own default. New apps just set `focus: true` in
  their `AppEntry`.
- **On:** Media, Map, Charging, Battery, Trips, Controller, Settings.
  - **TODO for the Weather and Tides agents:** set `focus: true` on your `AppEntry` when you merge
    onto this.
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
- Below 800 px, every pane lays out exactly as before. An app with focus turned off by the owner
  still gets the old layout.
