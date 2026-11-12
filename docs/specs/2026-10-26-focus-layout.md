# Focus layout: data-rich apps go full width

**Status:** BUILT, 2026-10-26 (branch off `feature/live-data`). Not installed on the unit.
Reworked the same day (section 6: driver info side, cluster rework, tappable top bar, top-bar
figure registry, themes). Later the same day the cluster column was replaced by a floating
driving HUD over the pane (section 7); sections 1–6 below are kept as history and marked where
section 7 supersedes them.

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
    an app with focus             [ ContentPane 1184 (HUD over its corner)  | Rail 96 ]

(Superseded by section 7: there is no cluster column any more. Before, a focused app was
`[ Cluster 202 | ContentPane 982 | Rail 96 ]`; the cluster was 176 px until the section 6
rework.)

- A focused pane is 982 px wide, or about 934 px inside its padding (24 px each side). Beside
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

## 2c. Compact cluster (removed; see section 7)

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
| Speed | 88 px, one fixed size (section 6.2). Faint 0 when unknown. |
| MPH | Under the speed. |
| Drive state | "R" (amber, filled) in reverse, or a red "P" on the parking brake; nothing otherwise. |
| Limit reason | Up to two lines at 24 px (warn colour for the warning ones), only while something limits. |

The SOC and the range left the cluster in the section 6 rework.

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

- While moving, the speed is always on screen: 68 px in the driving HUD (section 7) or 132 px on
  the stage (at least 64 px either way; it was 88 px in the old cluster). The tests check this on every enabled app, day and night, on both
  info sides.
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

## 6. Rework, 2026-10-26 (owner)

Owner's words: *"the whole UI needs to support an orientation for widgets in full screen and the
home screen, meaning left/right (top and bottom later). Right now everything informational like
speed and the cart stays on the left, but on our cart we want it on the right by default. The
full-screen apps are great but a bit too big: the 0 mph, I don't want it expanding when we start
moving, say double digits. The 100% battery is not needed, we have it in the top menu bar.
Perhaps 15% wider on the information displays, like always-on mph, park, reverse etc. On the home
screen we should show the cart and logo, all that, on the right (add this to settings). Also
where are my themes?"*

Later the same day: every top-bar icon must go somewhere on a tap, with sensible icons and no
visible labels or legend; the top-bar figures become something apps register; each theme shows
its day and its night.

### 6.1 Driver info side (`lib/src/info_side.dart`)

`InfoSide { left, right }`, Settings › Theme & display › "Driver info side: Left | Right" (with
a small live preview: the screen in miniature). The default comes from the cart profile,
`layout.infoSide` in `assets/cart/cart_profile.json` (`"right"` for this cart; unknown or missing
is left). Once the owner picks a side it is saved (`infoSide` in `settings.v1`) and wins over the
profile.

    left:   Home  [ CarStage 544 | Pane 640     | Rail 96 ]
            focus [ Cluster 202  | Pane 982     | Rail 96 ]
    right:  Home  [ Pane 640     | CarStage 544 | Rail 96 ]
            focus [ Pane 982     | Cluster 202  | Rail 96 ]

- **Rail:** stays at the far right on both sides. It is navigation, not driver info. Home,
  Settings and the volume keep one place under the hand whatever the side, and on the right the
  stage then sits beside the rail rather than splitting it from the pane.
- **Stage, mirrored:** the arch keeps its 28 px margin on the pane's side, and the kW column
  (116 px) moves to the arch's outer side, towards the rail. The power line sits just inside the
  arch's outer leg. The cart render is **not** mirrored: it is drawn and lit for one side, and the
  Island sun stays put.
- **Cluster:** its hairline faces the pane.
- **Pane padding:** beside a right-hand stage, 24 px at the screen edge and 8 px by the stage.
- **Transitions:** the incoming stage or cluster slides in from its own screen edge (from the left
  on the left, from the rail on the right). Reduced motion switches at once.
- **Status bar, right side:** the clock, the battery, Bluetooth, the app glyphs, the link icons
  and the alert slot lead at the left, followed by the figures. The wordmark is centred over the
  stage side ("the cart and logo all on the right"). The gear and the telltales close the bar at
  the right, on the info side above the rail, the gear outermost. The left side is unchanged.
