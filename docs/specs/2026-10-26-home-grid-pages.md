# Home: grid spans and owner-arranged pages (2026-10-26)

Owner feedback on the widget Home (docs/specs/2026-10-17-home-widgets-design.md):
"there is a max button but its only in the x direction not y; we should support
dragging the sizes of widgets. And we should support multiple widget pages like
in Apple CarPlay, swipe right and left."

## Grid

Each page is a **2 columns x 3 rows** grid, as before. Home is about 512 px
wide next to the car stage, so a cell is about 248 px wide and 165 to 190 px
tall (shorter in edit mode, under the edit bar). A third column
would make cells about 160 px wide, which cannot hold a 48 px figure with its
unit, and two 64 px edit controls would cover most of the tile. A fourth row
would make cells about 125 px tall, which is too short for a glance (label,
figure, two lines). 2 x 3 is the densest grid where every widget still reads
at a glance, and it keeps today's default page pixel-identical.

## Spans

`enum WidgetSize { small, wide }` is replaced by `GridSpan(cols, rows)`. A
`WidgetSpec` lists the `spans` it supports and a `defaultSpan`. Its builder
gets the span it is drawn at, so a bigger span can show more.

| Widget | Spans (default) | Bigger shows |
|---|---|---|
| `builtin.media.nowplaying` | 1x1, 2x1, 2x2 (2x1) | 2x1: art, transport, progress. 2x2: bigger art, two-line title, times, transport |
| `builtin.map.mini` | 1x1, 2x1, 1x2, 2x2, 1x3, 2x3 (1x1) | More map: it fills whatever shape it has |
| `builtin.charging.status` | 1x1, 2x1, 1x2 (1x1) | Volts, Ah this charge, battery temp: beside the figure at 2x1, under it at 1x2 |
| `builtin.battery.health` | 1x1, 2x1, 1x2 (1x1) | Pack V/A and the watering line (same rule) |
| `builtin.trip.summary` | 1x1, 2x1, 1x2 (1x1) | Regen share and the draw-vs-regen bar (same rule) |
| `builtin.controller.power` | 1x1, 2x1, 1x2 (1x1) | Pack resistance (same rule) |

The read-outs stop at two cells because they have one figure and up to three
detail lines. A 2x2 read-out would be mostly empty.

## Placement and packing

A placement is `{widget, page, col, row, cols, rows}`. It is stored in
`home.v2` and saved on every change.

- **Never overlap.** When a widget is moved, resized or added, it keeps the
  cells it asked for, clamped inside the grid. Each visible widget it lands
  on moves to the first free cell in reading order: on the same page first,
  then on the following pages, and on a new page after the last if nothing
  fits. Widgets it does not touch stay where they are.
- **Add** (picker) puts the widget on the page on screen, in its first free
  cell. If that page is full, the widget gets a new page right after it, and
  Home jumps there.
- **Pages** are only numbers on placements. A page with nothing on it is
  closed up after every change, so empty pages never persist. In edit mode an
  empty page always follows the last one. Dragging a widget onto it, or
  adding one while it is on screen, is how a page is added.
- **Hidden widgets.** A widget whose app is disabled, or whose id is unknown,
  is kept but takes no room. When its app comes back, it returns to its cells
  if they are free. If they are not, it goes to the next free cell. Widgets
  already on screen win.

## Edit mode

Only a long-press on a widget (or Settings › Home › Edit widgets) enters edit
mode, as before.

- **×** removes a widget.
- **Resize handle** (64 px, a disc with diagonal arrows). It sits on the
  corner facing the most room: bottom-right, or the left side when the widget
  touches the right edge, or the top when it touches the bottom row. × goes on
  the opposite corner. Dragging the handle grows or shrinks the widget away
  from the opposite corner. An accent outline snaps to the nearest span the
  widget offers, in both directions; it switches past half a cell. The new
  span applies on release. The handle claims the touch as soon as it is down,
  so a drag on it never turns the page or starts a move. A swipe anywhere else
  still turns the page and never resizes.
- **Move.** Press and hold (500 ms), then drag. The outline shows the cells
  the widget will land on. Holding the finger within 48 px of the pane's left
  or right edge for 600 ms turns the page (and again after another 600 ms).
  Dropping places the widget there and pushes others as above.
- **Add widget** in the edit bar, or the Add widget tile on the empty page,
  opens the picker for the page on screen. Backing out returns to that page.
- **Reduced motion** (`MediaQuery.disableAnimations`): page turns during a
  drag jump instead of sliding. The outline has no animation in either mode.

## Migration

`home.v1` (`[{widget, size: small|wide}]`) is read once when there is no
`home.v2`. It is repacked exactly as the old Home drew it: two to a row, a
wide one alone (closing a half-filled row), three rows a page. small becomes
1x1, wide becomes 2x1, and an unknown size becomes the widget's default. Hidden
entries follow the visible ones. The result is saved as `home.v2`, and
`home.v1` is left alone so an older build still finds it. The `seen` set (New
badges) carries over.

## Tests

- `test/home_layout_test.dart`: spans, add, resize, move, push to the next
  free cell or page, page compaction, hidden widgets, persistence round-trip,
  span fallback, v1 migration.
- `test/home_widgets_test.dart`: handle snapping (stays under half a cell,
  snaps past it), resizing in x and y, spans limited to the ones offered,
  a swipe that never resizes, drag to move, dragging to the edge onto the new
  page, page removal, swipe paging and dots, Add on the new page, reduced
  motion, tall and large layouts without overflow.
- Goldens changed: `home_edit_day`, `home_edit_night` (handles and × moved,
  the dots for the empty page). New: `home_spans_day`. Every other Home and
  widget golden is unchanged.
