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
import 'apps/trip_app.dart';
import 'registry.dart';
import 'widgets/home_layout.dart';
import 'widgets/widget_spec.dart';

/// Built-in apps, registered through the same API mini apps will use.
/// Default order (rail and Apps drawer): Home, Media, Map, Charging, Battery,
/// Trip, Controller, Lighting, Apps, Settings. Home shows the owner's widgets
/// ([defaultHomeLayout] on first run); Lighting and Settings have none.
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
        icon: Icons.play_circle_outline_rounded,
        rail: true,
        pane: (_) => const MediaPane(),
        widgets: [
          WidgetSpec(
            id: 'builtin.media.nowplaying',
            title: 'Now playing',
            sizes: const {WidgetSize.small, WidgetSize.wide},
            defaultSize: WidgetSize.wide,
            builder: (_, size) => size == WidgetSize.wide
                ? const MediaTile()
                : const MediaSmallWidget(),
          ),
        ],
        status: mediaStatus,
      ),
      AppEntry(
        id: 'builtin.map',
        label: 'Map',
        icon: Icons.map_outlined,
        pane: (_) => const MapPane(),
        widgets: [
          WidgetSpec(
            id: 'builtin.map.mini',
            title: 'Mini map',
            sizes: const {WidgetSize.small, WidgetSize.wide},
            builder: (_, __) => const MapTile(),
          ),
        ],
        status: mapStatus,
      ),
      AppEntry(
        id: 'builtin.charging',
        label: 'Charging',
        icon: Icons.ev_station_rounded,
        pane: (_) => const ChargingPane(),
        widgets: [
          WidgetSpec(
            id: 'builtin.charging.status',
            title: 'Charge status',
            sizes: const {WidgetSize.small, WidgetSize.wide},
            builder: (_, size) => ChargingWidget(size: size),
          ),
        ],
      ),
      AppEntry(
        id: 'builtin.battery',
        label: 'Battery',
        icon: Icons.battery_5_bar_rounded,
        pane: (_) => const BatteryPane(),
        widgets: [
          WidgetSpec(
            id: 'builtin.battery.health',
            title: 'Battery health',
            sizes: const {WidgetSize.small, WidgetSize.wide},
            builder: (_, size) => BatteryWidget(size: size),
          ),
        ],
      ),
      AppEntry(
        id: 'builtin.trip',
        label: 'Trip',
        icon: Icons.route_rounded,
        pane: (_) => const TripPane(),
        widgets: [
          WidgetSpec(
            id: 'builtin.trip.summary',
            title: 'This drive',
            sizes: const {WidgetSize.small, WidgetSize.wide},
            builder: (_, size) => TripWidget(size: size),
          ),
        ],
      ),
      AppEntry(
        id: 'builtin.controller',
        label: 'Controller',
        icon: Icons.developer_board_rounded,
        pane: (_) => const ControllerPane(),
        widgets: [
          WidgetSpec(
            id: 'builtin.controller.power',
            title: 'Pack power',
            sizes: const {WidgetSize.small, WidgetSize.wide},
            builder: (_, size) => ControllerPowerWidget(size: size),
          ),
        ],
      ),
      AppEntry(
        id: 'builtin.lighting',
        label: 'Lighting',
        icon: Icons.lightbulb_outline_rounded,
        pane: (_) => const LightingPane(),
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
        icon: Icons.settings_outlined,
        rail: true,
        locked: true,
        pane: (_) => const SettingsPane(),
      ),
    ];

/// Home on first run: today's first page.
List<Placement> defaultHomeLayout() => const [
      Placement('builtin.media.nowplaying', WidgetSize.wide),
      Placement('builtin.map.mini', WidgetSize.small),
      Placement('builtin.charging.status', WidgetSize.small),
      Placement('builtin.battery.health', WidgetSize.small),
      Placement('builtin.trip.summary', WidgetSize.small),
    ];
