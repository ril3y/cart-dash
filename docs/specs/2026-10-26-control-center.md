# Control Center: Cart Dash's own pull-down (quick controls + notifications)

**Status:** BUILT, 2026-10-26 (slices 1–4; code in `apps/cart_dash/lib/src/control/`). See
"As built" at the end for what differs from the design below.

**Owner:** "do we have our OWN slide-down menus like normal launchers? I think we should ultrathink what
this would look like."

## Why it's needed

- Today there is none. A swipe from the very top edge can still reveal the vendor status bar and
  Android's notification shade. Cart Dash runs immersive-sticky, and the unit's statusbar disable
  flags are `0x0` (verified 2026-10-26).
  - That shade is foreign, phone-styled and full of Android noise.
- Things worth a quick reach have no home. Each sits on a different page today:
  - volume and brightness;
  - Wi-Fi network;
  - phone;
  - theme;
  - dim now;
  - "what happened while I was in the store".

## Gesture and safety

- **Open:** pull down anywhere on Cart Dash's top bar.
  - The drag starts inside our 56 px bar, below the system edge zone, so it is ours, not Android's.
  - A short pull with a fling also opens it.
  - Close: push up, tap outside, or Home.
- **Android's shade is replaced, not shared.** If the system shade opens anyway (an edge swipe),
  Cart Dash collapses it at once.
  - Cart Dash notices the focus loss while resumed, then calls `StatusBarManager.collapsePanels()`.
  - That needs `EXPAND_STATUS_BAR`, a normal-level permission.
  - Root-shell alternatives are documented but not needed.
- **It never covers the always-on driving info.** The panel drops over the content side only. The stage
  or focus cluster (speed, gear, P, limit) stays visible on the info side, left or right per the
  driver-info-side setting.
- **While moving (BusModel.moving)**, the panel is "driving mode":
  - only volume, mute, brightness and the alerts list respond;
  - tiles that open pages or change settings are dimmed with a small "parked only" note;
  - nothing scrolls;
  - touch targets are ≥ 64 px.
  - If it was open when the cart starts moving, it stays as it is and switches to driving mode;
    it doesn't slam shut mid-touch.

## Layout (1280×720, info side = right, content side 640–1008 px)

```
┌────────────────────────────── top bar ──────────────────────────────┐
│ ┌──────── Control Center (slides down over the content side) ─────┐ │ stage /
│ │ 72°  Partly cloudy · Small Craft Advisory ›     9:41 · Tue Oct 27│ │ cluster
│ │                                                                  │ │ stays
│ │ [ Wi-Fi      ] [ Phone      ] [ Day/Night ] [ Theme    ] [ Dim  ] │ │ visible
│ │ [ Bluecrab   ] [ iPhone ✓   ] [ Auto      ] [ Island   ] [ now  ] │ │
│ │ [ Sound      ] [ Mute       ] [ Charger   ] [ GPS      ] [ ⚙    ] │ │
│ │ [ Outdoor    ] [            ] [ Balancing ] [ ±4 m     ] [ All  ] │ │
│ │                                                                  │ │
│ │ ☀ ───────────●──────────  brightness                            │ │
│ │ 🔊 ──────────●───────────  volume (0–32, the head unit's)       │ │
│ │                                                                  │ │
│ │ NOTIFICATIONS                                         Clear all  │ │
│ │ ⚠ Small Craft Advisory · until Wed 8 PM          (sticky) ›      │ │
│ │ ⚡ Charge complete · 26.3 Ah in · 2 h 44 m          9:12 ›        │ │
│ │ 🛺 Trip saved · 3.4 mi · 139 Wh/mi                  8:55 ›        │ │
│ │ 📱 iPhone connected                                 8:40          │ │
│ └──────────────────────────── ═══ (grab handle) ═══ ──────────────┘ │
└─────────────────────────────────────────────────────────────────────┘
```

### Top row: glance

- Weather now, plus the active alert headline (tap → Weather).
- Date and time (tap → Time & date).

### Quick tiles

Each tile shows its state, does one thing on tap, and opens its page on long-press.

