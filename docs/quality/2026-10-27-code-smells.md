# Code smells review, 2026-10-27 (quality pass 3 of 3)

Scope: the Flutter app (`apps/cart_dash/lib`), the Dart packages
(`packages/*/lib`) and the Kotlin under
`apps/cart_dash/android/app/src/main/kotlin/com/ril3y/cartdash/cart_dash/`
(written `kt/` below). Base: `feature/live-data` after the strict-lint merge
(0ef068b).

Line numbers are from the review snapshot. Later commits (including the
fixes listed here) have moved some of them, so search by symbol name.

Severity:
- **H**: a real bug, a leak, UI jank, or a layering break that will spread.
- **M**: duplication or drift that will cause bugs.
- **L**: hygiene.

Status:
- **Fixed** means it was done in this pass (commits listed at the end).
- **Rec** means it is recommended and was not done.

What is already fine:
- **Package purity:**
  - cart_core, excar_protocol, excar_tables, sky, vehicle_bus, location_source and cart_log import no Flutter.
  - `dart:io` appears only in the `io.dart` barrels.
- **Painters:** no `shouldRepaint` returns true unconditionally.
- **Animated surfaces:** every continuously animated surface already sits behind a `RepaintBoundary`. The one exception was dead code, now deleted.
- **TODOs:** every TODO carries an owner tag:
  - `TODO(retention)`
  - `TODO(moon)` (two places)
  - `TODO(bt)` (two places)
- **Kotlin channel replies:** every Kotlin channel replies exactly once.
- **Dart–Kotlin contract:** method names and argument keys match on both sides for all 14 channels.

---

## 1. Top findings (prioritised)

