import 'package:flutter/material.dart';

import 'registry.dart';
import 'screens/apps_screen.dart';
import 'screens/battery_screen.dart';
import 'screens/charging_screen.dart';
import 'screens/drive_screen.dart';
import 'screens/faults_screen.dart';
import 'screens/settings_screen.dart';

/// Built-in apps, registered through the same registry mini apps will use.
/// Default dock order: Drive, Charging, Battery, Faults, Apps, Settings.
/// Battery, Faults, Apps and Settings scroll and use small text, so they are
/// hidden while moving (spec 7.1).
List<AppEntry> builtInApps() => [
      AppEntry(
          id: 'builtin.drive',
          label: 'Drive',
          icon: Icons.speed_rounded,
          builder: (_) => const DriveScreen()),
      AppEntry(
          id: 'builtin.charging',
          label: 'Charging',
          icon: Icons.bolt_rounded,
          builder: (_) => const ChargingScreen()),
      AppEntry(
          id: 'builtin.battery',
          label: 'Battery',
          icon: Icons.battery_std_rounded,
          showWhileMoving: false,
          builder: (_) => const BatteryScreen()),
      AppEntry(
          id: 'builtin.faults',
          label: 'Faults',
          icon: Icons.report_gmailerrorred_rounded,
          showWhileMoving: false,
          builder: (_) => const FaultsScreen()),
      AppEntry(
          id: 'builtin.apps',
          label: 'Apps',
          icon: Icons.apps_rounded,
          locked: true,
          showWhileMoving: false,
          builder: (_) => const AppsScreen()),
      AppEntry(
          id: 'builtin.settings',
          label: 'Settings',
          icon: Icons.settings_rounded,
          locked: true,
          showWhileMoving: false,
          builder: (_) => const SettingsScreen()),
    ];
