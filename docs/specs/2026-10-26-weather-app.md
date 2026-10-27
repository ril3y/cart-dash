# Weather app: forecast, alerts and Home widgets (2026-10-26)

**Status:** BUILT on `feature/weather-app`.

The owner, in their words: "weather app first class citizen alerts all of
this ... widget support ... should use gps coords". The cart lives on a
barrier island at Placida, on Florida's Gulf coast: storms, lightning
season, rip currents, coastal flooding and hurricanes are what matter.

Weather is **context**, like location and the sun
(`2026-10-26-location-and-ambient-design.md`): it is fetched from the
cart's GPS position, cached on the unit, and read by the Weather app, its
Home widget, the status bar and the alert banner. Themes only decide how it
looks.

## Code

| Where | What |
|---|---|
| `lib/src/weather/weather_model.dart` | Report, now/hourly/daily, units, `GeoPoint` rounding |
| `lib/src/weather/weather_providers.dart` | `WeatherProvider`, `NwsProvider`, `OpenMeteoProvider`, the parsers |
| `lib/src/weather/weather_alerts.dart` | Alert model, level mapping, `AlertTracker` (announce once), `alertSurface` (driving rule), `statusAlerts` (status slot) |
| `lib/src/weather/weather_service.dart` | Position from `gps.*`, polling and back-off, cache, `weather.*` context |
| `lib/src/weather/weather_art.dart`, `weather_charts.dart` | The animated weather art, the hourly strip, the range bar |
| `lib/src/apps/weather_app.dart`, `weather_widgets.dart` | The pane, alert detail, settings; the Home widget |
| `lib/src/shell/weather_alert_layer.dart` | The banner (moving) and takeover (parked) over the content pane |

Small edits elsewhere: `builtins.dart` (the app and its widget),
`dash_controller.dart` (owns the `WeatherService`), `main.dart` (wires the
real providers and the cache file), `shell_scaffold.dart` (the alert layer
over the pane), `status_bar.dart` (the weather icon in the alert slot).

## Sources (verified live 2026-10-26)