| # | Sev | Where | What / why | Status |
|---|-----|-------|-----------|--------|
| 1 | H | `kt/MainActivity.kt` (no `onDestroy` / `cleanUpFlutterEngine`) | Nothing is torn down when the engine or Activity dies. This leaks the 1 s polls (`QfBluetoothChannel.kt:117`, `QfPhoneChannel.kt:77`, `QfVolumeChannel.kt:81`), the GPS request and GNSS callback (`LocationChannel.kt:149`), the logcat child process (`QfPhoneChannel.kt:182`), and receivers (`WifiChannel.kt:73`, `QfBluetoothChannel.kt:134`, `QfVolumeChannel.kt:99`). Cart Dash is a HOME app, so Back plus Home recreates it, and each recreate adds another set. | Partly fixed: Activity-free channels get `applicationContext`, so a dead Activity is no longer held. Teardown: **Rec K1** |
| 2 | H | `log/session_log.dart:183-235`, `apps/charge_views.dart:293`, `apps/trip_views.dart:~245, 362` | Synchronous SQLite (FFI) runs inside `build()`. History and detail views run N+1 queries, plus a full sample re-analysis (`summarizeNow`), on every recorder flush, about every 5 s. Expect jank on the K706 during long trips. | **Rec A1** |
| 3 | H | `kt/TimeChannel.kt:80-81` | `ProcessBuilder("setprop").start(); waitFor(3 s)` runs inside `onMethodCall`, which can freeze the UI for up to 3 s. `QfPhoneChannel.connectedName()` (`:134-148`) makes two blocking binder `transact` calls from the main-thread poll; a hung vendor service means an ANR. | **Rec K2** |
| 4 | H | `system/adb_keeper.dart`, `time/system_time.dart`, `display/screen_brightness.dart`, `control/panel_brightness.dart`, `control/control_center.dart`, `control/system_bars.dart` | `!kIsWeb && Platform.isAndroid` scattered through UI-layer files, bypassing the HeadUnit abstraction. | **Fixed** (HeadUnit `systemTime/screenBrightness/panelBrightness/shadeGuard/systemBars/adbKeeper`, `units/android_system.dart`) |
| 5 | H | `apps/input_mapping_page.dart:21`, `apps/recorder_page.dart:28` | The same Platform check, external-storage fallback and documents fallback, copied twice. | **Fixed** (`system/export_dir.dart`) |
| 6 | M | `kt/HeadUnitChannel.kt:59`, `QfBluetoothChannel.kt:207`, `QfPhoneChannel.kt:210`, `QfVolumeChannel.kt:205`, `TimeChannel.kt:116`, `AdbKeeper.kt:145` | Six `SystemProperties.get` reflection helpers, each doing `Class.forName` and `getMethod` per call (about 14 per second while the polls run). There are also two `ServiceManager` reflection helpers and three "package installed" checks. | **Fixed** (`kt/SysProps.kt`) |
| 7 | M | `kt/AdbKeeper.kt:69-71` | Every throttled `ensure()` posted another delayed retry, and they piled up during a fight with the vendor check. | **Fixed** (bug) |
| 8 | M | `kt/QfVolumeChannel.kt:196-200` | One transient throw from `getState` latches `vendorFailed`, which disables volume control until restart. `QfAudioChannel.kt:92` latches only on setup failure. | **Rec K3** (behaviour; test on the unit) |
| 9 | M | `shell/car_stage.dart:473`, `shell/dim_layer.dart:198`, `shell/top_bar_stats.dart:322-331`, `control/control_tiles.dart:198`, `shell/car_stage.dart:87` | "Full in / Topping off / Equalizing" and the stage word were built five ways, with `isPostCharge` re-implemented inline. The saver and the stage disagreed when minutes-left was negative. | **Fixed** (`charge_stage.dart`: `chargeCountdownLine`, `stageWord`) |
| 10 | M | `dash_controller.dart:104-118` vs `:391-398` | The constructor and `applySources` each listed the ten bus attachments separately. | **Fixed** (`_attachRecorders` / `_attachViews`) |
| 11 | M | `dash_controller.dart:369-411` | `applySources` never disposed the new backend (or the commands it had claimed) when the switch failed part-way. | **Fixed** (bug) |
| 12 | M | `packages/cart_ble/lib/src/charger_ble.dart:127-166` | `scan()` waited on `onDone`, which a cancelled subscription never fires, so every stopped or superseded scan left a future hanging. It could also clear a newer scan's `_scanSub`. | **Fixed** (bug) |
| 13 | M | `packages/cart_core/lib/src/cart_core.dart:380, 403` | The controller loop catches everything with a bare `on Object` and publishes only `ctrl.link = lost`, so a table mismatch looks like a pulled cable. Input-map load failure was silent. | **Fixed** (logged). Publishing a `ctrl.link_error` key: **Rec P3** |
| 14 | M | `wifi/android_wifi.dart:55-75`, `wifi/wifi_page.dart:30` | `scan/connect/forget` were bare `invokeMethod` calls fired from timers and taps, so every `PlatformException` became an uncaught zone error. | **Fixed** (bug) |
| 15 | M | `map/offline/offline_view.dart:38` | Every `didChangeDependencies` started another load and parse of the 784 KB ZIP CSV on the UI isolate, with no error handler. | Fixed (load once, error logged). Parsing off-isolate: **Rec A4** |
| 16 | M | `app.dart:34` | `Listenable.merge([controller, controller.settings])`, while the controller already forwards settings changes. MaterialApp rebuilt twice per settings change. | **Fixed** |
| 17 | M | `apps/settings_app.dart` (1237 lines) | God file holding 25 classes for 8 pages. | **Fixed** (split into `apps/settings/*.dart` part files; 183 lines left) |
| 18 | M | `apps/settings_app.dart:1035`, `media/qf_*.dart`, `bluetooth/qf_phone_bluetooth.dart` | `ro.qf.platform` was read in UI code, and QF-only readers lived outside the HeadUnit layer. | **Fixed** (`HeadUnit.identityLine`; files moved to `head_unit/units/qf/`) |
| 19 | M | `dash_controller.dart` (512 lines, about 30 constructor params, 25 public service fields) | God object: navigation, source lifecycle, sim/live switching, the plug-in auto-open and clock syncing in one place. Every bus or settings change notifies the whole controller. | **Rec A2** |
| 20 | M | `packages/sky/lib/src/moon.dart:66` vs `lunar.dart:528` | Two moon models: Tides and the stage can show a different phase or illumination. J2000 math is repeated six times; `_rad`/`_deg` are defined twice. | **Rec P4** (changes numbers; goldens) |

## 2. Duplication (remaining)

