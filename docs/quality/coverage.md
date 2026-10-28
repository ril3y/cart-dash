# Test coverage

## How to run

```
tools/coverage.sh                 # the app and every package
tools/coverage.sh cart_log sky    # just these (cart_dash = the app)
```

For each package it runs `flutter test --coverage` (the app and the
Flutter packages) or `dart test --coverage-path` (pure Dart), then writes,
under `coverage/` at the repo root (git-ignored):

- `lcov/<package>.info`: the raw lcov report;
- `summary.md`: a per-package table, then a per-file table for each
  package, least covered first;
- `summary.json`: the same numbers for scripts;
- `html/`: a genhtml report, only when lcov's `genhtml` is installed.

The summary comes from `tools/lcov_summary.py` (standard-library Python,
no lcov needed). Dart and Flutter only report files some test loaded, so a
`lib/` file no test imports would silently vanish from the totals; the
summary lists those as "never loaded" with an estimated line count
(statements ending in `;`, `{` or `=>`), and the last column folds the
estimate in. The script keeps going past failing tests (coverage is still
written) and exits non-zero if any package's tests failed.

The whole run takes about four minutes; the app is most of it.

## Before and after (2026-10-27)

Line coverage, lines hit / lines found. "Before" is `feature/live-data`
at `snapshot-2026-10-27-before-quality` (the app run then had 11 failing
tests); "after" is this branch rebased on the lint and code-smells passes,
with every test green.

| Package | Before | After |
|---|---:|---:|
| cart_dash (app) | 13253 / 14606 = 90.7% | 13525 / 14768 = 91.6% |
| cart_ble | no tests | no tests |
| cart_core | 961 / 1066 = 90.2% | 961 / 1067 = 90.1% |
| cart_log | 828 / 852 = 97.2% | 839 / 852 = 98.5% |
| cart_ui | 704 / 1887 = 37.3% | 704 / 1833 = 38.4% |
| excar_driver | 702 / 799 = 87.9% | 702 / 799 = 87.9% |
| excar_protocol | 177 / 217 = 81.6% | 177 / 217 = 81.6% |
| excar_tables | 494 / 572 = 86.4% | 494 / 572 = 86.4% |
| location_source | 66 / 79 = 83.5% | 66 / 79 = 83.5% |
| media_source | 81 / 102 = 79.4% | 81 / 102 = 79.4% |
| sky | 472 / 502 = 94.0% | 501 / 502 = 99.8% |
| vehicle_bus | 231 / 250 = 92.4% | 231 / 250 = 92.4% |
| **all** | 17971 / 20934 = 85.8% | 18281 / 21041 = 86.9% |

(cart_ui's and cart_core's denominators moved with the lint and smells
passes, not with tests.)

The files this pass aimed at (pure logic, high risk):

| File | Before | After |
|---|---:|---:|
| wifi/android_wifi.dart (security mapping, events) | 0% | 97.9% |
| tides/tide_store.dart | 50.0% | 100% |
| tides/tide_api.dart | 55.0% | 100% |
| head_unit/resolver.dart | 67.6% | 94.6% |
| settings.dart | 95.6% | 100% |
| weather/weather_alerts.dart | 98.1% | 99.4% |
| control/notice_center.dart | 95.7% | 98.3% |
| media/head_unit_volume.dart | 84.6% | 100% |
| cart_log trip_detector.dart / detector.dart | 99.0% / 98.2% | 100% / 100% |
| sky sun.dart / lunar.dart | 92.2% / 94.0% | 100% / 99.7% |

Line coverage was already high in most of these; the new tests mostly
pin behaviour at the edges (restarts, damaged files, odd platform events,
ordering, boundaries) rather than lines. Two of them found real bugs
(below).

## Tests added

- `packages/sky/test/edge_cases_test.dart`: the poles (azimuth pinned, not
  NaN), the date line, polar day/night, ΔT segment joints, moon-phase names
  at the wrap, new/full-moon search starting on the event itself.