| Tile | Tap | Long-press |
|---|---|---|
| Wi-Fi | — (shows network) | Settings › Wi-Fi |
| Phone | — (shows phone / Add phone) | Settings › Bluetooth |
| Day/Night | cycle Auto → Day → Night | Settings › Display |
| Theme | cycle Classic ↔ Island | Settings › Display |
| Dim now | start the screen saver | Display › Dim |
| Sound | cycle presets | Sound app |
| Mute | mute / unmute (the head unit's) | Sound app |
| Charger | — (shows stage) | Charging |
| GPS | — (shows fix ±m) | Map |
| Settings | open Settings | — |

### Sliders

- **Brightness:** the existing ScreenChannel backlight.
- **Volume:** the existing HeadUnitVolume.

### Notifications

See the next section.

## Notifications: Cart Dash's own

**A small `NoticeCenter`** (ChangeNotifier, persisted ring of ~100). Each `CartNotice` has:
- `id`, `kind`;
- `severity` (info / attention / safety);
- `title`, `body`, `at`;
- `route` (where tapping goes);
- `sticky` (can't be dismissed while active);
- a `dedupeKey`.

Producers already exist and only need to post:

| Producer | Notices |
|---|---|
| Weather | alerts (safety, sticky while active), "Updated alerts unavailable" |
| Faults | controller fault/alarm set and cleared (expected alarms stay quiet) |
| Charging | started, complete (Ah, time), interrupted / link lost, charger released |
| Trips | trip saved (distance, Wh/mi) |
| Media | phone connected / disconnected |
| Wi-Fi | switched to hotspot / back home |
| Tides | king/spring tide tomorrow (optional), sync failed |
| Sky | supermoon tonight (fun, optional) |

**Rules:**
- **Badge:** a small dot on the top bar when there are unseen notices; safety ones are red.
- **Interruptions:** only *safety* notices interrupt. The weather alert banner and takeover rules
  already exist. Everything else just waits in the panel.
- **Dismissing:** swipe to dismiss; "Clear all" keeps sticky safety notices.
- Phone notifications (SMS etc.) are out of scope. The external Bluetooth module would need
  MAP support; research later.

## Head-unit layering

- **Wi-Fi, Bluetooth, brightness, volume and mute** go through the HeadUnit capabilities (QF vs
  generic Android). A capability the unit lacks shows no tile.
- **Collapsing Android's shade** is Android-generic.

## Build slices

1. NoticeCenter, producers, and the top-bar badge.
2. The panel: gesture, tiles, sliders, driving mode, info-side aware.
3. Collapsing Android's shade.
4. Tests, including "every tile routes" (the same rule as the top-bar icons) and "never covers the
   driving info".

Build after the info-side and top-bar rework lands, since both touch `status_bar.dart` and the shell.

## As built (2026-10-26)

- **Code:** `lib/src/control/`: `notice_center.dart` (CartNotice, NoticeCenter, a ring of 100
  saved under `notices.v1`), `notice_producers.dart`, `notice_route.dart` (`app:<id>`,
  `settings[:<page>]`, `weather:<alert id>`), `control_center.dart` (state, the pull on the top
  bar, the layer), `control_panel.dart`, `control_tiles.dart`, `notice_dot.dart`,
  `panel_brightness.dart`, `shade_guard.dart`; Android `ShadeChannel.kt`.
- **Hooks into shared files:** `shell_scaffold.dart` (ControlCenterHost around the column,
  ControlCenterPull around the StatusBar), `status_bar.dart` (the NoticeDot before the clock),
  `dash_controller.dart` (the `notices` field and the producers, attached again after a source
  switch), `main.dart` (loads the ring), `idle_dim.dart` (`saverNow()` for Dim now),
  `MainActivity.kt` (onWindowFocusChanged), `ScreenChannel.kt` (`level` / `set`), the manifest
  (EXPAND_STATUS_BAR).
- **Info side:** the layer takes `infoWidth` and `infoOnRight`; today the shell passes the stage
  (544) or the cluster (176) on the left. The driver-info-side setting only needs to pass
  `infoOnRight`.
- **Differences from the design:**
  - A tile marked "—" for tap (Wi-Fi, Phone, Charger, GPS) opens its page on tap as well.
  - The badge dot takes no width (it sits in the gap before the clock, so nothing in the bar
    shifts) and is not a tap target; the whole bar opens the panel with a pull.
  - Faults and alarms are *attention* (sticky while active); weather watches, warnings and
    advisories are *safety* (sticky while active). Weather statements are not posted.
  - Brightness is this window's backlight (ScreenChannel `set`), saved in `control.brightness`
    and applied again at start; the idle dimmer never goes above it and wakes back to it.
  - Sticky notices are listed first in the panel.
  - Tides and Sky notices (optional) are not built.

