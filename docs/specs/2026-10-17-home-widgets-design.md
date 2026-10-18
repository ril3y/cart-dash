# Home widgets: design (2026-10-17)

Owner feedback on the M0 Home: the tiles are mostly launch buttons ("Battery"
with an icon says nothing). Widgets are supposed to **show data**; Map is the
model, because it shows a live mini map *and* opens the Map app. The owner also
wants to **choose which widgets are on Home**, and every app added later should
be able to offer widgets the owner can add.

## Surfaces

| Surface | What it is | Where |
|---|---|---|
| **App** | A full view in the content pane | Rail, Apps drawer, or tapping its widget |
| **Widget** | A live glance owned by an app, placed by the owner | Home |
| **Status item** | A small icon in the status bar | Status bar (unchanged) |
| **Toast** | A transient notice | Overlay (later; not in this spec) |

One app can own zero, one or several widgets. Lighting is the only built-in
app left with none (see the table below).

## Rules for a widget

1. **It shows live data.** A widget that is only an icon and a label is not
   allowed. If an app has nothing worth a glance, it gets no widget and stays
   in the Apps drawer and the rail.
2. **Tapping it opens its app** in the pane, with the car stage still showing.
3. **It does not repeat the stage.** The arch already shows SOC, range,
   speed, kW, gear and ODO, so no widget shows those.
4. **Missing data shows "—"**, never a made-up number. A stale value is drawn
   dimmed, the same way the panes do it now.
5. **Controls are allowed only when they are harmless and instant** (media
   transport). Anything that acts on the physical world (the garage door,
   later) needs the hold-to-confirm button on the widget itself.
6. **A widget appears on Home at most once.**

## Sizes

- **small**: one cell (half a row). One main figure and a line or two.
- **wide**: a whole row. Room for a few figures, a sparkline or a bar.

Each widget lists the sizes it supports and its default. Home stays two
columns by three rows per page, with extra pages and dots, as today. There is
no 2x2 size until a widget needs one.

## Model

`HomeTile` is replaced by `WidgetSpec` on `AppEntry`:

```dart
enum WidgetSize { small, wide }

class WidgetSpec {
  final String id;                 // 'builtin.trip.summary': stable, persisted
  final String title;              // shown in the picker
  final Set<WidgetSize> sizes;
  final WidgetSize defaultSize;
  final Widget Function(BuildContext, WidgetSize) builder;
}

// AppEntry gains:  final List<WidgetSpec> widgets;  (default const [])
```

A new app (built-in or a mini app later) offers widgets by filling in
`widgets`. Nothing else in the shell changes to add one.

### Home layout

`HomeLayout` (ChangeNotifier, `shared_preferences` key `home.v1`) is the
owner's ordered list of placements: `[{widget: id, size: small|wide}, …]`.
It is separate from the app order in `registry.v1`: the Apps drawer order and
the Home order are now independent.

- **First run, or no `home.v1` yet:** the default layout (below).
- **App disabled** in Apps › Edit: its widgets drop off Home and out of the
  picker, but their placements are kept and come back when it is re-enabled.
- **Unknown widget ids** in storage (an app that was removed) are kept but not
  shown, the same as `registry.v1` does for apps.
- **A size the widget no longer supports** falls back to its default size.
- **A new app's widgets are not placed automatically.** They appear in the
  picker marked **New** until the owner opens the picker once.

### Default layout (matches today's first page)

Media (wide) · Map (small) · Charging (small) · Battery (small) · Trip (small).

## Configuring Home

- **Enter edit mode:** long-press any widget, or Settings › Home › Edit widgets.
- **In edit mode** each widget shows a remove button (×) and, if it has more
  than one size, a size toggle. Drag a widget to reorder it. Widgets do not
  open their apps in edit mode. An **Add widget** tile sits at the end.
- **Add widget** opens a picker of every enabled app's widgets that are not on
  Home, grouped by app, each drawn live at its default size. Tap one to add it
  at the end.
- **Done** (top of the pane) leaves edit mode. Every change saves immediately.
- Home with no widgets shows one centred **Add widget** tile.
- Touch targets stay at least 64 px, including the × and size toggle.

## Built-in widgets

Keys are `vehicle_bus` keys. The figures are what the widget shows, and are
never the stage's figures.

| Widget | Sizes (default) | small | wide adds |
|---|---|---|---|
| `builtin.media.nowplaying` | small, wide (wide) | Title, artist, play/pause | Art, prev/next, progress (today's card) |
| `builtin.map.mini` | small, wide (small) | Live mini map, heading arrow; "No GPS fix" when `gps.fix` is false | A wider map with the trail |
| `builtin.battery.health` | small, wide (small) | Health grade and charge count (`batteryHealth`); "—" without history | `pack.voltage`, `pack.current` (with `packSign`), days since last watering |
| `builtin.charging.status` | small, wide (small) | Unplugged: "Not plugged in" + when the "since charge" trip started. Charging: `charger.stage` + `charger.amps` | `charger.volts`, `charger.amp_hours` this charge, `charger.battery_temp_c` |
| `builtin.trip.summary` | small, wide (small) | This drive's miles + Wh/mi | Regen share, plus a draw-vs-regen bar for this drive |

Time to full is **not** in the charging widget, because the arch shows it
while charging.

**Lighting has no widget.** The stage already shows the lamp icon when the
lights are on, and the only control is the Mac simulator switch. Lighting
stays in the Apps drawer. If the head unit later gets real lighting control,
Lighting can offer a widget then.

## Out of scope

- Toasts and the notification service (separate spec; Mesh needs it).
- Garage and Mesh widgets themselves (they plug into this model afterwards).
- Mini-app loading at runtime: "a new app" here means one added to the
  registry in code.
- Widget settings (e.g. choosing which trip figure a widget shows), more than
  one copy of a widget, and a 2x2 size.

## Testing

- `HomeLayout` unit tests: default on first run, persist and reload, an
  unknown id is kept but hidden, a disabled app's widgets are hidden and come
  back on re-enable, a size fallback, the New badge clears.
- Widget tests: long-press enters edit mode; remove, resize, reorder and add
  through the picker; the picker lists only enabled apps and not what is
  already placed; tapping a widget opens its app, but not in edit mode; an
  empty Home shows Add widget.
- Goldens: each built-in widget at each size, day and night, with live
  values and with missing data ("—"). The Home default golden stays the same
  layout as today but with the new widget content.
- The existing rule still holds: no app or widget is hidden or reduced while
  moving.