- `packages/cart_log/test/edge_cases_test.dart`: real/sim data taking
  turns, restart into an unknown-start charge, end clamped to start,
  deleting sessions with their metrics, SQLite rollback and non-finite
  metrics, writes after close. Plus a regression test in
  `trip_detector_test.dart`.
- `apps/cart_dash/test/`:
  - `android_wifi_test.dart`: WifiManager events to state and networks,
    Android capability strings to a security kind, commands sent.
  - `tide_store_test.dart`: the disk cache (round trips, corrupt files, a
    write that cannot happen) and the NOAA client's HTTP errors/timeout.
  - `head_unit_resolver_test.dart`: `resolveHeadUnit` over a mocked
    channel (QF, generic, channel failure, HEAD_UNIT override).
  - `settings_persistence_test.dart`: charger pairing and the notice
    acceptance across restarts, defaults, caps, damaged files.
  - `weather_alerts_edge_test.dart`: CAP corner cases, alerts without an
    end, updates referencing several messages, tracker JSON.
  - `notice_center_edge_test.dart`: when a replaced notice is news again,
    a sticky-only ring, listeners, damaged storage.
  - `qf_parsing_edge_test.dart`: QF Bluetooth link states, progress past
    the end, blank text, volume maps with odd values.
  - `stage_wording_alarms_test.dart`: charge stage wording and the
    expected-alarm rules as plain functions.

## Bugs the tests found

1. **cart_log: a kept trip was deleted after a restart** (`trip_detector.dart`).
   If the first reading after an app restart had the key off (or came
   after the resume gap), the trip left open was measured with the empty
   in-memory distance instead of its stored samples, judged too short and
   deleted. Fixed; regression test in `trip_detector_test.dart`.
2. **Settings: one unknown source mode lost the rest of the settings**
   (`settings.dart`). A saved mode name this build does not know threw
   inside `_fromJson`, so every later field (status-bar figures, dimming,
   sound, the paired charger, the notice acceptance, watering log) fell
   back to defaults. Now only the source choice is dropped.
3. **Weather: the alert sort comparator was inconsistent**
   (`weather_alerts.dart`). Two alerts at one level with no end time
   compared as greater both ways, so their order reversed. Now equal.

The formerly failing tests are described in the pass's report and in the
commit messages (controller pane ink, stale goldens, the offline-map wait,
the import boundary, the stale "not wired" expectation).

## Still thin, and why

- **cart_ui (38%)**: painters and art (`time_series_chart.dart`,
  `sky_art.dart`, `island_scene.dart`, `stage_bar.dart`, `theme_pack.dart`)
  are exercised by the app's goldens, which run in the app package and so
  do not count toward cart_ui. Unit tests would only check that paint
  calls happen; the goldens are the real check.
- **cart_ble (no tests)**: a thin wrapper over flutter_reactive_ble and
  charger-kit's BLE code; testing it needs the plugin faked end to end.
  The charger protocol itself is tested in charger-kit.
- **Platform glue in the app**: `map/android_location.dart`,
  `control/panel_brightness.dart`, `system/adb_keeper.dart`,
  `time/system_time.dart`, `main.dart`. Channel code on the device side;
  the parsing worth testing (Wi-Fi) now is.
- **`controller/usb_serial_link.dart` (≈42%)**: the read-only guard is
  tested with a fake port; the rest is cart_usb's (formerly the usb_serial plugin's) open/close
  handshake, which needs the device.
- **`apps/charger_connection.dart` (35%)**: the pairing page's BLE scan
  states; worth a widget test with a fake scanner next.
- **excar_driver `telemetry.dart` (67%)**: `ExcarPoller.run()` and
  `PollerConfig.withSlowVars` are not used by cart_core's own poll loop;
  either test or retire them.
- **excar_protocol `board_info.dart` (61%)**, **excar_tables
  `var_table.dart` / `fault_table.dart` (≈70%)**: parse paths for table
  variants the owner's controller does not have; fixtures from other
  firmware would cover them.