- **Control Center:** `ControlCenterHost(infoOnRight: …)`. On the right, its `infoWidth` includes
  the rail, so the panel covers only the pane, never the info.
- **Later:** top and bottom. Every place that arranges by side `switch`es on `InfoSide`
  exhaustively, so a new case is a compile error wherever a decision is needed.

### 6.2 Cluster (removed; see section 7)

| | Before | Now |
|---|---|---|
| Width | 176 | 202 (about +15 %) |
| Speed | 112 px, `FittedBox` (the "0" was larger than "25") | 88 px fixed, tabular, never fitted, in an 88 px box: "0", "25" and "100" share size, top and centre; "100" fits the 178 px inside |
| SOC, range | in the cluster | gone (the number sits beside the status-bar battery glyph while an app is full width; the range is on Trips' basis line) |
| Drive state | — | "R" in reverse (amber, filled circle, "Reverse") or "P" on the verified parking brake (red, "Park"), in a reserved 52 px slot so the speed never moves |
| Limit | 2 lines | 2 lines, "25 mph" kept together (no-break space) |

### 6.3 Stage readouts, about +15 %

The SOC and range on the arch go from 32 to 36 px (bolt ring 34 to 38; the arch's top gap from
290 to 316). The kW number goes from 28 to 32 px, still fitted to its column. The limit line
under MPH goes from 24 to 27 px; it still clears the roof by about 16 px. The speed (132 px), the
charge readout and the "Full in …" / "Equalizing" lines are unchanged.

### 6.4 Every top-bar item goes somewhere (`StatusTap`)

Each item is a target at least 48 px wide and the bar's full height. The tap hint names the
destination for screen readers. There are no visible labels, no tooltips and no legend.

| Item | Opens |
|---|---|
| Gear, parking brake, brake pedal | Controller (Live) |
| Headlights | Lighting |
| A pinned figure | its app (and section, e.g. kW → Controller › Power) |
| Charger link | Charging › Connection |
| Controller link | Controller › Info |
| Fault / alarm | Settings › Faults |
| Weather alert | Weather |
| An app's status glyph | that app |
| Bluetooth | Settings › Bluetooth |
| Battery glyph | Charging |
| Clock | Settings › Time & date |
| Wordmark | Settings › Theme & display |
| SIM / REPLAY marker | Settings › Data sources |

- **Link icons** are the app's own icon with a state badge, so they read as "charger" or
  "controller" at a glance:
  - the charger's pump with sync (connecting), pause (released), × (none) or a phone (another
    client);
  - the controller's board with sync, × (lost or none) or key-off.
- **Media's now-playing glyph** is now a music note. It used to be Sound's equaliser bars, which
  is what made it unclear.
- **Deep links:** `DashController.open(id, section:)` lands on a section; the pane is rebuilt if
  the app is already open.
- **Guard test** (`test/info_side_test.dart`): every visible icon, text or painted glyph in the
  bar must sit inside a tap target, every target must be at least 48 px, and every tap must leave
  the page, on both sides.
- **Unchanged:** the Control Center's `NoticeDot` is a zero-width badge and not a target, by
  design (pulling the bar opens the panel).

### 6.5 Top-bar figures are a registry (`lib/src/shell/top_bar_stats.dart`)

Apps declare `TopBarStat`s in `AppEntry.topBarStats`. Each stat has:

- an id, a picker label and an icon;
- either a text reading or a compact `build` that returns null while there is nothing to show;
- a route (default: its app, plus an optional section);
- step-aside rules: the panes and Home widgets that already show it, and `aside` for the shell's
  own facts.

`AppRegistry.topBarStats` and `topBarStat(id)` collect them from the enabled apps. Mini apps
register the same way.

| App | Figures (ids) |
|---|---|
| Battery | pack voltage, pack current (existing ids), SOC `pack.soc` |
| Controller | MCU / motor temperature, 12 V, key voltage (existing), power `drive.power_kw`, limit `ctrl.limit` (only while limiting) |
| Trips | this drive `trip.drive` (existing), range `trip.range` |
| Charging | `charger.status`: time to full, or the stage word, while plugged in |
| Weather | `weather.now` (condition art and temperature), `weather.alert` (while active) |
| Tides | `tide.now` (height, ↑ rising / ↓ falling), `tide.next` (next H / L and its time) |
| Map (sun and moon) | `sun.next` (countdown to sunset by day, sunrise by night), `moon.phase` (glyph and % lit) |

