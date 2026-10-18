import 'package:flutter/material.dart';

import 'apps/apps_app.dart';
import 'apps/battery_app.dart';
import 'apps/charging_app.dart';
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
/// Default order: Home, Media, Map, Charging, Battery, Trip, Lighting, Apps,
/// Settings (Home tiles and the rail follow it). Settings has no Home tile:
/// its gear is always on the rail. The Home tiles are Media, Map, Charging,
/// Battery, Trip, Lighting and any registered apps (paged with dots).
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
        homeTile: HomeTile(wide: true, builder: (_) => const MediaTile()),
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
        homeTile: HomeTile(builder: (_) => const MapTile()),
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
        homeTile: const HomeTile(subtitle: chargingSubtitle),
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
        homeTile: const HomeTile(),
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
        homeTile: const HomeTile(subtitle: tripSubtitle),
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
        id: 'builtin.lighting',
        label: 'Lighting',
        icon: Icons.lightbulb_outline_rounded,
        pane: (_) => const LightingPane(),
        homeTile: const HomeTile(),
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
