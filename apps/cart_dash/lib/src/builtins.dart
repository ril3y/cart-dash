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
        status: mediaStatus,
      ),
      AppEntry(
        id: 'builtin.map',
        label: 'Map',
        icon: Icons.map_outlined,
        pane: (_) => const MapPane(),
        homeTile: HomeTile(builder: (_) => const MapTile()),
        status: mapStatus,
      ),
      AppEntry(
        id: 'builtin.charging',
        label: 'Charging',
        icon: Icons.ev_station_rounded,
        pane: (_) => const ChargingPane(),
        homeTile: const HomeTile(subtitle: chargingSubtitle),
      ),
      AppEntry(
        id: 'builtin.battery',
        label: 'Battery',
        icon: Icons.battery_5_bar_rounded,
        pane: (_) => const BatteryPane(),
        homeTile: const HomeTile(),
      ),
      AppEntry(
        id: 'builtin.trip',
        label: 'Trip',
        icon: Icons.route_rounded,
        pane: (_) => const TripPane(),
        homeTile: const HomeTile(subtitle: tripSubtitle),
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