- **Clock and date formatting (M):**
  - The 12-hour conversion `h % 12 == 0 ? 12 : …` appears in `weather_charts.dart:61`, `tide_views.dart:22`, `weather_app.dart:439` and `wall_clock.dart:116`.
  - Weekday and month name tables appear in eight places, including `tide_views.dart:67`, `weather_app.dart:329,435`, `notice_producers.dart:421`, `control_panel.dart:99`, `time_page.dart:230`, `tides_app.dart:494` and `format.dart:76`.
  - Meridiem styles disagree: "4:12 pm", "5:00 PM", "3p".
  - **Rec:** `WallClock.timeMeridiem/weekdayShort/monthDay`. Unifying the visible style changes goldens.
- **Three public `untilText` functions (M)** with different signatures (`tide_views.dart:35`, `weather_app.dart:443`, `sun_widget.dart:17`). Importing two of them clashes.
  - **Rec:** rename them per domain and build each on `durationText`.
- **Distance and temperature literals (M):**
  - `1609.344` appears five times.
  - The km/mile literal appears six times, even though `format.dart` has `kmPerMile`.
  - The °F conversion is duplicated (`weather_service.dart:347` vs `weather_model.dart:354`).
  - **Rec:** `kMetersPerMile`, `metersToMiles()`, one `cToF`.
- **Haversine (M):**
  - `cart_log/trip_detector.dart:215` copies `location_source/geo.dart:12`.
  - App copies are in `map/location_trail.dart:100`, `tides/tide_model.dart:114` and `weather/weather_model.dart:70`, the last with a different Earth radius.
  - **Rec:** one `distanceM`.
- **History list rows (M):** `ChargeHistoryList` (`charge_views.dart:284`) and `TripHistoryList` (`trip_views.dart:233`) share the same row skeleton. `_Figure` appears in both `controller_app.dart:104` and `faults_page.dart:510`.
  - **Rec:** `SessionRow` and `OutlinedFigure` widgets.
- **Bare id strings (M):**
  - App ids: `'builtin.*'` literals appear about 40 times. For example `status_bar.dart:241` uses `'builtin.charging'` although `kChargingAppId` exists.
  - Settings page ids (`'display'`, `'time'`, …) are compared as strings in `settings_app.dart`, `status_bar.dart`, `dash_controller.dart` and `notice_route.dart`.
  - Source-mode wording appears three times: `_mode`, `_sourceWord` and `sourceMarker`.
  - **Rec:** `app_ids.dart` plus a `SettingsPage` enum.
- **The idle-charger wording disagrees across surfaces (M):**
  - The top bar says "Full" or "Plugged".
  - The tile says "Plugged in" or "Idle".
  - The Charging pane says "Charge complete" only at SOC ≥ 99.5 (`charging_app.dart:158,453`).
  - **Rec:** a single `chargeComplete(bus)`. This is visible wording, so it is the owner's call.
- **cart_core literals (L):**
  - `CartAssets.kKnownTables` copies `excar_tables` `kShippedTables`.
  - The seed path appears three times.
  - `'dash_map.json'` and `'manifest.json'` duplicate `ExcarTableStore` constants.
  - `'TFW-P0301'` appears twice.
- **Kotlin plumbing (M):**
  - The poll runnable and register/unregister plumbing is copied in three channels (QfBluetooth, QfPhone, QfVolume), and WifiChannel copies the receiver part.
  - The QF Bluetooth property keys and `VENDOR_PACKAGE` are defined twice and polled by two channels.
  - **Rec:** a `PollingStream` base class, which is also where K1's `dispose` belongs, plus `object QfBtProps`.
- **Frame validation in two places (L):** `QfAudioChannel.problem` and Dart `qfAudioFrameProblem` validate the same frame with different error text.
- **Two chart stacks in cart_ui (L):** fl_chart is used only by `sparkline.dart` (85 lines), next to the hand-written `time_series_chart.dart`. `Sparkline` also hard-codes `'Not enough charges yet'`.

## 3. Oversized files and split seams (Rec, pure moves)

Do these as `part` files (as was done for settings) or with public renames. Run them right after a rebase, because the lint agent's mechanical edits conflict with moves.

- **`apps/tides_app.dart` (1011 lines):**
  - `tide_hero.dart`: `springMoonLabel`, `TideHero`, `_MarksPainter` (166-394)
  - `station_chooser.dart`: `TidesEmpty`, `StationChooser` (548-792)
  - `tides_widget.dart`: `TidesWidget`, `_ReadOut` (793-end)
