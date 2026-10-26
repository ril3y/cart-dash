# sky

The sun and the moon for a latitude, a longitude and an instant. Pure Dart,
no data files and no network, so it works on the island without a tether.

- `sunPosition(utc, lat, lon)`: apparent elevation (with refraction) and
  azimuth, from the NOAA solar position algorithm (the NOAA Solar
  Calculator's spreadsheet, after Meeus). Good to a few hundredths of a
  degree from 1901 to 2099.
- `SunDay.around(instant, lat, lon)`: the solar day whose noon is nearest
  `instant`: solar noon, sunrise and sunset (−0.833°), civil dawn and dusk
  (−6°), and the golden hours (the sun under +6°). Events are found on the
  elevation curve itself, so a polar day or night comes out as null with
  `alwaysUp` / `alwaysDown`. Within a minute of USNO at the test places.
- `nextSunrise` / `nextSunset`: the next event after an instant.
- `sunPhase(...)`: night, dawn, golden, day or dusk.
- `moonPhase(utc)`: phase (0 new, 0.25 first quarter, 0.5 full, 0.75 last
  quarter), illuminated fraction and a name (Meeus ch. 47 and 48, low
  precision: minutes on the phase times).
- `Sky.at(utc, lat, lon)`: all of the above in one value.

Everything takes and returns UTC `DateTime`s; showing them in a zone is the
caller's job. Tests check published values (USNO, NREL SPA, Meeus) and use
public places only.