- **The stage's facts:** SOC, kW and range step aside while the stage shows them, and appear when
  an app goes full width. A pinned SOC replaces the number beside the battery glyph.
- **Drop-off:** a figure with nothing to show leaves the bar, with no empty target. The bar still
  holds at most three figures, and figures that don't fit drop whole from the end.
- **Migration:** the saved ids are unchanged. A saved id whose app is switched off is kept but not
  shown.
- **Picker:** Settings › Theme & display › Top bar lists "In the top bar" (ordered, ↑ to move)
  first, then every other figure grouped under its app's name and icon, each with a live
  preview.

### 6.6 Themes

- **Settings row:** "Display" is now "Theme & display" (palette icon). Its value reads
  "Island · Auto" (theme · day/night).
- **Page order:** the page opens on Theme. Each theme card shows both looks side by side,
  Day | Night, each in that palette and scene, with the look showing now in bold. Day and night
  sits directly under the cards, then Driver info side, Cart name, Top bar, Cart colour and Dim.
- **Previews:** the night half uses a moonlit sky (or the real one after dusk), and the day half
  a high sun (or the real one).
- **Coverage:** Classic and Island both have a full day and night palette and scene.

## 7. Driving HUD (replaces the cluster column)

Owner's words: *"the side menu when apps are full screen is super narrow and useless, also the P
is there, it's just awful. I think in all full-screen apps there should be a section on the right
(or left depending on the orientation) that has an overlay; this means apps should avoid this
area. Something like Teslas have, the overlay for the mph etc. always, blinkers and lights too but
we don't support this yet, so let's remove this little useless bar and do overlays for the
absolute data like speed for now."*

### 7.1 Layout

    left:   focus [ ContentPane 1184                          | Rail 96 ]
                    HUD 208×142 at (12, 12) of the body, over the pane
    right:  focus [ ContentPane 1184                          | Rail 96 ]
                    HUD 208×142 at 12 px from the rail and 12 px under the top bar

- The cluster column is gone (`focus_cluster.dart` deleted). A focused pane is 1184 px wide,
  about 1136 px inside its padding (24 px each side).
- The stage slot stays in the row at 0 px while focused, so the stage still eases in from its
  own edge on the way back to Home (280 ms; reduced motion at once).
- `DrivingHud` (`lib/src/shell/driving_hud.dart`) sits in a `Stack` over the pane row, above the
  pane and its weather banner, so nothing in the pane can cover the speed. It is the same on
  every focused app.

### 7.2 The card

    ┌────────────────────────────┐
    │ [turnL]     25     [turnR] │  speed 68 px, w800, tabular, never fitted
    │ [lights]   MPH     [gear]  │  gear slot: a filled amber "R" in reverse only
    ├────────────────────────────┤
    │        Limit 25 mph        │  only while something limits (24 px)
    └────────────────────────────┘

| | |
|---|---|
| Size | 208 × 112 (card), 208 × 142 with the limit row. The reserved rect is always 208 × 142, so apps never reflow when the limit row comes and goes. |
| Position | 12 px under the top bar, 12 px from the screen edge (left) or the rail (right) |
| Speed | 68 px, one fixed size and place for "0", "25" and "100"; a faint 0 when unknown or stale |
| MPH | 24 px unit style |
| R | 40 × 28 amber badge, "R" 24 px, only while the gear is a fresh R |
| Limit | one line, short wording (`hudLimitLine`): "Limit 25 mph", "Low battery", "Running hot", "Full power"; warn colour for battery and heat |
| Not here | the P (red, in the top bar) and the SOC (beside the top-bar battery) |
| Look | theme background at 78 % over a 14 px backdrop blur, a hairline border, radius 20, a soft shadow; reads over the Map and in day, night and Island |
| Motion | none: it is there on the first frame of every focused app, never fades or slides; the speed eases as it does on the stage |
| Taps | absorbed (nothing under it can be hit through it) |

Reserved slots (`HudSlot`): `turnLeft` and `turnRight` beside the speed (24 × 68), `lights`
(headlights / high beam) left of MPH (40 × 30), and `gear` right of MPH (the R by default).
`DrivingHud(slots: {HudSlot.turnLeft: (context) => ...})` fills one; an empty slot keeps its size,
so adding signals later moves nothing.