- **`weather/weather_providers.dart` (784 lines):**
  - `nws_provider.dart` (92-655)
  - `open_meteo_provider.dart` (656-end)
  - The base classes stay.
- **`shell/car_stage.dart` (741 lines):**
  - `stage_arch.dart` (`_Arch`)
  - `stage_readouts.dart` (`_ArchSoc`, `_ChargeGlyph`, `_SpeedReadout`, `_ChargeReadout`, `_PowerReadout`, `_OdoReadout`)
  - `power_line.dart`
  - `stage_scenery.dart` (`sceneLightFor`, `StageScenery`, `StageArtLayer`)
- **`shell/status_bar.dart` (649 lines):**
  - `status_link_icons.dart`
  - `drive_telltales.dart`
  - `status_parts.dart` (`StatusTap`, `_Fade`, `_Alert`, `_DevMarker`, `_Bluetooth`, `_Clock`)
- **`dash_controller.dart` (A2):**
  1. Move `DashScope`/`DashContext`/`AppHost` to `dash_scope.dart`. This is mechanical, but `AppHost` reads `_commands`, so use `part`.
  2. Split `DashNavigator` (navigation state, `open`/`openSettings`/`goHome`/`editHome`). Risky: it changes who notifies whom.
  3. Split `SourceSession` (backend, bus, commands, `applySources`, sim/live getters). Risky.
- **Packages:**
  - `sky/lunar.dart` (900 lines), in this order:
    1. shared `time.dart` first: `deltaT`, JDE, `_rad`/`_deg`
    2. `lunar_theory.dart`
    3. `moon_position.dart`
    4. `moon_events.dart`
    5. `syzygy.dart`
  - `cart_core.dart` (530 lines):
    - `cart_assets.dart`
    - `connectors.dart`
    - a `SourceFactory` for `create()`'s wiring
    - a views extension
  - `cart_ui/stage.dart` (518 lines):
    - `ground_grid.dart`
    - `stage_arch.dart`
    - move `VolumeSlider` and `ContactShadow` out
  - `island_scene.dart` (625 lines): split into `island_look.dart` and `island_painters.dart`.
  - `sky_art.dart` (544 lines): split into `moon_art.dart` and `sun_arc.dart`.

## 4. Layering

- **Fixed:**
  - Every `Platform.isAndroid` check outside `head_unit/` is gone. The ones left are in `head_unit/resolver.dart` (host detection) and `units/mac_dev.dart` (`isMacOS`), which is where they belong.
  - QF readers moved under `head_unit/units/qf/`.
  - About's QF property read moved into `QfHeadUnit.platformIdentity`.
- **Rec (L):** `wifi/android_wifi.dart`, `map/android_location.dart` and `bluetooth/android_phone_bluetooth.dart` are Android-generic implementations that only unit classes construct. Consider `head_unit/units/android/`.
- **Rec (L):** `shell/top_bar_stats.dart:203` uses the tag `'MCU'` for the motor controller. That reads as the head unit's MCU next to the QF docs; consider "CTRL".
- **Rec (M):** `TideService.shared` (`tides/tide_service.dart:62`) is a process-wide singleton that DashController does not own. `follow(bus)` keeps a bus listener alive after the Tides UI is gone. Inject it the way `weather` is.
- **Rec (L):** `media_source` depends on Flutter only for `ValueNotifier`, while its sibling `location_source` is pure Dart. Either switch to a Stream plus a `current` getter, or document why it needs Flutter.
- **Fixed (doc):** the cart_core pubspec said it is "the only package that imports drivers". cart_ble imports `lester_protocol`/`lester_ble` for the transport.

## 5. Resource leaks and lifecycle (remaining)

- **K1 (H), Kotlin teardown:**
  - Give each stream channel a `dispose()` that runs its `onCancel` logic and nulls its handlers.
  - Keep the channels in MainActivity and dispose them in `cleanUpFlutterEngine`.
  - Watch for unregistering twice.
  - Must be tested on the K706.
- **P1 (M), `CartCore.stop()` without `start()`:** it returns early, so a created-but-never-started core never disposes its charger session, gate or sims. `VehicleBus.close()` is never called anywhere.
- **P2 (M), cart_ble transport:**
  - The three broadcast StreamControllers in `_DashTransport` (`charger_ble.dart:258`) are never closed.
  - `ChargerBle.dispose()` doesn't tear down `_transport`.
