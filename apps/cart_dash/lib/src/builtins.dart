import 'package:flutter/material.dart';

import 'apps/apps_app.dart';
import 'apps/battery_app.dart';
import 'apps/charging_app.dart';
import 'apps/controller_app.dart';
import 'apps/home_app.dart';
import 'apps/lighting_app.dart';
import 'apps/map_app.dart';
import 'apps/media_app.dart';
import 'apps/settings_app.dart';
import 'apps/sun_widget.dart';
import 'apps/tides_app.dart';
import 'apps/trip_app.dart';
import 'apps/trips_app.dart';
import 'apps/weather_app.dart';
import 'apps/weather_widgets.dart';
import 'dash_controller.dart';
import 'head_unit/audio/sound_page.dart';
import 'messages/messages_app.dart';
import 'messages/messages_rail.dart';
import 'messages/messages_widget.dart';
import 'registry.dart';
import 'shell/top_bar_stats.dart';
import 'widgets/home_layout.dart';
import 'widgets/widget_spec.dart';

/// Built-in apps, registered through the same API mini apps will use.
/// Default order (rail and Apps drawer): Home, Media, Map, Charging, Battery,
/// Trips, Controller, Lighting, Tides, Weather, Apps, Settings, Sound. Home
/// shows the owner's widgets ([defaultHomeLayout] on first run); Lighting
/// offers its toggles (not on Home by default); Settings has none.
/// The data-rich apps open full width (`focus: true`, the focus layout);
/// Home, Lighting and Apps keep the car stage beside them.
List<AppEntry> builtInApps() => [
      AppEntry(
        id: 'builtin.home',
        label: 'Home',
        icon: Icons.home_rounded,
        rail: true,
        locked: true,
        pane: (_) => const HomePane(),
      ),
      AppEntry(
        id: 'builtin.media',
        label: 'Media',
        focus: true,
        icon: Icons.play_circle_outline_rounded,
        rail: true,
        pane: (_) => const MediaPane(),
        widgets: [
          WidgetSpec(
            id: 'builtin.media.nowplaying',
            title: 'Now playing',
            spans: const [GridSpan.small, GridSpan.wide, GridSpan.large],
            defaultSpan: GridSpan.wide,
            builder: (_, span) => switch (span) {
              GridSpan.small => const MediaSmallWidget(),
              GridSpan.large => const MediaLargeWidget(),
              _ => const MediaTile(),
            },
          ),
        ],
        status: mediaStatus,
      ),
      AppEntry(
        id: 'builtin.map',
        label: 'Map',
        focus: true,
        icon: Icons.map_outlined,
        topBarStats: skyStats,
        pane: (_) => const MapPane(),
        widgets: [
          WidgetSpec(
            id: 'builtin.map.mini',
            title: 'Mini map',
            // Any shape: the map just fills it.
            spans: const [
              GridSpan.small,
              GridSpan.wide,
              GridSpan.tall,
              GridSpan.large,
              GridSpan(1, 3),
              GridSpan.full,
            ],
            builder: (_, __) => const MapTile(),
          ),
          // The sun and moon here: they come from where the cart is, and
          // tapping opens the Map.
          WidgetSpec(
            id: 'builtin.map.sun',
            title: 'Sun and moon',
            spans: const [GridSpan.small, GridSpan.wide, GridSpan.large],
            defaultSpan: GridSpan.wide,
            builder: (_, span) => SunWidget(span: span),
          ),
        ],
        status: mapStatus,
      ),
      AppEntry(
        id: 'builtin.charging',
        label: 'Charging',
        focus: true,
        fullScreen: true,
        icon: Icons.ev_station_rounded,
        // The status bar's charger-link icon opens Connection.
        topBarStats: chargingStats,
        pane: (c) =>
            ChargingPane(connection: c.dashRead.section == 'connection'),
        widgets: [
          WidgetSpec(
            id: 'builtin.charging.status',
            title: 'Charge status',
            spans: _readout,
            builder: (_, span) => ChargingWidget(span: span),
          ),
        ],
      ),
      AppEntry(
        id: 'builtin.battery',
        label: 'Battery',
        focus: true,
        icon: Icons.battery_5_bar_rounded,
        topBarStats: batteryStats,
        pane: (_) => const BatteryPane(),
        widgets: [
          WidgetSpec(
            id: 'builtin.battery.health',
            title: 'Battery health',
            spans: _readout,
            builder: (_, span) => BatteryWidget(span: span),
          ),
        ],
      ),
      AppEntry(
        id: 'builtin.trip',
        label: 'Trips',
        focus: true,
        icon: Icons.route_rounded,
        topBarStats: tripStats,
        pane: (_) => const TripsPane(),
        widgets: [
          WidgetSpec(
            id: 'builtin.trip.summary',
            title: 'This drive',
            spans: _readout,
            builder: (_, span) => TripWidget(span: span),
          ),
        ],
      ),
      AppEntry(
        id: 'builtin.controller',
        label: 'Controller',
        focus: true,
        icon: Icons.developer_board_rounded,
        // The status bar links to a tab by name (`info`, `power`).
        topBarStats: controllerStats,
        pane: (c) => ControllerPane(
            initialTab: ControllerTab.values.asNameMap()[c.dashRead.section] ??
                ControllerTab.live),
        widgets: [
          WidgetSpec(
            id: 'builtin.controller.power',
            title: 'Pack power',
            spans: _readout,
            builder: (_, span) => ControllerPowerWidget(span: span),
          ),
        ],
      ),
      AppEntry(
        id: kLightingAppId,
        label: 'Lighting',
        icon: Icons.lightbulb_outline_rounded,
        // On the rail once a relay box is bound; the Apps grid otherwise.
        rail: true,
        railWhen: (c) => c.dash.relayStatus.binding != null,
        pane: (_) => const LightingPane(),
        widgets: [
          // Comfort toggles only; the host hands it the accessory port
          // restricted to the Home-widget surface. Every size: the toggles
          // fill a grid that fits it.
          WidgetSpec(
            id: 'builtin.lighting.toggles',
            title: 'Lighting',
            spans: const [
              GridSpan.small,
              GridSpan.wide,
              GridSpan.tall,
              GridSpan.large,
              GridSpan(1, 3),
              GridSpan.full,
            ],
            defaultSpan: GridSpan.wide,
            builder: (_, span) =>
                LightingWidgetHost(child: LightingWidget(span: span)),
          ),
        ],
      ),
      AppEntry(
        id: 'builtin.tides',
        label: 'Tides',
        focus: true,
        icon: Icons.waves_rounded,
        topBarStats: tideStats,
        pane: (_) => const TidesPane(),
        widgets: [
          WidgetSpec(
            id: 'builtin.tides.now',
            title: 'Tides',
            spans: const [GridSpan.small, GridSpan.wide, GridSpan.large],
            defaultSpan: GridSpan.wide,
            builder: (_, span) => TidesWidget(span: span),
          ),
        ],
      ),
      AppEntry(
        id: kWeatherAppId,
        label: 'Weather',
        focus: true,
        icon: Icons.wb_cloudy_outlined,
        topBarStats: weatherStats,
        pane: (_) => const WeatherPane(),
        widgets: [
          WidgetSpec(
            id: 'builtin.weather.now',
            title: 'Weather',
            spans: const [GridSpan.small, GridSpan.wide, GridSpan.large],
            defaultSpan: GridSpan.wide,
            builder: (_, span) => WeatherWidget(span: span),
          ),
        ],
      ),
      // The cart's mesh radio (the relay box): on the rail with its unread
      // badge once a box is bound (docs/specs/2026-10-27-messages-app.md).
      AppEntry(
        id: kMessagesAppId,
        label: 'Messages',
        focus: true,
        icon: Icons.chat_bubble_outline_rounded,
        rail: true,
        railWhen: messagesOnRail,
        badge: messagesBadge,
        pane: (_) => const MessagesPane(),
        widgets: [
          WidgetSpec(
            id: 'builtin.messages.summary',
            title: 'Messages',
            spans: const [
              GridSpan.small,
              GridSpan.wide,
              GridSpan.tall,
              GridSpan.large
            ],
            defaultSpan: GridSpan.wide,
            builder: (_, span) =>
                MessagesWidgetHost(child: MessagesWidget(span: span)),
          ),
        ],
      ),
      AppEntry(
        id: 'builtin.apps',
        label: 'Apps',
        icon: Icons.apps_rounded,
        rail: true,
        locked: true,
        pane: (_) => const AppsPane(),
      ),
      AppEntry(
        id: 'builtin.settings',
        label: 'Settings',
        focus: true,
        icon: Icons.settings_outlined,
        rail: true,
        locked: true,
        pane: (_) => const SettingsPane(),
      ),
      // The head unit's sound (EQ, balance/fader, loudness), last: an
      // owner's saved order puts a new built-in last anyway. Listed only
      // when the unit has `audio()` (Apps hides it otherwise; Media and
      // Settings link to it the same way). Full width: SoundPane switches
      // to its wide layout from [kSoundWideFrom].
      AppEntry(
        id: kSoundAppId,
        label: 'Sound',
        focus: true,
        icon: Icons.graphic_eq_rounded,
        pane: (_) => const SoundPane(),
      ),
    ];

/// The spans a one-figure read-out offers: one cell, or the figure plus its
/// detail beside it (wide) or under it (tall).
const _readout = [GridSpan.small, GridSpan.wide, GridSpan.tall];

/// Home on first run: one page, Media across the top, then two rows of two.
List<Placement> defaultHomeLayout() => const [
      Placement('builtin.media.nowplaying', span: GridSpan.wide),
      Placement('builtin.map.mini', row: 1),
      Placement('builtin.charging.status', row: 1, col: 1),
      Placement('builtin.battery.health', row: 2),
      Placement('builtin.trip.summary', row: 2, col: 1),
    ];
