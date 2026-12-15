# A tour of the dash

Screenshots from the real dash: the ROCO K706 head unit (1280 × 720) on the
owner's cart, parked and plugged in. They were taken on 2026-12-15 with the
Island theme at night and the driver info on the right. The pictures are in
`docs/tour/`.

The Map, Weather and Tides shots show the cart's real area, and Messages
shows real messages. This repository is private; crop those shots before
sharing them anywhere else.

## The shell

![Home](tour/home.jpg)

**Home.** The screen has three parts:
- **The top bar:** the time, the head unit's battery, Bluetooth, the relay
  box and the weather. Pull it down for Control Center.
- **The car stage:** the arch with the charge level, the cart, and the
  odometer.
- **The rail:** Home, Media, Lighting, Messages, Apps and Settings, then
  the volume.

Home's widgets (Media and Tides here) sit beside the stage, on pages; the
dots below them say which page is showing. The stage side is a setting
(Settings › Theme & display › Driver info side).

![Apps](tour/apps.jpg)

**Apps.** Every app, built in or a mini app (Pack Peek is one). **Edit**
reorders them and turns them on or off.

When an app opens, it takes the full width. While the cart moves, or when
the app asks for it, the driving HUD (the speed box) sits in the top
corner. Content in its corner starts below it and runs full width; nothing
hides behind it.

## Driving and energy

![Trips](tour/trips.jpg)

**Trips › Now:**
- **The table:** this drive and the totals since the last charge.
- **The last trip:** shown between drives, with **Details**.
- **The chart:** speed or volts over the trip, with window buttons
  (All, 2 h, 1 h, 30 m).
- **The range line:** what the range estimate is based on, in words.

![Trip history](tour/trips_history.jpg)

**Trips › History.** Trips grouped by day, in columns: start, time,
distance, energy, and the lowest voltage under load. Tap a trip for its
map, chart and figures.

![Trip trends](tour/trips_trends.jpg)

**Trips › Trends.** One dot per trip on a shared date axis, for energy use
(Wh/mi) and the lowest voltage under load. On the left: the average, the
lowest voltage under load, and the median pack resistance.

![Charging](tour/charging.jpg)

**Charging › Now.** The charger's stage (Bulk, Absorb, Finish, Equalize).
- **Live readings:** the battery %, current, voltage, Ah put in, and time to
  full.
- **The chart:** the session's voltage and current.
- **Start and Stop:** hold to confirm. They only work with a fresh,
  safe reading; see `docs/safety.md`.

![Charging history](tour/charging_history.jpg)

**Charging › History.** Past charges: when, how long, Ah put in, and the
voltage at the end. Charges read from the charger's own memory are marked
"from charger history".

![Battery](tour/battery.jpg)

**Battery.** The pack's health grade when there is enough charge data. On
this build the analysis is not wired yet, so it says so and points to
Charging › History.

![Controller](tour/controller.jpg)

**Controller.** The motor controller over the EXCAR cable: live readings,
mode, changes, power, settings, faults and info. It is read-only on the
normal build; see `docs/safety.md`.

![Pack Peek](tour/packpeek.jpg)

**Pack Peek.** A sample mini app, loaded at run time as data: the pack's
charge, voltage and current. See `docs/mini-apps.md`.

## Around the cart

![Map](tour/map.jpg)

**Map.** The cart's position and track, with zoom and offline maps. Here it
says "No GPS fix", because the cart is parked in the garage.

![Weather](tour/weather.jpg)

**Weather.** Conditions and alerts for where the cart is, then the next 24
hours and 7 days. Alerts show as cards; a new warning becomes a banner
while moving.

![Tides](tour/tides.jpg)

**Tides.** The nearest station: the height now and whether it is rising,
the next high and low, and today's curve and the week.

![Messages](tour/messages.jpg)

**Messages.** Mesh messages over the relay box: "Everyone" and direct
threads, with quick replies, so a message can be answered without typing.

![Lighting](tour/lighting.jpg)

**Lighting.** The cart's lights through the relay box, and the automatic
rules (for example, running lights off while charging).

## Settings

![Settings](tour/settings.jpg)

**Settings:**
- faults;
- Wi-Fi and Bluetooth;
- Theme & display;
- time and date;
- Home's widgets;
- Media, and more below.

![Theme & display](tour/settings_display.jpg)

**Theme & display:**
- **Theme:** the themes as cards, each showing its day and night look.
- **Day and night:** Auto, Day or Night.
- **Driver info side.**
- Brightness, below.

See `docs/themes.md`.

![Sound](tour/sound.jpg)

**Sound.** The head unit's equaliser and balance, applied to everything
the stereo plays.

![Media](tour/media.jpg)

**Media.** What is playing from the phone, with the transport controls and
the volume.