- **P5 (L), stop and close semantics differ:**
  - `NoLocationSource` never closes its controller.
  - `SimLocationSource.stop()` closes its stream, so a restart is silent.
  - `BodyLightsSource.stop()` doesn't stop its input, while `GpsBusSource.stop()` does.
  - `sqlite_store.dart:244` has `st.dispose()` outside a `finally`.
- **A3 (L), app-lifetime objects never disposed:**
  - `DashController.dispose` skips `chargerBle`.
  - The `http.Client`s in `main.dart` are never closed.
  - `add_phone_page.dart:37-46` mutates `_busy` without `setState`, and `didUpdateWidget` does not move its listener.
- **K4 (L), `QfPhoneChannel.startLog` (`:178`):** it never checks `READ_LOGS`. Without the permission, logcat quietly yields nothing.

## 6. Performance (remaining)

- **A1 (H):** see finding 2. The fix:
  - cache the history list keyed on session-set changes, not on `revision`;
  - throttle `summarizeNow` to about 30 s;
  - read samples off the UI isolate (`Isolate.run` with its own DB handle).
- **A4 (M):** parse `us_zip.csv` with `compute()`. Not done here because widget tests run under fake async; check the offline-map tests and goldens when doing it.
- **A5 (L):** `StatusBar.build` calls `o.stat.figure(context)` only to null-check it, then `TopBarFigure` builds it again (`status_bar.dart:82`, `top_bar_stats.dart:504`).
- **A6 (L):** `_MarksPainter` (`tides_app.dart:239`) sits beside the animated water without its own `RepaintBoundary`.
- **A7 (M):** `open()` notifies twice when leaving Home edit mode (`dash_controller.dart:318-333`), and theme building in `app.dart` depends on navigation notifications. Make the theme depend only on settings, lights and sky.

## 7. Error handling (remaining)

- **Fixed:**
  - `SessionLog.counts/summarizeNow` now log.
  - The Wi-Fi channel calls are handled.
  - The `AdbKeeper` channel call is handled.
  - The cart_core link-loss reason is logged.
- **Rec (L):** `weather_providers.dart:495-500` (`_optional`) and `:533` (marine zones) swallow errors. That is fine as a fallback, but add a `debugPrint`.
- **Rec (L):** `{type: unavailable}` events from `QfBluetoothChannel.kt:127` and `QfPhoneChannel.kt:87` match no `case` on the Dart side (`qf_media.dart`, `qf_phone_bluetooth.dart`). `link.value` (`QfBluetoothChannel.kt:108`) is never read.
- **Rec (L):** `charger_ble.dart:154` `debugPrint`s every BLE advertiser on every scan (kept on purpose, owner, 2026-10-18). Gate it behind a debug flag once the charger is settled.

## 8. Dead code and stale text

- **Fixed:**
  - Deleted `CartPanel`, `UnderGlow` and `ChargePortGlow` (no references anywhere).
  - Removed the M0/M1/M2/M6 milestone wording from comments and `UnsupportedError` text (`main.dart`, `cart_core.dart`, `lights.dart`, `settings.dart`, `apps_app.dart`).
- **Rec (L), test-only:** `PhaseTrack` (`gauges.dart:8`), `PackSlab` (`pack_slab.dart:11`), `isKnownZone` (`wall_clock.dart:64`).
- **Rec (L), unreferenced public members:**
  - `ExcarBusSource.activeFaults/activeAlarms`
  - `LineNoise.owner2026`
  - `VehicleBus.publishAll`
  - `limitReasons`
  - `MoonDay.altitudeAt`
  - `Syzygy.isFull`
  - `BoardInfo.noFastReadVar`
  - `directoryTableStore`
  - `kStatusNames`
  - `WeatherAlerts.acknowledgeAll`
  - Check the intent behind each before deleting.
- **Rec (L), stale comments:**
  - "Settings (parked only)" (`settings_app.dart`, SettingsPane doc) lists pages that no longer match: it is missing Wi-Fi, Bluetooth, Media and Sound.
  - "Battery (parked only)" (`battery_app.dart:14`) contradicts `dash_controller.dart` ("every app is available whether parked or moving"). The Control Center still has a parked-only concept for pages, so the owner should decide which is true.

