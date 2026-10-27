# Messages: chat with the mesh from the dash (design of record)

**Status:** BUILT in sim, 2026-10-27 (MA1-MA5 on `feature/messages-app`; see "As built" at the
end). Not yet on the head unit. It sits on top of the relay-box design
(`relay-box-and-mesh-integration.md`, "the relay spec"): the box is the cart's BM2 node, `MeshService`
drains it into a `MessageStore`, and `builtin.messages` is the only holder of `MeshMessagePort`.
Section 10 lists every place this spec amends the relay spec or the shell specs, with the reason.

**Revision 2026-10-27 (owner decisions, section 13).** No driving lockout of any kind: typing, quick
replies and message text work the same parked or moving, and banners and the widget always show the
text. The earlier moving-mode design (keyboard lock, unknown-speed rule, "I'm parked" hold, moving
quick-reply tiles with undo, text hidden while moving) and the auto-reply are removed.
**(verify)** marks things only the head unit or the bench can settle.

Owner's words: *"a chat like ui — look at the ui for the iphone app as inspiration"*, *"we want to
produce notifications on messages"*, *"we want a full screen app and widget available as well"*.

Alignment note: the relay build adopted the port and store shapes of section 8 (`MeshService`,
`MessageStore` / `MessageView`, `MeshMessagePort` in `cart_core`); the Messages app is built on them.

---

## 0. What we take from the BM2 phone app, and what we don't

The phone app (`battlemesh2/app/lib/ui`, design spec `battlemesh2/docs/app-design-spec.md`) is a good
chat. Its grammar carries over; its look does not (Cart Dash has its own palette and type, and a
1280×720 glance screen in a moving cart is not a phone).

| Borrowed | From | How it lands on the dash |
|---|---|---|
| Broadcast pinned first, then DMs by last activity | `conversations_screen.dart` `_rows` (D27, D29) | Same order; Broadcast is called **Everyone** |
| Row = title, time, 1-line preview, `you: ` prefix, unread badge that vanishes at 0 | `conversationPreview`, D26–D30 | Same; badge caps at `99+` |
| Time grammar: today `9:41`, ≤ 6 days `Tue`, older `Oct 18` | `format.dart` `bm2Time` (D15) | Same, in the dash's 12/24 h setting (`WallClock.use24h`) |
| Every bubble has a time; day dividers `TODAY` / `YESTERDAY` / `OCT 18` | `message_bubble.dart` footer (D37), `day_divider.dart` (D38) | Same |
| The alias never hides the node id | D16, `alias_store.dart` | Petname + 8-hex short id in rows; full 16-hex id in the thread header |
| Never render a name another node supplied | `features/favorites/FavoritesStore.h:15-26` | Names are the owner's petnames only |
| One word + one glyph per send state; a check is **earned** by a real receipt; a missing receipt is never "Failed" | `status_chip.dart:1-18`, `chat_screen.dart:12-17`, `protocol/receipts.dart:9-14` | Same rule (section 4.4). The phone spec's old "no ticks" law (D37) was itself amended on 2026-08-26/27 when receipts landed |
| Receipts only upgrade; late and early receipts both count | `session/receipt_tracker.dart:21-41`, `:53-55` | Same (early-receipt hold 30 s) |
| Key exchange shown as real stages + elapsed time, never a percentage; says so when stalled | `key_exchange_strip.dart`, `state/key_exchange_tracker.dart:1-12` | Same strip, cart-sized |
| Pending DMs flip FIFO on `Pending DM sent after key exchange` (the line carries no peer id) | `session/dm_send_tracker.dart:21-28` | Same, inside `MeshService` |
| Byte counter hidden until near the limit (kills the permanent `0/198`) | `chat_screen.dart` `kCounterShowAt` (A6, D44) | Shown from 90 bytes, warn from 105, cap 120 |
| Smart punctuation folded back to ASCII | `protocol/text_ascii.dart` | Ported with `bm2_client`; the relay spec's sanitizer runs after it |
| Empty states that teach ("first DM triggers the key exchange") | `chat_screen.dart` empty copy (D45) | Same idea, cart copy |
| Not ported | | Amber = broadcast / blue = DM (Cart Dash keeps amber for warnings, `cart_ui/lib/src/tokens.dart:6-7`; kind is carried by icon + words instead); GEO chips and location share (out of scope); the console tail; Node Health |

---

## 1. Where it lives

- `AppEntry(id: 'builtin.messages', label: 'Messages', icon: Icons.chat_bubble_outline_rounded,
  focus: true, rail: true, widgets: [builtin.messages.summary])` in `builtins.dart`.
- **Full width by default** (focus layout section 3): a chat needs a list beside the thread.
- **On the rail** once a relay box is bound (or `relay=sim`), with an unread badge (section 7.4).
  Before that it lives in Apps and shows the setup state (section 9).
- `MeshMessagePort` comes from `DashController`, which claims it once
  (`claimMeshMessages()`, relay spec 4.2) and hands it to the Messages pane, its Home widget and the
  shell's message banner. Never to a mini app, never through a scope.

---

## 2. Layouts

