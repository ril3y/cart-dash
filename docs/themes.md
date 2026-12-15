# Themes

A theme is how the dash looks: the colours of every pane, card and figure,
and the scene drawn behind the cart. It is a first-class part of the dash,
like an app. The owner picks one in **Settings › Theme & display**, or from
Control Center's Theme tile. Every theme has a **day** and a **night**
look, and the **Day and night** setting (Auto, Day, Night) picks between
them.

| Theme | Where it comes from | Scene |
|---|---|---|
| Classic | built in (`ThemePack.classic`) | `grid`: the wireframe floor |
| Island | built in (`ThemePack.island`) | `island`: sky, sea and sand lit by the real sun and moon |
| Synthwave | theme file (`apps/cart_dash/assets/themes/synthwave.json`) | `synthwave`: neon grid, striped sun, wireframe mountains |

## What a theme is

`ThemePack` (`packages/cart_ui/lib/src/theme_pack.dart`) holds:

- **id, name, blurb:** the id is stored in the settings, and the name and
  blurb show in the picker.
- **day and night palettes** (`CartPalette`, `packages/cart_ui/lib/src/tokens.dart`):
  - colours for the background, the cards, text, the one accent, charge,
    warning and fault;
  - `glow`, from 0 to 1: a neon glow on the charge % on the arch and on
    big figures drawn in the `numberXL` style (the clock, large pane
    numbers). It is 0 for
    Classic and Island. The moving speed never glows: a blurred shadow on
    a number that changes several times a second has not been measured on
    the head unit.
- **a scene** from the scene library (`StageScene`), drawn behind the whole
  screen.

Every widget takes its colours from the palette in scope
(`context.palette`) and its text styles from `context.type`. A new theme
changes the whole dash without touching any app.

## Two ways to add a theme

**A theme file (no code).** This is a JSON file with the palettes, naming a
scene from the library. Put one in either place:

- **bundled:** `apps/cart_dash/assets/themes/<id>.json`. It ships in the
  app and loads at start.
- **dropped in on the head unit:** the app's own folder on shared
  storage, `/sdcard/Android/data/com.ril3y.cartdash.cart_dash/files/themes/`.
  The app reads it with no storage permission.
  - **Install:**
    `adb shell mkdir -p /sdcard/Android/data/com.ril3y.cartdash.cart_dash/files/themes`,
    then `adb push mytheme.json` to that folder. Restart the app to load
    it.
  - **Limits:**
    - a folder with more than 256 entries is skipped whole;
    - at most 16 `.json` files are read, in name order;
    - each file is read up to 64 KB;
    - the scan has 2 seconds. A scan that runs late adds nothing, even
      after it finishes, and Settings says the folder was skipped.
  - **Elsewhere:** on a Mac, the folder is the app's support folder under
    `themes/`.
  - **Uninstall:** uninstalling the app removes this folder.

**Built in (Dart).** Add a `ThemePack` constant to `ThemePack.builtIn`. Do
this only for a theme the app must have without its assets, as Classic is
the fallback.

**A new kind of scene is code.** Add a `StageScene` subclass to the library
in `theme_pack.dart`, next to `grid`, `island` and `synthwave`. A scene
must keep to the head unit's limits:
- draw its still layers once into an image (`CachedPaint`);
- animate at 15 fps or less;
- stop under reduced motion, when tickers are off, and when the app is
  hidden.

See `packages/cart_ui/lib/src/synthwave_scene.dart`.

## The theme file

`apps/cart_dash/assets/themes/synthwave.json` is a complete example.

```json
{
  "schema": 1,
  "id": "synthwave",
  "name": "Synthwave",
  "blurb": "Neon grid and a striped sun, 1986 forever",
  "scene": "synthwave",
  "day":   { "brightness": "light", "background": "#FBF3FF", "...": "..." },
  "night": { "brightness": "dark",  "background": "#120A24", "...": "..." }
}
```

| Field | What it is |
|---|---|
| `schema` | `1` |
| `id` | 2 to 32 lowercase letters, digits, `-` or `_`, starting with a letter. It is stored in the settings. A taken id (a built-in one, or an earlier file's) is refused. |
| `name`, `blurb` | shown in the picker |
| `scene` | one of `grid`, `island`, `synthwave` |
| `day`, `night` | a palette each (below): `day` must be `light` and `night` must be `dark` |

Each palette has `brightness` (`light` or `dark`). It also has these
colours, as `#RRGGBB` or `#AARRGGBB`:

| Colour | Used for |
|---|---|
| `background` | the page behind every pane, and the bars |
| `surface` | cards, tiles and buttons |
| `surfaceHigh` | a pressed or selected tile |
| `line` | hairlines: dividers, slider tracks |
| `grid` | the grid floor (Classic's scene) |
| `text`, `textDim`, `textFaint` | main, secondary and faint text (faint is also used for stale values) |
| `accent` | the one accent: the arch, the active rail icon, sliders |
| `charge` | charging and regen |
| `warn` | real warnings |
| `fault` | faults only |
| `archFill` | the soft glow inside the stage arch |
| `shadow` | card and cart shadows |
| `sun`, `moon` | optional: the sun and moon in the scenes |
| `glow` | optional number from 0 to 1 (default 0) |

## The rules every theme meets

`ThemeRules` (`packages/cart_ui/lib/src/theme_file.dart`) checks each
theme's day and night palettes:

- **Text:** `text` reaches at least **7:1** contrast against both
  `background` and `surface`.
- **Secondary text:** `textDim` reaches at least **4.5:1** against both.
- **Opaque colours:** `background`, `surface`, `text` and `textDim` have
  no alpha, so contrast is measured on what is actually drawn.
- **Brightness:** `day` is `light` and `night` is `dark`, and each matches
  its colours. A `light` palette has a background lighter than its text.

Loading never stops the dash from starting. A manifest or folder that
cannot be read, a broken file, too many files or too large a file is
skipped or refused, and the built-in themes are always there.

A theme file that breaks a rule, or is not valid JSON, is **refused**. The
dash still starts with every other theme. Settings › Theme & display shows
a line naming the refused file and the reason. The built-in themes are
held to the same rules by `packages/cart_ui/test/theme_file_test.dart`,
and the bundled files by `apps/cart_dash/test/themes_test.dart`.

The settings keep the chosen theme's id even when no theme has it. If a
theme file is removed or refused, the dash shows Classic until the file
comes back, then the owner's choice returns.

## Checking a theme

- **On a Mac:** run the app with simulated data (`flutter run -d macos` in
  `apps/cart_dash`), then pick the theme in Settings.
- **In tests:** `apps/cart_dash/test/themes_test.dart` renders Synthwave
  on Home by day and by night, and its settings page
  (`test/goldens/synthwave_*.png`). Copy those golden tests for a new
  theme.
