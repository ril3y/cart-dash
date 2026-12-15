import 'dart:async';

import 'package:cart_core/cart_core.dart' show AccessoryHold, Keys;
import 'package:flutter/material.dart';
import 'package:media_source/media_source.dart';

import '../backend.dart';
import '../bus_model.dart';
import '../charge_stage.dart';
import '../dash_controller.dart';
import '../head_unit/audio/sound_page.dart' show kSoundAppId;
import '../head_unit/audio/sound_profile.dart';
import '../settings.dart';
import 'notice_route.dart';
import 'panel_brightness.dart';

/// One quick tile: its state, what a tap does and the page a long-press
/// opens (docs/specs/2026-10-26-control-center.md, "Quick tiles").
class ControlTile {
  const ControlTile({
    required this.id,
    required this.icon,
    required this.label,
    required this.state,
    this.active = false,
    this.onTap,
    this.page,
    this.whileMoving = false,
    this.onHoldStart,
    this.onHoldEnd,
  });

  /// `wifi`, `phone`, `daynight`, `theme`, `dim`, `sound`, `mute`,
  /// `charger`, `gps`, `settings` (keys `control.tile.<id>`).
  final String id;
  final IconData icon;
  final String label;

  /// The second line: the network, the phone, "Auto"...
  final String state;

  /// Drawn lit (connected, muted, charging...).
  final bool active;

  /// The tap's action; null = the tap opens [page] (a tile that only shows
  /// something, like Wi-Fi or GPS).
  final VoidCallback? onTap;

  /// A [NoticeRoute] the long-press opens (null: the long-press does what
  /// the tap does).
  final String? page;

  /// Works while moving (Dim, Mute, All lights off; every other tile is
  /// parked only).
  final bool whileMoving;

  /// While moving, a hold instead of a tap ([onHoldEnd] gets whether the
  /// finger slid off): All lights off.
  final VoidCallback? onHoldStart;
  final void Function({required bool cancelled})? onHoldEnd;
}