### 7.3 The safe area apps avoid

- `ContentPane` hands the HUD's rect to the app as `HudInsets` (an `InheritedWidget`):
  `HudInsets.of(context)` returns a `HudArea` with `rect` (in the pane's content coordinates),
  `screenRect`, `side`, `sideInset` (how far it reaches in from the side edge, plus an 8 px gap),
  `bottom`, `clearance` / `listPadding` (the `EdgeInsets` that keep a row clear). Beside the stage
  (Home, Display) it is `HudArea.none`.
- `HudClear(child)`: pads a full-width row clear of the HUD on the info side. `PaneHeader` uses it,
  so the trailing controls stop before the HUD on the right and the back chevron and title start
  after it on the left. `PaneMaxWidth` uses it too: Settings and its pages centre in the width
  beside the HUD's column, so no row passes under it, scrolled or not.
- `HudAvoid(mode: beside | below, child)`: measures where the child landed and, only if it meets
  the HUD, pads it beside (rows, lists that scroll under it) or below (a column of figures, a
  chart, map buttons). It shows the child only once measured, so nothing flashes under the HUD.
  Both reset `HudInsets` for what is inside, so nothing pads twice.
- Apps adjusted: Map (offline button and zoom / orientation column start below the HUD; the
  offline maps view), Charging (link row and headline; History list; Connection view), Trips
  (the status line; Now: whichever column the HUD is over starts below it; History and Trends
  lists; the trip detail), Controller (identity and tabs; the Input mapping and Recorder tools),
  Battery (grade row), Weather (the list; Settings list), Tides (the hero readout; the water runs
  under the HUD), Sound (status, note and presets), Media and every Settings page (via
  `PaneMaxWidth`).
- Guard test (`test/driving_hud_test.dart`): walks every focused app and its views (Trips
  Now / History / Trends / detail, Charging History / Connection, every Controller tab and both
  tools, the Map's offline maps, Tides stations, Weather settings, every Settings page) parked and
  moving, on both sides, day and night: no overflow, no tappable widget and no visible text glyphs
  inside the HUD's reserved rect (a surface that holds the whole rect, like the map, is not a
  control under it), and while moving the speed reads 25 at >= 64 px and the HUD is the first
  thing hit at its centre.

### 7.4 Control Center

`ControlCenterHost(keepOut: rect)` takes the HUD's rect (body coordinates). `controlCenterRegion`
stops the region short of it on its side, so neither the scrim nor the panel ever covers the
speed; the panel is still about 780 px wide. On Home the stage strip rule is unchanged.

### 7.5 Trips chart: zero-based speed

The live chart showed -2..2 mph at a standstill (a flat 0 line centred in its minimum span).
`PlotSignal` gained `zeroBased` and `magnitude`: speed is zero-based and plotted as its size
(reverse is negative on the bus), charger amps and pack amps are zero-based (they still go below 0
for regen). `TimeSeriesChart`'s scale also never shows negative ticks when no data is below zero
(Wh/mi in Trends, a flat volts line near 0). Volts keep hugging their data.



### HUD placement and power bar (2026-10-27)

- Owner: "the miles per hour lets move that a bit so its not right on the edge of the other artwork …
  a little line to represent output current, green to the right from the middle, then on regen red
  going to the left."
- The card sits inside the focused app's card, 10 px from its top and side edges
  (`DrivingHud.margin` 26 from the rail or screen edge, `DrivingHud.top` 18 below the top bar).
  Before, it straddled the app card's corner.
- `HudPowerBar` sits under MPH: a 160 × 6 px track with a centre tick.
  - Drawing fills green to the right, as a share of `limits.maxDrawKw` (10 kW).
  - Regen fills red to the left, as a share of `limits.maxRegenKw` (5 kW).
  - Source: `drive.power_kw` after the profile's sign, the same as the stage's kW.
  - Regen = power going back into the pack. While driving only motor braking does that, so no
    throttle check is needed.
  - Smoothed like the numbers; grey when stale.
  - When the common pack model lands (`2026-10-27-pack-data-model.md`), it reads `battery.*` instead.
- `DrivingHud.baseHeight` 112 → 126; apps keep clear of the taller reserved rect automatically.