## 9. Magic numbers (remaining, L)

- **Kotlin:**
  - `LocationChannel.kt:130` `10_000L` (maximum fix age) and `:150` `1000L`
  - `QfVolumeChannel.kt:145` default volume `12`, and `MAX = 32`, which Dart also hard-codes at `qf_media.dart:88` and `head_unit_volume.dart:25`
  - `QfPhoneChannel.kt:142,145` binder codes `512` and `2048`
  - `WifiChannel.kt:136` `29` (use `Build.VERSION_CODES.Q`)
  - `ScreenChannel.kt:40,51`: `0.01f` and `0.02f`, different floors for dim and set; the `0.02` floor is also in Dart `panel_brightness.dart`
  - `QfAudioChannel.kt:38-47` `12/24/4` (Dart has `kQfNibbleMax`/`kQfBalanceMax`)
- **Inconsistent log tags:**
  - `"CartDash"`
  - `cartdash.qf*`
  - `CartDashGps`
  - `AdbKeeper`
- **Packages:** the 1600 ms pulse period appears three times. Make it `kPulsePeriod` in tokens.
- **Fixed:** the top bar `56` (now `StatusBar.height`) and the K706 `Size(1280, 720)` (now `kHeadUnitSize`).

## 10. Units shown to the owner (Rec, user-visible)

- Cart temperatures are always shown in °C, ignoring the Weather °F setting:
  - `controller_app.dart:186`
  - `faults_page.dart:444`
  - `charging_app.dart:201,499`
  - `trip_views.dart:464`
  - `charge_views.dart:429`
- Spacing is inconsistent: "35°C" vs "35 °C".
- A single `tempText(c)` would fix both. This is the owner's call.

---

## Commits in this pass

All on top of `feature/live-data` 0ef068b. Each commit is separate. Commits marked (fix) change behaviour to fix a bug.

1. Export dir: one helper for mapping reports and recordings, no Platform check
2. HeadUnit: Android system pieces come from the unit, not Platform.isAndroid
3. Kotlin: one SysProps/HiddenServices/hasPackage instead of seven copies
4. AdbKeeper: queue at most one throttled retry (fix)
5. Drop stale milestone (M0/M1/M2/M6) wording from code and error text
6. main: look up the app support directory once
7. MainActivity: give Activity-free channels the application context
8. cart_ble: one NearbyDevice mapping for scan() and the transport's offer
9. cart_ble: a stopped scan no longer leaves scan() waiting forever (fix)
10. cart_core: log why the controller link was lost; fix pubspec claim
11. Charge wording: one 'Full in / Topping off' line and stage word
12. DashController: one attach list for start-up and source switches
13. applySources: dispose the new backend if the switch fails (fix)
14. DashApp: listen to the controller only (settings changes rebuilt twice)
15. cart_ui: delete unused CartPanel, UnderGlow and ChargePortGlow
16. Name the top bar height and head-unit size where they were literals
17. Wi-Fi: a refused channel call is logged, not an uncaught error (fix)
18. cart_log: log the two errors SessionLog swallowed silently
19. Offline maps: load the ZIP table once per page, and log a failure (fix)
20. About: the identity line comes from the HeadUnit (no ro.qf.* in UI)
21. Move the QF firmware's media, volume and phone readers under head_unit/units/qf
22. lint: sort directives and dart format the files touched in this pass
23. Split settings_app.dart (1237 lines) into part files per page

## Suggested next order

1. **Cheap and safe:**
   - the clock and date helpers;
   - the `untilText` renames;
   - the distance constants;
   - app ids and the `SettingsPage` enum;
   - the haversine consolidation;
   - the dead members in section 8;
   - the Kotlin magic numbers and log tags.
2. **Pure-move splits:** tides_app, weather_providers, car_stage, status_bar and the package files (section 3). Do them right after a rebase.
3. **Needs testing on the K706:**
   - K1 (channel teardown);
   - K2 (setprop and binder calls off the main thread);
   - K3 (volume latch).
4. **Needs design or owner input:**
   - A1 (session-log caching and an isolate);
   - A2 (DashController split);
   - the TideService injection;
   - P4 (one moon model);
   - the idle-charger wording;
   - the temperature unit.