/// The tiles this unit has, in the spec's order. A capability the unit
/// lacks has no tile: no Wi-Fi source, no phone (media) source, no sound
/// shaping, no Charging app, no GPS.
List<ControlTile> controlTiles({
  required DashController dash,
  required BusModel bus,
  BrightnessDimmer? dimmer,
}) {
  final s = dash.settings;
  final media = dash.media;
  final hasMedia = media is! NoMediaSource;
  final wifi = dash.wifi?.state.value;
  final phone = hasMedia ? media.state.value.source : null;
  final soundApp = dash.sound != null && dash.registry.isEnabled(kSoundAppId);
  final charger = dash.backend.deviceFor(DashDeviceRole.charger);
  final charging = dash.backend.hasChargerLink
      ? bus.flag(Keys.chargerCharging) ?? false
      : !bus.stale(Keys.batteryState) &&
          bus.text(Keys.batteryState) == 'charging';
  final gpsFix = bus.flag(Keys.gpsFix);
  final acc = bus.number(Keys.gpsAccuracyM);
  return [
    if (wifi != null)
      ControlTile(
        id: 'wifi',
        icon: wifi.enabled ? Icons.wifi_rounded : Icons.wifi_off_rounded,
        label: 'Wi-Fi',
        state: !wifi.enabled
            ? 'Off'
            : wifi.connecting != null
                ? 'Joining…'
                : wifi.ssid ?? 'Not connected',
        active: wifi.connected,
        page: NoticeRoute.settings('wifi'),
      ),
    if (hasMedia)
      ControlTile(
        id: 'phone',
        icon: phone == null
            ? Icons.add_to_home_screen_rounded
            : Icons.smartphone_rounded,
        label: 'Phone',
        state: phone?.name ?? 'Add phone',
        active: phone != null,
        page: NoticeRoute.settings('bluetooth'),
      ),
    ControlTile(
      id: 'daynight',
      icon: switch (s.theme) {
        ThemeChoice.auto => Icons.brightness_auto_rounded,
        ThemeChoice.day => Icons.light_mode_rounded,
        ThemeChoice.night => Icons.dark_mode_rounded,
      },
      label: 'Day/Night',
      state: switch (s.theme) {
        ThemeChoice.auto => 'Auto',
        ThemeChoice.day => 'Day',
        ThemeChoice.night => 'Night',
      },
      onTap: () => s.theme =
          ThemeChoice.values[(s.theme.index + 1) % ThemeChoice.values.length],
      page: NoticeRoute.settings('display'),
    ),
    ControlTile(
      id: 'theme',
      icon: Icons.palette_rounded,
      label: 'Theme',
      state: s.themePack.name,
      onTap: () {
        final all = s.themes.all;
        final i = all.indexWhere((t) => t.id == s.themePack.id);
        s.themePack = all[(i + 1) % all.length];
      },
      page: NoticeRoute.settings('display'),
    ),
    // The backlight at its lowest and back (not the screen saver). Like
    // the brightness slider, it works while moving.
    if (dimmer != null)
      ControlTile(
        id: 'dim',
        icon: dimmer.dimmed.value
            ? Icons.brightness_low_rounded
            : Icons.brightness_6_rounded,
        label: 'Dim',
        state: dimmer.dimmed.value ? 'On' : 'Off',
        active: dimmer.dimmed.value,
        onTap: dimmer.toggleDim,
        page: NoticeRoute.settings('display'),
        whileMoving: true,
      ),
    if (dash.sound != null)
      ControlTile(
        id: 'sound',
        icon: Icons.graphic_eq_rounded,
        label: 'Sound',
        state: s.soundProfile.preset,
        onTap: () {
          final i =
              kSoundPresets.indexWhere((x) => x.name == s.soundProfile.preset);
          s.soundProfile = s.soundProfile
              .withPreset(kSoundPresets[(i + 1) % kSoundPresets.length]);
        },
        page: soundApp ? NoticeRoute.app(kSoundAppId) : null,
      ),
    if (hasMedia)
      ControlTile(
        id: 'mute',
        icon: media.state.value.muted
            ? Icons.volume_off_rounded
            : Icons.volume_up_rounded,
        label: 'Mute',
        state: media.state.value.muted ? 'Muted' : 'Sound on',
        active: media.state.value.muted,
        onTap: media.toggleMute,
        page: soundApp
            ? NoticeRoute.app(kSoundAppId)
            : NoticeRoute.app(kMediaAppId),
        whileMoving: true,
      ),
    if (dash.registry.isEnabled(kChargingAppId) &&
        charger?.state != DashDeviceState.absent)
      ControlTile(
        id: 'charger',
        icon: Icons.ev_station_rounded,
        label: 'Charger',
        state: charger?.state == DashDeviceState.unsupported
            ? 'Unsupported'
            : chargerTileState(bus),
        active: charging,
        page: NoticeRoute.app(kChargingAppId),
      ),
    if (gpsFix != null)
      ControlTile(
        id: 'gps',
        icon: gpsFix ? Icons.gps_fixed_rounded : Icons.gps_off_rounded,
        label: 'GPS',
        state: !gpsFix || bus.stale(Keys.gpsFix)
            ? 'No fix'
            : acc == null
                ? 'Fix'
                : '±${acc.round()} m',
        active: gpsFix && !bus.stale(Keys.gpsFix),
        page: NoticeRoute.app('builtin.map'),
      ),
    // All lights off (relay spec §8): a tap parked, a hold moving.
    if (dash.relayStatus.mode != 'off') _lightsOffTile(dash),
    ControlTile(
      id: 'settings',
      icon: Icons.settings_rounded,
      label: 'Settings',
      state: 'All',
      page: NoticeRoute.settings(),
    ),
  ];
}

ControlTile _lightsOffTile(DashController dash) {
  final action = dash.lightsOff;
  final blocked = action.blockedReason;
  final hold = action.needsHold;
  AccessoryHold? pending;
  return ControlTile(
    id: 'lightsoff',
    icon: Icons.lightbulb_outline_rounded,
    label: 'All lights off',
    state: blocked ?? action.lastMessage ?? (hold ? 'Hold' : 'Tap'),
    onTap: blocked != null || hold ? null : () => unawaited(action.tap()),
    onHoldStart:
        blocked != null || !hold ? null : () => pending = action.beginHold(),
    onHoldEnd: ({required bool cancelled}) {
      final h = pending;
      pending = null;
      if (h != null && !cancelled) unawaited(action.releaseHold(h));
    },
    page: NoticeRoute.app(kLightingAppId),
    whileMoving: true,
  );
}

/// The charger tile's line: the stage while charging, else the link.
String chargerTileState(BusModel bus) {
  final stage = bus.text(Keys.chargerStage);
  if (bus.flag(Keys.chargerCharging) ?? false) {
    return postChargeLine(stage) ??
        (stage == null || stage.isEmpty || stage == 'idle'
            ? 'Charging'
            : stageWord(stage));
  }
  if (bus.flag(Keys.chargerOtherClient) ?? false) return 'On phone';
  return switch (bus.text(Keys.chargerLink)) {
    'ready' =>
      (bus.flag(Keys.chargerAcPresent) ?? false) ? 'Plugged in' : 'Idle',
    'connecting' || 'reconnecting' => 'Connecting',
    'released' => 'Released',
    _ => 'No charger',
  };
}