Both are free and need no key. Every request carries the User-Agent
`CartDash (head unit) cartdash@example.invalid` (`kWeatherUserAgent`; the
contact is a placeholder constant, never the owner's address).
api.weather.gov requires a descriptive User-Agent ("A User Agent is
required to identify your application"); its rate limit is not public but
"generous for typical use". `http`'s IO client sends `Accept-Encoding:
gzip`, so the larger NWS answers (about 170 kB of JSON for the hourly
forecast or the gridpoint) travel at a fraction of that.

### US: National Weather Service (api.weather.gov)

Requests used, with what was seen for a public test point (Key West,
24.555,-81.78):

| Request | Gives |
|---|---|
| `GET /points/{lat},{lon}` | `forecast`, `forecastHourly`, `forecastGridData`, `observationStations` URLs; `forecastZone` (`FLZ078`), `county` (`FLC087`), `relativeLocation` (Key West, FL), `timeZone`. Cached 12 h per point. Off US soil and waters: **404**, problem type `.../problems/InvalidPoint` (seen for Nassau, 25.06,-77.35) |
| `GET /gridpoints/{wfo}/{x},{y}/forecast` | 12-hour periods (Tonight, Tuesday, Tuesday Night...): °F, `probabilityOfPrecipitation`, `shortForecast`, `icon` |
| `GET /gridpoints/{wfo}/{x},{y}/forecast/hourly` | 156 hourly periods: °F, rain chance, dewpoint, `relativeHumidity`, wind as text ("15 mph"), icon. We keep 48 |
| `GET /gridpoints/{wfo}/{x},{y}` | Raw layers as `validTime` "start/ISO duration": `apparentTemperature`, `windGust`, `windSpeed` (km/h), `temperature` (°C), `relativeHumidity`, `probabilityOfPrecipitation`. Optional: used to fill feels-like and gusts |
| `GET .../stations?limit=1` then `GET /stations/{id}/observations/latest` | The nearest station (KEYW): temperature, `heatIndex`/`windChill`, wind, gust, humidity, `textDescription`, icon. Used for "now" while under two hours old. Optional |
| `GET /alerts/active?point={lat},{lon}` | Alerts whose area contains the point (polygon warnings included) |
| `GET /zones?type=marine&point={lat},{lon}` | The marine zone a point is in. A point on land is in none (Key West returned `[]`); 0.07° north of it, `GMZ035` (Gulf waters) |
| `GET /alerts/active?zone={id},{id}` | Alerts for listed zones (verified: `zone=GMZ033,FLZ078` returned a Gale Warning and a Coastal Flood Advisory) |

Icons are read from the icon URL's first code
(`/icons/land/night/tsra_hi,40/...` is a thunderstorm at night).

**Coastal and marine zones need their own query.** Rip current statements,
beach hazards and coastal flood products are issued for the land
*forecast zone*, which the point query already covers when the point is on
land. Small craft advisories, gale warnings and special marine warnings are
issued only for *marine zones*, and a land point is in none of them, so the
point query never returns them. So the alert poll also asks
`/alerts/active?zone=` for the point's forecast zone (in case the rounded
point lands just offshore) plus the marine zones found by probing
`/zones?type=marine` at the point and 0.08° (about 9 km) north, south, east
and west of it, once per point. An alert that came only from that zone
query and names only marine zones is marked "nearby waters". The county is
not queried by zone, so a storm-based warning for the other end of the
county does not light up the island.

**`expires` is not the end.** A message's `expires` can pass while the
hazard continues: NWS kept a Coastal Flood Advisory in `/alerts/active`
with `expires` 17:00 EDT and `ends` 05:00 EDT the next day, two hours after
`expires`. So an alert is in force until `ends` when given, else
`expires`.

### Elsewhere or as a fallback: Open-Meteo (api.open-meteo.com)

`GET /v1/forecast?latitude=&longitude=&current=temperature_2m,relative_humidity_2m,apparent_temperature,is_day,weather_code,wind_speed_10m,wind_gusts_10m&hourly=temperature_2m,precipitation_probability,weather_code,is_day&daily=temperature_2m_max,temperature_2m_min,precipitation_probability_max,weather_code&timezone=auto&forecast_days=7&timeformat=unixtime`

Metric (°C, km/h); `timezone=auto` makes the daily `time` the place's local
midnight (with `utc_offset_seconds`); `weather_code` is the WMO code (0
clear, 1-3 cloud, 45/48 fog, 51-57 drizzle, 61-67/80-82 rain, 71-77/85-86
snow, 95-99 thunderstorm). It has **no alerts**: the app says "Official
alerts are not available here".

### Pluggable

`WeatherProvider` has `forecast(at, now)` and `alerts(at)`. The service
asks its primary (NWS) and, when NWS answers 404 for a point, remembers
that point as outside its area and asks the fallback (Open-Meteo) from then
on. Everything is stored in one set of units (°C, km/h) and converted for
display, so °F/°C never needs a refetch.

## Privacy

- The position sent to either service is **rounded to 2 decimals** (about
  1.1 km north-south, 1 km east-west at 27° N): plenty for weather, whose
  grid is 2.5 km.
- The last fix kept on the unit (so weather works before the first GPS fix
  after a start) is rounded to 3 decimals (about 110 m) and stays in the
  cache file under app support. It is saved at most every 5 minutes while
  driving.
- No coordinates of the owner's are in the repo. The tests use responses
  recorded for public places only (Key West for NWS, Nassau for
  Open-Meteo) and synthetic alerts.

## Polling and caching

Weather and alerts are small and safety-relevant, so unlike album art
(which waits for an unmetered network) they run on **any online network,
the phone hotspot included** (`cartdash/net` `online`, metered or not).

| What | Every | Notes |
|---|---|---|
| Alerts (point + zones) | 5 min | Again at once after moving 1 km |
| Forecast (+ hourly, gridpoint, observation) | 30 min | Again at once after moving 3 km |
| After an error | 1, 2, 4... min | Doubling, capped at the interval; offline is not an error (no request, retried on the next 30 s tick) |

- The schedule is a 30 s timer; `PollTrack` and `retryBackoff` decide.
- The cache (`<app support>/weather/cache.json`) holds the last report,
  the last alerts and when they were checked, what was announced, the
  points outside NWS, the last fix and the units.
- **Stale:** a report over 2 h old is shown with "updated 3 h ago" in the
  warning colour, and "offline" when the last check found no internet.
  Alerts not checked for 15 min say "Alerts checked 40 min ago".
- **Expired alerts never show as active**, cached or not: the active list
  is recomputed from each alert's end time on every tick. An alert without
  any end time counts only while the list is under an hour old.

## Alerts

### Levels

| Cart Dash level | Shown | Events |
|---|---|---|
| **Warning** | Announced (below), status icon (red), app | Any "... Warning" or "... Emergency" on land: Tornado, Severe Thunderstorm, Hurricane, Tropical Storm, Storm Surge, Flash Flood, Flood, Coastal Flood, Extreme Wind, High Wind, Tsunami, Extreme Heat; civil warnings |
| **Watch / advisory** | Status icon (amber), app | "... Watch", "... Advisory"; and the statements that matter here: Rip Current, Beach Hazards, Hurricane Local, Tropical Cyclone, Severe Weather, Flash Flood, Coastal Flood Statement |
| **Statement / minor** | App only | Everything else (Special Weather Statement, Air Quality Alert...) |

CAP fields then adjust it: severity **Extreme** (not Unlikely) is a
warning; **Severe** + urgency **Immediate** + Observed/Likely is a
warning; urgency **Past** drops to minor; certainty **Unlikely** caps a
warning at advisory. **Water products** (gale, storm, hurricane-force
wind, special marine, hazardous seas warnings; small craft and brisk wind
advisories) and anything found only through a nearby marine zone are
capped at watch/advisory: the cart is on land. Status other than Actual
(Test, Exercise), `messageType` Cancel and P-VTEC actions CAN/EXP are not
shown.

### Announce once

- A warning is announced the first time its id is seen.
- An update (a new id whose `references` list an earlier one) inherits
  what the owner already saw: at the same level it is not announced again;
  at a higher level (a watch upgraded to a warning) it is.
- An announcement stays pending until the owner dismisses it or opens it,
  or the alert expires or is cancelled. What was announced survives a
  restart (in the cache); ids not seen for three days are forgotten.

### Driving safety

`alertSurface(moving, pending)`:

- **Moving** (`BusModel.moving`): never a modal. A pending warning is a
  96 px red banner across the top of the content pane, white text at 24 px
  or more (event and "Until Mon 8:15 PM"), × to dismiss, tap for the full
  text in Weather. The pane under it keeps working, and the car stage and
  status bar are never covered.
- **Parked:** a takeover of the content pane only, with what to do, the
  description, and Dismiss / Details (64 px). If the cart moves off, it
  becomes the banner.
- Watches and advisories are never announced: the status icon and the app.

### Status bar

The alert slot keeps its fault logic and adds the weather icon as its own
item (`statusAlerts`): a fault (red) or alarm (amber) shows exactly as
before and keeps the slot's colour; the weather icon beside it is red for a
warning, amber for a watch or advisory, and grey while a fault or alarm is
showing. Tap: Weather. It steps aside while Weather is open, as the fault
icon does on Settings.

### Alert text

Event, headline, area, from and until in the owner's zone and 12/24-hour
choice (`displayClock`; 12-hour shows AM/PM here, since an alert time must
not be ambiguous), the description and "What to do" with NWS's line wraps
removed, and "Source: National Weather Service" with the issuing office.

## The pane

About 512 px beside the car stage, day and night palettes. Goldens:
`test/goldens/weather_day.png`, `weather_night.png`, `weather_alerts_day.png`
(cards), `weather_alert_detail_night.png`, `weather_takeover_day.png`,
`weather_banner_night.png`.

- Header: Weather, a settings button (units, privacy note).
- Where and how fresh: "Key West, FL · updated 4 min ago", "· offline".
- Alerts in force, most serious first, as cards (level colour, event,
  until, "nearby waters").
- **Now:** the art (132 px), the temperature (84 px), the condition,
  feels-like; then wind (direction and speed), gusts, humidity, and the
  chance of rain in the next hour.
- **Next 24 hours:** one painter: the temperature curve (every three
  hours labelled) over chance-of-rain bars, "Now" and hour labels.
- **7 days:** day (Tonight/Today, Tue...), art, rain chance (from 20 %),
  low, a low-to-high bar on the week's scale, high.
- Source line.
- Empty states: waiting for GPS (no fix and none saved), loading, offline
  with no cache, could not load, not available.

**The art** is drawn, not an icon font: sun with slowly turning rays, a
crescent moon (with twinkling stars on clear nights), soft clouds, falling
rain, snow, fog bands, wind lines, and a storm cloud with a lightning bolt
that flickers twice per 6 s loop. One `AnimationController` drives a
`CustomPainter` through `repaint`, inside a `RepaintBoundary`, so only the
art repaints. Reduced motion (`MediaQuery.disableAnimations`) and every
small copy (the 7-day list, the Home widget) draw one still frame with no
ticker.

## Home widget (`builtin.weather.now`)

Spans 1x1, 2x1 (default), 2x2; not on the default Home (the owner adds it
from the picker). Goldens: `widget_weather_live_day/night.png` (1x1, 2x1),
`widget_weather_large_day/night.png` (2x2), `widget_weather_alert_day.png`,
`widget_weather_missing_day.png`.

- 1x1: temperature and art, condition, "Rain 35% next hr" (or "Updated
  3 h ago" when stale).
- 2x1: that, plus the next 12 hours as a mini curve over rain bars.
- 2x2: that, plus the next three days.
- **Alert state:** while a watch, advisory or warning is in force, a strip
  in the level's colour with the event takes the top of the widget.

## Units

°F and mph by default; °C and km/h in Weather › Settings. Stored with the
cache, not in `settings.v1`.

## Context for others

`WeatherService.context` gives `weather.tempF`, `weather.condition`
(clear, partlyCloudy, cloudy, fog, drizzle, rain, storm, snow, windy),
`weather.isDay`, `weather.precipChancePct`, `weather.windMph`,
`weather.gustMph`, `weather.alertLevel` (none, minor, advisory, warning),
`weather.updatedAt` and `weather.stale`, for the Island theme's rain and
clouds. These are **not on the vehicle bus**: cart_core is the bus's only
writer and stays free of network code, so the service is a
`ChangeNotifier` on `DashController` (`dash.weather`) with the same names.

## Tests

- `test/weather_test.dart`: NWS parsing (points, hourly, daily, gridpoint
  with ISO durations, observation, alerts with VTEC and references) and
  Open-Meteo parsing on the recorded samples; `NwsProvider` over a mock
  client (User-Agent on every request, rounded point, the point lookup
  cached, the zone query with the land zone and the probed marine zone,
  404 as outside coverage); level mapping; expiry (`ends` over `expires`,
  cancel, CAN/EXP, a cached alert past its end); announce once, updates,
  upgrades, persistence; never a takeover while moving; the status slot
  with faults; back-off, the 5/30 min schedule, offline, moving 3 km,
  the Open-Meteo fallback; cache round trip and staleness; units.
- `test/weather_widgets_test.dart`: pane states, alert cards and text,
  units switch, the banner/takeover with a real bus (including a takeover
  turning into the banner when the cart moves off, and banner text >= 24
  px), the status icon with and without a fault, and the widget at every
  span and cell height (with data, an alert, no data) without overflow.
- `test/weather_goldens_test.dart`: the goldens above.
- Changed: `apps_day/night.png` (the Weather tile). `widgets_test.dart`
  moves Settings by -99 (was -9: one more app); `home_widgets_test.dart`
  scrolls the picker past the Weather widget.

## Not done / later

- No audible chime for a new warning (the head unit's audio path is the
  phone's; a chime needs the HU audio work).
- Lightning strike data (NWS has none in this API); the storm art and
  warnings carry it.
- Radar imagery.
- Places (home island) as a named location in the header, once places
  exist.