All mockups are 1280×720 at one character = 10 px and one line = 20 px, info side **right** (this
cart's default). With the info side left, everything mirrors: the conversation list moves to the
left under the HUD and the thread to the right. Rail labels are abbreviated.

### 2.1 Full width

```
┌──────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────┐
│ 9:41   82%   [chat 2]                                   CART DASH                                                        (N) │
└──────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────┘
                                                                             :                                        │
   < Maria  89E23971                                              [lock] DM  : Messages        ┌───────────────────┐  │ [Home]
     89E23971AB44CC01 . encrypted                                            :                 │         0         │  │
  --------------------------------- TODAY ---------------------------------- : This cart       │        MPH        │  │
    ┌────────────────────────────────────────┐                               : 4C1D..77A0      │  -------|-------  │  │
    │ Heading to the dock?                   │                               :                 │                   │  │ [Media]
    │                                   9:32 │                               : [ + New ]       │   driving HUD     │  │
    └────────────────────────────────────────┘                               :                 │                   │  │
                                  ┌────────────────────────────────────────┐ :                 └───────────────────┘  │
                                  │ On my way                              │ :┌────────────────────────────────────┐  │ >Msgs<
                                  │                   [vv] Delivered  9:33 │ :│ [@] Everyone                  9:40 │  │   (2)
                                  └────────────────────────────────────────┘ :│                                    │  │
    ┌────────────────────────────────────────┐                               :│    3E11A0C2: Ferry runs la..   (5) │  │
    │ Bring the cooler pls                   │                               :└────────────────────────────────────┘  │ [Apps]
    │                                   9:38 │                               :┌────────────────────────────────────┐  │
    └────────────────────────────────────────┘                               :│ [M] Maria  89E23971           9:38 │  │
    ┌────────────────────────────────────────┐                               :│                                    │  │
    │ and ice                                │                               :│    Bring the cooler pls        (2) │  │ [Setup]
    │                                   9:38 │                               :└────────────────────────────────────┘  │
    └────────────────────────────────────────┘                               :┌────────────────────────────────────┐  │
                                  ┌────────────────────────────────────────┐ :│ [G] Garage  0A7710FF           Tue │  │
                                  │ Will do                                │ :│                                    │  │
                                  │                         [v] Sent  9:39 │ :│    you: Door is shut               │  │
                                  └────────────────────────────────────────┘ :└────────────────────────────────────┘  │
                                                                             :┌────────────────────────────────────┐  │
    [ On my way ] [ Be there in 5 ] [ OK ] [ Yes ] [ edit ]                  :│ [?] 5B20C4D1                   Mon │  │
                                                                             :│                                    │  │
  ┌────────────────────────────────────────────────────────────┐ ┌─────────┐ :│    ok see you there                │  │
  │  Message Maria...                                          │ │  Send   │ :└────────────────────────────────────┘  │
  │                                                            │ │         │ :                                        │ [vol]
  └────────────────────────────────────────────────────────────┘ └─────────┘ :                                        │
                                                                             :                                        │
                                                                             :                                        │
```

- **Two columns inside the 1184 px pane:** thread 740 px (x 24–764), a dotted hairline, conversation
  list 380 px (x 780–1160).
- **The list sits on the HUD's side.** The HUD (208 × 142, section 7 of the focus-layout spec) covers
  the top of whichever column is on the info side. Putting the list there costs the list one row's
  height, and costs the thread nothing. Its header (title, this cart's id, **+ New**) sits in the
  162 px beside the HUD (`HudClear`); its rows start below it (`HudAvoid(mode: below)`).
- **List rows** are 100 px tall (380 wide): avatar letter or `@` / `?`, title, time; a 1-line preview;
  the unread badge. Five rows show before scrolling.
- **Thread column:** header (back chevron only in the beside-the-stage layout), bubbles, quick-reply
  chips, composer. The selected conversation's row is drawn `surfaceHigh`.
- **Opening the app** opens the conversation with the newest unread DM, else the last one viewed,
  else Everyone.

### 2.2 While moving

Nothing changes. The layout, the keyboard, the quick-reply chips and the message text are the same
parked or moving (owner, 2026-10-27). The driving HUD keeps the speed in view over the list column, as
on every full-width app.

### 2.3 Composing (the dash's own keyboard)

```
┌──────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────┐
│ 9:41   82%   [chat 2]                                   CART DASH                                                        (N) │
└──────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────┘
                                                                             :                                        │
   < Maria  89E23971                                              [lock] DM  : Messages        ┌───────────────────┐  │ [Home]
    ┌────────────────────────────────────────┐                               :                 │         0         │  │
    │ and ice                                │                               : This cart       │        MPH        │  │
    │                                   9:38 │                               : 4C1D..77A0      │  -------|-------  │  │
    └────────────────────────────────────────┘                               :                 │                   │  │ [Media]
                                                                             : [ + New ]       │   driving HUD     │  │
  ┌────────────────────────────────────────────────────────────┐ ┌─────────┐ :                 │                   │  │
  │  Got the cooler, grabbing ice at the                       │ │  Send   │ :                 └───────────────────┘  │
  │  marina store now, back by 4_                       96/120 │ │         │ :┌────────────────────────────────────┐  │ >Msgs<
  └────────────────────────────────────────────────────────────┘ └─────────┘ :│ [@] Everyone                  9:40 │  │   (2)
                                                                             :│                                    │  │
  ┌────────────────────────────────────────────────────────────────────────┐ :│    3E11A0C2: Ferry runs la..   (5) │  │
  │                                                                        │ :└────────────────────────────────────┘  │ [Apps]
  │   q      w      e      r      t      y      u      i      o      p     │ :┌────────────────────────────────────┐  │
  │                                                                        │ :│ [M] Maria  89E23971           9:38 │  │
  │                                                                        │ :│                                    │  │
  │                                                                        │ :│    Bring the cooler pls        (2) │  │ [Setup]
  │      a      s      d      f      g      h      j      k      l      '  │ :└────────────────────────────────────┘  │
  │                                                                        │ :┌────────────────────────────────────┐  │
  │                                                                        │ :│ [G] Garage  0A7710FF           Tue │  │
  │                                                                        │ :│                                    │  │
  │ shift    z      x      c      v      b      n      m      ,      .<x   │ :│    you: Door is shut               │  │
  │                                                                        │ :└────────────────────────────────────┘  │
  │                                                                        │ :┌────────────────────────────────────┐  │
  │                                                                        │ :│ [?] 5B20C4D1                   Mon │  │
  │ 123   ?   [            space            ]   !   send                   │ :│                                    │  │
  │                                                                        │ :│    ok see you there                │  │
  │                                                                        │ :└────────────────────────────────────┘  │
  │                                                                        │ :                                        │ [vol]
  └────────────────────────────────────────────────────────────────────────┘ :                                        │
                                                                             :                                        │
                                                                             :                                        │
```

- **A Cart Dash keyboard, not Android's** (owner decision 3). It sits under the thread column only, so
  the list, the HUD and the rail stay where they are. Keys are 70 px apart (≥ 64 px targets); rows
  80 px; layers `abc` / `123` / symbols; shift and caps; no autocorrect, no emoji, no smart quotes.
  It can only type printable ASCII, which is the mesh's whole alphabet (relay spec section 5), so
  nothing the owner types can turn into dots on the far end.
- While it is up the thread keeps its last bubbles visible above the field. Tapping the thread or the
  hide key closes it; the draft is kept.

### 2.4 Beside the stage (the owner turned full width off)

```
┌──────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────┐
│ 9:41   82%   [chat 2]                                   CART DASH                                                        (N) │
└──────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────┘
                                                                :                                                     │
   Messages                                          [ + New ]  :                                                     │ [Home]
   This cart  4C1D 9A02 51EE 77A0                               :                                                     │
                                                                :                                                     │
  ┌──────────────────────────────────────────────────────────┐  :                                                     │
  │ [@] Everyone                                        9:40 │  :                                                     │ [Media]
  │                                                          │  :                                                     │
  │    3E11A0C2: Ferry runs late today                   (5) │  :               CAR STAGE 544                         │
  └──────────────────────────────────────────────────────────┘  :                                                     │
  ┌──────────────────────────────────────────────────────────┐  :              (arch, speed, SOC,                     │ >Msgs<
  │ [M] Maria  89E23971                                 9:38 │  :               cart render)                          │   (2)
  │                                                          │  :                                                     │
  │    Bring the cooler pls                              (2) │  :                                                     │
  └──────────────────────────────────────────────────────────┘  :                                                     │ [Apps]
  ┌──────────────────────────────────────────────────────────┐  :                                                     │
  │ [G] Garage  0A7710FF                                 Tue │  :                                                     │
  │                                                          │  :                                                     │
  │    you: Door is shut                                     │  :                                                     │ [Setup]
  └──────────────────────────────────────────────────────────┘  :                                                     │
  ┌──────────────────────────────────────────────────────────┐  :                                                     │
  │ [?] 5B20C4D1                                         Mon │  :                                                     │
  │                                                          │  :                                                     │
  │    ok see you there                                      │  :                                                     │
  └──────────────────────────────────────────────────────────┘  :                                                     │
  ┌──────────────────────────────────────────────────────────┐  :                                                     │
  │ [T] Tom  77C0A1B2                                 Oct 20 │  :                                                     │
  │                                                          │  :                                                     │
  │    Thanks!                                               │  :                                                     │
  └──────────────────────────────────────────────────────────┘  :                                                     │
                                                                :                                                     │ [vol]
                                                                :                                                     │
                                                                :                                                     │
                                                                :                                                     │
```

- One column, 600 px: the list; tapping a row pushes the thread (with `PaneHeader` back chevron), as
  on the phone.
- The thread here shows quick-reply chips and a **Type** button. Typing opens the composer full width
  for as long as the keyboard is up (a 10-key row in 600 px would make keys under 64 px), and drops
  back beside the stage after Send or hide.

### 2.5 Home widget

```
┌──────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────┐
│ 9:41   82%   [chat 2]                                   CART DASH                                                        (N) │
└──────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────┘
                                                                :                                                     │
  ┌──────────────────────────────────────────────────────────┐  :                                                     │ >Home<
  │ MESSAGES                              2 new              │  :                                                     │
  │                                                          │  :                                                     │
  │ [M] Maria  89E23971                    9:38              │  :                                                     │
  │    Bring the cooler pls                                  │  :                                                     │ [Media]
  │                                                          │  :                                                     │
  │ [@] Everyone (5)  3E11A0C2: Ferry runs..                 │  :               CAR STAGE 544                         │
  │                                               [ > Hear ] │  :                                                     │
  └──────────────────────────────────────────────────────────┘  :              (arch, speed, SOC,                     │ [Msgs]
                                                                :               cart render)                          │   (2)
  ┌───────────────────────────┐  ┌───────────────────────────┐  :                                                     │
  │ MAP                       │  │ CHARGING                  │  :                                                     │
  │                           │  │                           │  :                                                     │ [Apps]
  │                           │  │                           │  :                                                     │
  │   (mini map)              │  │ Not plugged in            │  :                                                     │
  │                           │  │                           │  :                                                     │
  │                           │  │                           │  :                                                     │ [Setup]
  │                           │  │                           │  :                                                     │
  └───────────────────────────┘  └───────────────────────────┘  :                                                     │
                                                                :                                                     │
  ┌──────────────────────────────────────────────────────────┐  :                                                     │
  │ MEDIA                                                    │  :                                                     │
  │                                                          │  :                                                     │
  │                                                          │  :                                                     │
  │   (now playing)                                          │  :                                                     │
  │                                                          │  :                                                     │
  │                                                          │  :                                                     │
  │                                                          │  :                                                     │
  └──────────────────────────────────────────────────────────┘  :                                                     │ [vol]
                                                                :                                                     │
                              o  .                              :                                                     │
                                                                :                                                     │
```

`builtin.messages.summary`, spans 1x1, 2x1, 1x2, 2x2 (default **2x1**), per the grid spec
(`2026-10-26-home-grid-pages.md`). At scale, the 1x1 and the 1x2:

```
┌───────────────────────────┐   ┌───────────────────────────┐
│ MESSAGES                  │   │ MESSAGES      2 new       │
│                           │   │                           │
│ 2 new                     │   │ [M] Maria     9:38        │
│                           │   │    Bring the coo..        │
│ Maria  9:38               │   │                           │
│ 89E23971                  │   │ [@] Everyone  9:40        │
│ [@] (5)                   │   │    3E11A0C2: Fer..        │
└───────────────────────────┘   │                           │
                                │ [G] Garage     Tue        │
                                │    you: Door is s..       │
                                │                           │
                                │                           │
                                │                           │
                                │                           │
                                │                           │
                                │ [ > Hear latest ]         │
                                │                           │
                                └───────────────────────────┘
```

| Span | Shows |
|---|---|
| 1x1 | `MESSAGES`; unread DMs as the one figure ("2 new", or "No new"); the newest DM sender (petname + short id) and time; `[@] (5)` for unread broadcasts |
| 2x1 | Header with the count; the newest unread DM row (sender, time, 1 line of text); an Everyone row; **Hear** when there is an unread DM and speech works |
| 1x2, 2x2 | Up to 3 or 5 conversation rows with previews; **Hear latest** |

- **Text is always shown**, parked or moving (owner decision 12): one line per row.
- **Tap** opens Messages at the newest unread conversation. **Hear** speaks it (section 6.2), as an extra, not instead of the text.
- **No send controls** on the widget. Home-widget rule 5 allows only harmless, instant controls;
  a message is neither. Hear is both.
- Offline: counts and rows stay (they are the dash's history), drawn stale, with "Relay box offline".
  No box bound: "Set up the relay box in Settings › Devices" (this is a live fact, so rule 1 holds).

---

## 3. Conversations

**Two kinds, never ambiguous.**

| | Everyone (broadcast) | DM |
|---|---|---|
| Row | Pinned first; `@` megaphone avatar; title **Everyone** | Avatar = petname's first letter, or `?` with no petname; sorted by last activity |
| Thread header | megaphone + "Everyone" + "Every node in range can read this" | lock + petname + full 16-hex id + "encrypted" |
| Composer hint | "Message everyone (not encrypted)…" with the megaphone | "Message Maria…" with the lock |
| Receipts | None, ever (BM2 has no broadcast receipts) | Delivered / Read when the peer's node sends them |

**Naming** (one rule, everywhere):
- With a petname: **`Maria`** + `89E23971` (8-hex short id, tabular figures, `textDim`). The thread
  header shows the full id `89E23971AB44CC01`. The petname never appears alone (BM2 D16).
- Without one: the short id alone with `?` avatar, e.g. **`5B20C4D1`**, and an **Add name** action in
  the thread header.
- Petnames are the owner's, 1–19 printable ASCII characters (BM2's `FAVORITE_NAME_CAP` is 20 with the
  NUL, `FavoritesStore.h:50`). A **star** marks people whose broadcasts may banner (section 7.2).
- **Unknown broadcasters** are never named, never read aloud, never banner; in the Everyone thread
  their bubbles carry the short id and "(no name)".

**This cart's identity.** The list header shows "This cart" and the box's id grouped in fours. Tap
opens a sheet: full 16-hex id, key fingerprint, "On the mesh only while the key is on", and
how to add the cart on the phone's node (`fav add 4C1D9A0251EE77A0 Cart`). If the bound box changes
(a new identity), every thread gets a divider "New relay box: this cart is now 7E2A…"; history stays.

**New conversation** (**+ New**) opens a sheet with three sections:
1. **Named:** petnames, starred first.
2. **Heard recently:** nodes from `peers` (Session port, polled every 30 s; relay spec 4.2
   `mesh.peers`), with last-heard time; unnamed ones by short id.
3. **Enter an id:** a 16-key hex pad (0–9, A–F), 16 digits, validated.
Opening a DM with a node never heard is allowed; the first send starts the key exchange.

---

## 4. Thread and bubbles

### 4.1 Bubble

| | Inbound | Outbound |
|---|---|---|
| Side | left | right |
| Fill / border | `surface` / `line` | `accent` at 0.14 / `accent` at 0.45 |
| Corner | radius 20 (`CartMetrics.tileRadius`), 6 at the tail corner | same, mirrored |
| Width | up to 60 % of the thread column (about 440 px), at least 140 px | same |
| Body | `type.body` (21 px), plain text | same |
| Footer | time, `type.caption` (16 px) | state glyph + word, then time |

- **Long messages:** 120 bytes is at most about 4 lines at 440 px; never truncated, no "more".
  Unbroken runs (hex, URLs) break anywhere. No link detection, nothing acted on (relay spec 5,
  "Inbound text").
- **Sender labels in Everyone:** a caption line above the first bubble of each run from one sender
  (petname + short id, or short id + "(no name)"); a run ends after 5 minutes or another sender.
  The owner's own broadcasts say "You". DM threads carry no sender labels.
- **Timestamps:** every bubble. A time the dash had to estimate (section 8.3) reads `~9:12`.
- **Day dividers** between days: `TODAY`, `YESTERDAY`, `TUE OCT 21` (caption, letter-spaced, hairlines
  either side).
- **Gap divider** where the box dropped records the dash never saw (section 8.3): "Some messages may be
  missing here (the relay box keeps only its last 32)".
- **Long-press** a bubble: Copy is pointless on a dash, so the sheet offers only Hear and,
  for outbound Not sent / Unknown, Send again / Delete.

### 4.2 Key exchange

A DM to a node this box has no session with parks on the box while the two exchange certificates
(tens of seconds). The thread shows the phone app's strip, cart-sized, under the header:

- The real stage the box last logged ("Asking Maria's node for its key", "Key received",
  "Encrypted session ready", "Sent"), a 3-step bar, the elapsed time. No percentage.
- After 45 s without a stage change it says: "No answer yet. Maria's node may be out of range or
  asleep. Your message stays queued on the relay box." The strip clears itself after Sent; a failure
  stays until dismissed.
- Fed by `MeshService` from the box's log lines at `log info` (`key_exchange_tracker.dart:72-81`
  lists the shapes). Whether `ProvisionProfile`'s `log info` carries all of them is **(verify)**.

### 4.3 Retry and Unknown

- **Not sent** (red, `fault`): the whole bubble is the retry target (BM2 D41); one tap resends.
- **Unknown** (amber, `warn`): tap opens a sheet: "The relay box may already have sent this. Check
  with Maria before sending it again." **Send again** is hold-to-confirm; **Delete** removes it from
  the dash only.

### 4.4 Send states

| State | Word + glyph | Colour | Entered on | Leaves to |
|---|---|---|---|---|
| Sending | "Sending" + pulsing dot | `textDim` | the command is written to the box | Sent, Queued, Not sent, Unknown |
| Queued | "Queued" + pulsing dot | `textDim` | `dm send` acks pending (key exchange) | Sent (FIFO flip), Not sent |
| Sent | "Sent" + one check | `textDim` | the box acked the send. Our node transmitted; says nothing about the peer | Delivered, Read |
| Delivered | "Delivered" + two checks | `textDim` | `[EVT] DM.RECEIPT … kind=delivered` for that peer and seq | Read |
| Read | "Read" + two checks | `accent` | `… kind=read` | — |
| Unknown | "Unknown · check before resending" | `warn` | the link dropped after the write and before the ack (relay spec 6.5) | Sent again (owner) |
| Not sent | "Not sent · tap to retry" + error icon | `fault` | the box refused it, dropped a queued DM, or restarted while it was Queued (RAM-only queue) | Sending (retry) |

- **A missing receipt is never a state change.** Sent stays Sent forever; the phone app's
  `unconfirmed` is not ported (the dash's "Sent" already claims only what is known, and a second
  no-news word adds nothing the driver can act on).
- **Broadcasts end at Sent.** A send with `seq: 0` (receipts off on the box, or no room for the
  prefix) also ends at Sent and is never tracked (`protocol/receipts.dart` `kSeqNone`).
- Receipts only upgrade (Read is never demoted by a late Delivered), are accepted however late, and
  are held 30 s when they beat their own ack (`receipt_tracker.dart:29-38`).
- Long-press a state word for the honest long form, as the phone's tooltips do.

---

## 5. Composer

- **The dash's own keyboard** (section 2.3), available parked or moving (section 6.1).
- **Quick replies:** owner-editable chips, the row shows the first five plus **edit**. Defaults:
  "On my way", "Be there in 5", "Can't talk, driving", "OK", "Yes", "No", "Call me later",
  "Where are you?". Up to 12, each 1–60 printable ASCII bytes, in `settings.v1` as
  `messages.quickReplies`. A chip **fills the field** (the owner can add to it, then Send); there
  is no separate moving mode.
- **Counter:** hidden under 90 bytes; `96/120` in `textDim` from 90, `warn` from 105; at 120 the
  letter keys dim and stop typing. Send is disabled on an empty field.
- **ASCII:** the keyboard cannot produce anything else. Text from anywhere else (quick replies and
  petnames from the editor, an imported `fav` name) is folded by the ported `text_ascii.dart`, then the
  relay spec's sanitizer (printable 0x20–0x7E, ≤ 120 bytes) runs last, inside `ConsoleGuard`. If the
  sanitizer would change the text, the composer says "Plain letters only: é, ü can't be sent" and
  offers to replace them. It never drops characters silently.
- **Drafts** are kept per conversation in the store, survive restarts, and are never sent on their own.
- **Offline or yielded:** Send is disabled with "Relay box offline, not sent" (or "Another device has
  the relay box"); the draft stays. No outbox (relay spec Q11, closed 2026-10-27; owner decision 6).

---

## 6. Driving and Hear

### 6.1 No driving lockout (owner, 2026-10-27)

Owner: "dont lock this down at all this is not a thing." Messages behaves the same parked or moving:

- The keyboard, quick replies, new conversation, petnames and settings all work while moving.
- Message text shows everywhere it shows parked: the thread, the banner, the widget.
- Messages does not read `BusModel.moving`, has no unknown-speed rule and no "I'm parked" hold.
- No auto-reply.

This closes the relay spec's Q4 for Messages. Lighting's `lockWhileMoving` rules are a separate
matter and unchanged.

### 6.2 Hear (text to speech)

- **Hear** speaks one conversation's unread messages in order, at most five: "Maria says: Bring the
  cooler please." A node with no petname is "a node ending 5B20". Never automatic in v1.
- Unknown broadcasters are never read aloud. Hearing a message marks it read (section 8.4).
- Android `TextToSpeech` through a new `cart_platform` channel, ducking media while it speaks.
  Engine: the K706 ships Google TTS (`com.google.android.tts`, the only `TTS_SERVICE`; no default
  set, so Android falls back to it; checked 2026-10-27). Whether an offline English voice is
  installed is still **(verify)**; without a working voice, Hear is absent (never
  a dead button).

---

## 7. Notifications

### 7.1 Pipeline

`MeshService` (cart_core) stores each drained record, then emits a `MeshInbound` event (conversation,
sender id, petname, starred, kind, message id; no body) on the port. In the app, a `MessageAlerts`
notifier (`lib/src/control/message_alerts.dart`) applies the policy below and drives the banner
layer, the chime, the screen wake and one Control Center notice per conversation.

### 7.2 Policy

| Message | Banner | Chime | Wakes the screen | Control Center |
|---|---|---|---|---|
| DM (named or not) | yes | yes | yes (setting "Wake for messages", on) | "Maria · 2 new messages" |
| Broadcast from a starred petname | yes, silent | no | no | "Everyone · 5 new" |
| Any other broadcast | no (badge only) | no | no | "Everyone · 5 new" |
| Message in the conversation already on screen, screen awake | no | no | — | — (it is read, 8.4) |

- **Rate limits:** at most one new banner every 5 s (relay spec 8). Inside that window a showing
  banner updates in place ("Maria · 3 new", or "2 people · 4 new" which opens the list). Chime at
  most once per 10 s, and once per minute per conversation.
- **Quiet:** Messages › Settings › Chime: DMs (default) or Off. No separate night mode: the chime is
  the same day and night, at a fixed fraction of the current media volume with a floor **(verify** how
  the QF001 routes a notification stream, `head-unit-audio-eq.md`**)**.
- **Lifetime:** 10 s; a touch on the banner pauses it. Dismiss: × or swipe up.
  **Dismissing or timing out is not reading**; the message stays unread, its notice stays.

### 7.3 Banner

Over Home:

```
┌──────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────┐
│ 9:41   82%   [chat 2]                                   CART DASH                                                        (N) │
└──────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────┘
                                                                :                                                     │
  ┏━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━┓  :                                                     │ >Home<
  ┃ [M]  Maria  89E23971  .  DM                9:41          ┃  :                                                     │
  ┃                                                          ┃  :                                                     │
  ┃ Bring the cooler pls                                     ┃  :                                                     │
  ┃                                                          ┃  :                                                     │ [Media]
  ┃ [ Reply ]   [ > Hear ]                       [ x ]       ┃  :                                                     │
  ┗━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━┛  :               CAR STAGE 544                         │
                                                                :                                                     │
  ┌──────────────────────────────────────────────────────────┐  :              (arch, speed, SOC,                     │ [Msgs]
  │ (Home widgets continue under it)                         │  :               cart render)                          │   (3)
  │                                                          │  :                                                     │
  │                                                          │  :                                                     │
  │                                                          │  :                                                     │ [Apps]
  │                                                          │  :                                                     │
  │                                                          │  :                                                     │
  │                                                          │  :                                                     │
  └──────────────────────────────────────────────────────────┘  :                                                     │ [Setup]
                                                                :                                                     │
                                                                :                                                     │
                                                                :                                                     │
                                                                :                                                     │
                                                                :                                                     │
                                                                :                                                     │
                                                                :                                                     │
                                                                :                                                     │
                                                                :                                                     │
                                                                :                                                     │
                                                                :                                                     │
                                                                :                                                     │ [vol]
                                                                :                                                     │
                                                                :                                                     │
                                                                :                                                     │
```

Over a full-width app (here the Map, while moving: the same banner):

```
┌──────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────┐
│ 9:41   82%   [chat 2]                                   CART DASH                                                        (N) │
└──────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────┘
                                                                                                                      │
  ┏━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━┓  ┌───────────────────┐  │ [Home]
  ┃ [M]  Maria  89E23971  .  DM                                       9:41                  ┃  │         12        │  │
  ┃                                                                                         ┃  │        MPH        │  │
  ┃ Bring the cooler pls                                                                    ┃  │  -------|-------  │  │
  ┃                                                                                         ┃  │                   │  │ [Media]
  ┃ [ Reply ]   [ > Hear ]                                        [ x ]                     ┃  │   driving HUD     │  │
  ┗━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━┛  │                   │  │
                                                                                               └───────────────────┘  │
                                                                                                                      │ [Msgs]
                                                                                                                      │   (3)
                                                                                                                      │
                                                                                                                      │
                                                                                                                      │ [Apps]
                                                                                                                      │
                                                                                                                      │
                                                                                                                      │
                              (focused app under it: the Map)                                                         │ [Setup]
                                                                                                                      │
                                                                                                                      │
                                                                                                                      │
                                                                                                                      │
                                                                                                                      │
                                                                                                                      │
                                                                                                                      │
                                                                                                                      │
                                                                                                                      │
                                                                                                                      │
                                                                                                                      │
                                                                                                                      │ [vol]
                                                                                                                      │
                                                                                                                      │
                                                                                                                      │
```

- **Where:** a `MessageBannerLayer` in `ShellScaffold`'s stack, over the content pane only, 20 px
  inside it. It never covers the stage (Home) or the driving HUD: on a focused pane it stops 20 px
  short of the HUD rect (`HudArea.sideInset`). Over the rail and the top bar: never.
- **Look:** `surfaceHigh`, a 2 px `accent` border, radius 20, the weather banner's shadow. 140 px tall;
  sender and text at least 24 px, the size the weather banner uses (`weather_alert_layer.dart:7-11`).
- **Content, always:** sender, time, two lines of the message text, **Reply** (opens the thread with
  the keyboard), **Hear**, ×. Text is never hidden, parked or moving (owner decision 12).
- **Order with other overlays:**
  - A weather warning (banner or takeover) always wins. A message banner never shows while one is up;
    afterwards one summary banner shows if the messages are still unread and under 2 minutes old.
  - Control Center open: no banner; the chime still plays and the notice appears in the open list.
  - Idle dim or saver: a DM wakes the screen first (`IdleDim.wake('message')`), then the banner shows.
  - Another APK in front (ZLink, the camera): Cart Dash cannot draw over it in v1 (main design 6.2,
    "later"). The chime plays if the engine is alive; the banner shows on return if still unread and
    under 2 minutes old.

### 7.4 Badges and the Control Center

- **Rail:** the Messages icon carries a pill with unread DMs (`99+` cap), or a dot when only
  broadcasts are unread. Needs a `badge` hook on `AppEntry` (section 10).
- **Status bar:** no extra glyph while Messages is on the rail (the rail is always visible). If the
  owner takes it off the rail, the app's status glyph (`AppEntry.status`) shows the count instead and
  taps through, per the top-bar rule (focus-layout 6.4). The relay box's own link glyph is unchanged.
- **Control Center:** one `CartNotice` per conversation, `kind: message`, severity `info`,
  `dedupeKey: msg:<conv>`, route `app:builtin.messages` with the conversation as the section. Title
  only; **no message text in `notices.v1`**. Removed when the conversation is read.
- **Widget:** section 2.5.

---

## 8. Data

### 8.1 Who holds what

```
 box inbox (RAM, 32 records)                  head unit
 [DM]/[BC] line ──▶ MeshService ── inbox since <cursor> ──▶ MessageStore (SQLite, messages.db)
                     │  ├─ sends, acks, DM.RECEIPT, key-exchange lines  ──▶ outbound rows, states
                     │  ├─ BusWriter: mesh.* (counts and a name only)
                     │  └─ MeshInbound events ──▶ MessageAlerts (banner, chime, wake, notice)
                     ▼
            MeshMessagePort ──▶ builtin.messages (pane, widget) and the banner, via DashController
```

- **`MessageStore`** (interface in `cart_core`, relay spec 4.2) is written only by `MeshService`.
  The UI gets a read-only `MessageView` from the port, so nothing can write around `MeshService` and
  leave the bus counts wrong.
- **Implementation:** `SqliteMessageStore` in `apps/cart_dash/lib/src/messages/`, on `package:sqlite3`
  like `cart_log` (`packages/cart_log/lib/src/sqlite_store.dart`: WAL, `synchronous=NORMAL`,
  `user_version` migrations). Its own file, `<support>/messages.db`, so "Clear message history" is a
  file delete and log retention stays independent.

### 8.2 Schema

| Table | Columns |
|---|---|
| `messages` | `id` PK, `conv` (`all` or `dm:<16hex>`), `dir` (in/out), `peer` (16-hex; null for own broadcasts), `body`, `at` (epoch ms), `at_approx`, `state`, `hint`, `seq` (from the `dm send` ack), `box` (bound box id), `epoch`, `rec` (box record id). Unique `(box, epoch, rec)` |
| `conversations` | `conv` PK, `last_at`, `last_read_at`, `draft`, `muted` |
| `petnames` | `node` PK, `name`, `starred`, `updated_at` |
| `sync` | `box` PK, `epoch`, `cursor`, `high_water` |

### 8.3 Drain, cursor, restarts, gaps

- **One source for inbound:** a live `[DM]`/`[BC]` line only triggers `inbox since <cursor>`
  (relay spec 6.5); rows are stored from the drain, so a line and its record are never stored twice.
- **Cursor** per bound box, moved to `highWater` after each drain, saved in `sync`.
- **Box restart or key-on** (the box reports `highWater < cursor`): `epoch` + 1, cursor 0.
  Any of our DMs still Queued go Not sent ("relay box restarted"). A wrong restart guess would re-drain
  old records under the new epoch, so records matching an earlier one (same peer, kind and body within
  2 minutes) are skipped, as the phone's `session/dedup_window.dart` does.
- **A detach alone is not a restart** (amended 2026-10-27, agreed with the relay build). `PortGone`
  does not start an epoch: native USB re-enumerates on a cable glitch while the box keeps its inbox and
  its record numbers, so a new epoch would re-drain records still on the box, and the 2-minute dedup
  would store any older than that twice. The box is USB-only, so there is no BLE disconnect either.
- **Gaps:** if a drain's first `rec` is past `cursor + 1`, the box evicted records the dash never saw
  (yielded or offline while the key was on). A gap row goes into Everyone and a line into the list
  header: "Up to N messages were missed at 9:12".
- **Time:** `at` is the head unit's clock at the drain, which is within about a second for a drain
  triggered by a live line. In a catch-up drain the dash spaces records by their `rxMs` differences
  (box uptime, exact within an epoch), anchored at the drain, and marks them `at_approx` (`~9:12`).
  Whether the record's `meshS` converts to wall time (and would be better) is **(verify)**.
- **The 32-record box inbox** is a buffer, not history (relay spec 2.2). The dash never reads its
  `unread` count for the UI.

### 8.4 Read state

- The dash is the source of truth: a conversation's unread = inbound rows with `at > last_read_at`
  (BM2 D93). Outbound never counts.
- **Read happens** when the conversation is on screen while the screen is awake and Cart Dash is in
  front, or when Hear speaks it. Not when a banner times out or is dismissed.
- **Box sync:** for each record read, `inbox read <rec>` (Messages port), only for records of the
  current epoch, never the bare `inbox read` (mark-all). A per-record read is what can trigger a READ
  receipt on the box (`battlemesh2/docs/dm-receipts-plan.md:701-711`), and only if read receipts are on.
- **Read receipts** are the box's setting, off by default in BM2. Messages › Settings shows the box's
  real value (unknown firmware says so, never a comfortable "off") and writes `dm receipts` only on the
  owner's tap (`state/receipt_settings.dart:9-17`). Owner decision 5.

### 8.5 The port

| `MeshMessagePort` member | Does |
|---|---|
| `link` | `ready`, `offline`, `yielded`, `unbound`, `wrong_box`, `misconfigured`, `off`, `sim` (from `relay.link`; no `pairing_lost`: the box is USB-only, 2026-10-27) |
| `self` | the bound box's node id and key fingerprint |
| `view` | the read-only `MessageView`: conversations, a thread page, unread counts, petnames, peers, a change stream |
| `inbound` | `MeshInbound` events (section 7.1) |
| `send(conv, text)` | sanitizes, writes `send` or `dm send`, returns the new row id; throws unless `ready` |
| `resend(id, {confirmed})` | Not sent rows; Unknown rows only with `confirmed: true` (the hold) |
| `markRead(conv, through)` | updates the store, the bus and the box (8.4) |
| `setPetname(id, name, starred)` | store, then mirror to the box with `fav add` / `fav del` while it holds 16 or fewer (`FAVORITES_CAPACITY`, `FavoritesStore.h:55`) |
| `peers()` | the last `peers` poll |
| `receiptPolicy()` / `setReadReceipts(on)` | section 8.4 |

### 8.6 What the bus and mini apps see

- Keys (relay spec 4.2, two clarified and one added, section 10): `mesh.link`, `mesh.unread` (unread
  DMs), `mesh.unread_broadcast` (new), `mesh.last_sender` (petname or short id of the newest DM
  sender; broadcasts never set it), `mesh.peers`.
- Mini apps get those keys through `mesh.summary.read` at 2 Hz and nothing else: no bodies, no
  thread ids, no port, no events, no send vocabulary (main design 5.4).

### 8.7 Retention

DMs kept 1 year, broadcasts 30 days, at most 20 000 rows (oldest broadcasts pruned first), pruned at
start-up. Messages › Settings › Clear history (hold to confirm). Owner decision 7.

---

## 9. States

| State (`link`) | List | Thread | Composer | Widget | Banner |
|---|---|---|---|---|---|
| First run, no box (`unbound`, relay off) | one card: "Messages need the relay box. Set it up in Settings › Devices." **Open Devices** | — | — | "Set up the relay box" | — |
| Bound, no messages yet | Everyone row, "Message everyone on the mesh" | "No messages yet. Messages to this cart arrive while the key is on." **+ New** | live | "No new" | — |
| `ready` | live | live | live | live | per 7.2 |
| `offline` | history, with a strip "Relay box offline. Messages can't be sent or received." | history | Send disabled, "Relay box offline, not sent", draft kept | stale + "Relay box offline" | none (nothing arrives) |
| `yielded` | strip "Another device has the relay box" | history | disabled, same copy | stale | none |
| `wrong_box` / misconfigured | strip "This isn't the cart's relay box", **Open Devices** | history | disabled | stale | none |
| Key exchange pending | row preview "you: …" with "Queued" | strip (4.2), bubble Queued | live | — | — |
| Empty DM thread | — | "No messages yet. The first message sets up encryption with this node, which can take a minute." | live | — | — |
| Empty Everyone | — | "No broadcasts yet. Anything sent here can be read by every node in range." | live | — | — |
| `sim` | as `ready`, fed by `FakeNode`; the shell's SIM marker shows | | | | |

---

## 10. Amendments to existing specs

| Spec | It says | This spec | Why |
|---|---|---|---|
| Relay spec 8 "Messages": keyboard only when parked; the moving definition (over 2 mph for 2 s, unknown speed = moving); while moving, sender + Tap to hear + 4 quick replies, text preview off; auto-reply | a driving lockout | **Superseded.** No lockout of any kind; text always shown; Hear is an extra action; no auto-reply (6.1) | Owner decisions 1, 2, 4, 11, 12 (2026-10-27) |
| Relay spec 12 Q4 (driving lockout) | open | **Closed 2026-10-27:** no lockout for Messages | Owner decision 1 |
| Relay spec 12 Q11 (outbox) | open | **Closed 2026-10-27:** no outbox; Send disabled offline, draft kept | Owner decision 6 |
| Relay spec 4.2 `mesh.*` keys | `mesh.unread` (int), `mesh.last_sender` | `mesh.unread` = unread DMs; new `mesh.unread_broadcast`; `last_sender` = DMs only | Badges and widgets must tell a DM from chatter; still no bodies on the bus |
| Relay spec 5, Messages allowlist | `fav add\|del` | add bare `fav` (read-only list) | Import of petnames already on the box at first bind |
| Relay spec 6.5 states | Queued → Sent → Delivered/Read; Unknown | adds transient Sending and Not sent (node-reported failures only) | A refused send, a dropped queued DM and a restart while queued are real failures with a reason; a missing receipt still never is |
| Relay spec 8, "Unknown broadcasters are collapsed into one row" | | Broadcasts are one conversation; unknown senders are never named, bannered or spoken; starred petnames' broadcasts may banner silently | Makes the rule concrete; uses BM2's own "announce more prominently" favourite flag idea (`FavoritesStore.h:58`, `FavoriteFlags`) |
| Control Center, "only safety notices interrupt" | | DMs are a second interrupting class (banner + chime), owned by `MessageAlerts`; their notices are `info` and carry no text | The owner asked for message notifications; weather still outranks them |
| Home widgets, "Toasts and the notification service (separate spec; Mesh needs it)" | | Defines the message banner only, not a general toast service | Keep the scope honest |
| Registry (`registry.dart`) | `AppEntry` has no badge | add `badge` (a listenable count or dot) for the rail | Rail unread badge |
| BM2 phone spec D37 "no ticks" | | earned checks, as the phone app itself does since 2026-08-26/27 | `status_chip.dart:1-18` |
| Relay spec 13, "Driving safety" row (messaging lockout) | lockout | Not for Messages (Lighting's headlight hold-to-off is unchanged) | Owner decision 1 |

---

## 11. Testing

**Unit (cart_core, pure Dart)**
- `MessageStore` contract tests, run against a fake in core and `SqliteMessageStore` (in-memory) in
  the app.
- Drain: cursor moves to `highWater`; restart → new epoch, cursor 0, Queued → Not sent; gap row on a
  `rec` jump; re-drain dedup; catch-up `at_approx` spacing.
- Send state machine, table-driven over every row of 4.4, including: receipt before ack (held 30 s),
  receipt after a restart of the head unit (seq persisted), `seq: 0`, Read then a late Delivered, FIFO
  flip with two DMs to two peers, link drop between write and ack → Unknown, and **no path from Sent
  to Not sent**.
- Read sync: `inbox read <rec>` per record, current epoch only, never bare `inbox read`.
- Bus: every `mesh.*` write is a count, an enum or a name (a scan asserts no body ever reaches the bus).
- Rate limiter; unread maths.

**Widget tests, driven by `FakeNode`** (`apps/cart_dash/test/messages_*_test.dart`)
- Inbound DM → list row, rail badge, banner, chime call (fake audio), notice, screen wake from dim.
- Inbound broadcast → badge only; starred → silent banner; unknown → never spoken.
- Open thread → `inbox read <rec>` on the wire; notice removed; badge cleared.
- Send to Delivered and Read; key-exchange lines drive the strip and stall copy; detach mid-send →
  Unknown and the hold to resend; `[BLE] client connected` → yielded copy, draft kept.
- Moving changes nothing: with the bus moving (and with speed unknown) the keyboard, chips and every
  text surface (thread, banner, widget) behave exactly as parked.
- Overlays: Control Center open suppresses the banner; a weather warning outranks it; the banner never
  intersects the HUD rect (Messages joins `driving_hud_test.dart`'s walk, both sides, day and night).

**Goldens, 1280×720, day and night** (`test/goldens/messages_*`)
- Full width (2.1), composing (2.3); beside the stage, list and thread (2.4).
- One thread holding every send state; Everyone with sender runs, an unknown sender, a gap divider and
  `~` times; key exchange running and stalled.
- Every row of section 9.
- New conversation sheet, this cart's identity sheet, quick-reply editor, Unknown sheet.
- Banners: over Home; over the Map with the HUD, info side left and right.
- Widget at 1x1, 2x1, 1x2, 2x2: with data, empty, offline.

---

## 12. Phasing

Fits after the relay plan's P0 (`bm2_client`, `FakeNode`) and inside its P1 ("Messages" is already in
P1's scope); hardware checks ride P1b and P4.

| Step | Work | Exit | Done |
|---|---|---|---|
| **MA0** | Agree the port and store shapes (8.5, 8.1) with the relay worktree; `FakeNode` scripts for inbox records, acks, receipts, key-exchange lines | Contract tests compile against both | ✅ relay build |
| **MA1** Read path | `SqliteMessageStore`, drain/cursor/epoch/gap, list and thread read-only, naming, states (9) | FakeNode inbound reaches list and thread; restart and gap tests; goldens of section 9 | ✅ `706f5f6`, `37ac57a` |
| **MA2** Send path | Composer, the dash keyboard, quick replies and editor, state machine, key-exchange strip, Unknown / Not sent | State-machine table green; moving-changes-nothing test | ✅ `37ac57a` |
| **MA3** Notifications | `MessageAlerts`, banner layer, chime and TTS channels, rail badge, notices, wake, rate limits | Overlay-order and HUD tests; banner goldens | ✅ `37ac57a` |
| **MA4** Home widget | `builtin.messages.summary` at four spans | Widget goldens | ✅ `37ac57a` |
| **MA5** Contacts | Petnames and stars, `fav` mirror and import, new conversation and peers, identity sheet | Sheet goldens; `fav` wire tests | ✅ `37ac57a` (`fav` wire: relay build) |
| **On hardware** (relay P1b, P4) | End-to-end with a handheld over USB and BLE; receipt timing; TTS engine and chime routing on the QF001; banner while driving | Messages both ways while driving; no missed record across 20 key cycles | 🧑 |

---

## 13. Owner decisions (2026-10-27)

All twelve were answered on 2026-10-27; this spec follows them.

1. **Driving lockout: none.** Typing is always allowed; no unknown-speed rule, no "I'm parked" hold,
   no keyboard lock while moving. Owner: "dont lock this down at all this is not a thing." Closes
   relay Q4 for Messages.
2. **Thread text while moving: shown**, with no moving-specific hiding anywhere. Owner: "not a thing,
   it would be too hard to do."
3. **Keyboard:** Cart Dash's own ASCII-only keyboard.
4. **Quick replies:** ordinary owner-editable chips only; no moving mode (no 120 px tiles, no undo).
5. **Read receipts from the cart:** off by default; the dash shows the box's value and writes it only
   on the owner's tap.
6. **Outbox:** none. Send is disabled while offline and the draft is kept. Closes relay Q11.
7. **Retention:** DMs 1 year, broadcasts 30 days, 20 000 rows at most.
8. **Petnames:** the dash holds the master list, syncs up to 16 to the box's `fav` table, and imports
   the box's list on first bind.
9. **Starred broadcasters:** silent banner; other broadcasts badge only.
10. **Rail:** Messages on the rail, with its badge, once a relay box is bound.
11. **Auto-reply:** not built.
12. **Text in banners and the widget:** always shown, parked or moving. Owner: "do not hide." Hear
    stays as an extra action, never a replacement for the text.

---

## As built (2026-10-27)

Commits on `feature/messages-app`: `706f5f6` (store), `0ad8627` (core seam), `37ac57a` (app),
`0367ca1` (tests and goldens).

- **Code:** `apps/cart_dash/lib/src/messages/`: `sqlite_message_store.dart` (§8.2, §8.7),
  `messages_app.dart` (pane, list, thread, composer), `message_views.dart` (new conversation,
  identity, naming, quick replies, settings, Unknown, setup card), `message_bubble.dart`,
  `ascii_keyboard.dart`, `message_format.dart`, `message_settings.dart`, `message_alerts.dart`,
  `message_banner.dart`, `message_speech.dart`, `messages_widget.dart`, `messages_rail.dart`;
  Android `SpeechChannel.kt` (`cartdash/speech`).
- **Shared files touched (small):** `builtins.dart` (the entry), `registry.dart` (`railWhen`,
  `badge`), `rail.dart` (badge; 6 px gaps and a 160 px volume track with a fifth app),
  `shell_scaffold.dart` (the banner layer over the pane and the full-screen pane),
  `dim_layer.dart` (DM wakes; tells alerts when the screen is awake), `dash_controller.dart`
  (`messageAlerts`, `messageSettings`, `speech`, `MessagesWidgetHost`, `setComposeWide`),
  `notice_route.dart` (`messages:<conv>`), `main.dart`, the manifest (`TTS_SERVICE` query).
- **Core change (minimal):** `SimMeshKnobs` (`CartCore.simMesh`, `CoreBackend.simMesh`, null unless
  `relay=sim`): the app may not import bm2_client, so this is how its tests reach the scripted box.
  Not on `DashBackend`; no app can reach it.
- **Differences from the design:**
  - Messages › Settings are their own preferences key (`messages.v1`), not `settings.v1`.
  - The key-exchange strip says "Setting up encryption with …'s node", the elapsed time, and the
    stall text after 45 s; the box's individual stages are not surfaced by `MeshService` yet, so no
    stage words (no fake ones either).
  - Unknown offers "Hold to send again" only: the port has no delete, so "Delete from the dash" is
    not built. "Clear history" exists on the store (`clearHistory`) but has no button yet.
  - The "New relay box: this cart is now …" divider is not built.
  - Beside the stage, the composer asks the shell for the full width while its keyboard is up
    (`DashController.setComposeWide`); it drops back after Send or hide.
  - The banner is one design (140 px, sender, time, two lines, Reply, Hear, ×), 10 s, the same
    parked or moving; below 760 px wide its buttons go under the text.
- **Tests:** `message_store_test.dart` (contract on both stores, retention, reopen),
  `messages_test.dart` (26 widget tests), `messages_fakenode_test.dart` (end to end on the real core
  in `relay=sim` with the SQLite store), `messages_goldens_test.dart` (31 shots × day and night);
  `relay_box_test.dart` covers the sim seam.
- **(verify) on the K706:** an offline English TTS voice; the chime's stream, level and ducking; a
  DM waking the dimmed screen; end to end with a handheld.
