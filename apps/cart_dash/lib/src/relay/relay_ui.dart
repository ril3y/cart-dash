import 'package:cart_core/cart_core.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

/// The relay box's own icon (status bar, notices, Settings).
const IconData kRelayBoxIcon = Icons.settings_input_component_rounded;

/// The icon for an accessory's `icon` name from the map.
Widget accessoryIcon(String name, {double size = 36, Color? color}) =>
    switch (name) {
      'low_beam' || 'headlight' => HeadlampIcon(size: size, color: color),
      'high_beam' => HighBeamIcon(size: size, color: color),
      'running' => RunningLightsIcon(size: size * .8, color: color),
      _ => Icon(
          switch (name) {
            'strip' => Icons.wb_iridescent_rounded,
            'rope' => Icons.gesture_rounded,
            'underglow' => Icons.blur_on_rounded,
            'fan' => Icons.air_rounded,
            'horn' => Icons.campaign_rounded,
            'garage' => Icons.garage_rounded,
            'light' => Icons.lightbulb_outline_rounded,
            _ => Icons.power_settings_new_rounded,
          },
          size: size,
          color: color),
    };

/// Icon names the map editor offers.
const List<String> kAccessoryIcons = [
  'low_beam',
  'high_beam',
  'running',
  'rope',
  'strip',
  'underglow',
  'light',
  'fan',
  'horn',
  'garage',
  'switch',
];

/// How the relay box is doing, for the status-bar glyph (spec §8): green
/// when READY, amber while reconnecting or yielded, red when absent for
/// more than [kRelayRedAfter], on the wrong box, misconfigured, or with BLE
/// open and no PIN. Null = no glyph (no box bound, or the relay box off).
enum RelayGlyphTone { ok, wait, alarm }

const Duration kRelayRedAfter = Duration(seconds: 10);

RelayGlyphTone? relayGlyphTone(RelayStatus s, Signal? link, DateTime now) {
  if (s.mode == 'off' || s.binding == null) return null;
  if (s.bleOpen || s.unknownControllers.isNotEmpty) return RelayGlyphTone.alarm;
  return switch (link?.asString ?? s.link) {
    'ready' => RelayGlyphTone.ok,
    'yielded' => RelayGlyphTone.wait,
    'wrong_box' || 'misconfigured' => RelayGlyphTone.alarm,
    'offline' => link != null && now.difference(link.timestamp) > kRelayRedAfter
        ? RelayGlyphTone.alarm
        : RelayGlyphTone.wait,
    _ => null,
  };
}

/// A one-line reason for the Lighting header while the box cannot be used;
/// [detail] is the transport's own reason ("No USB host: ...").
String? relayHeadline(String? link, {String? detail}) => switch (link) {
      'offline' when detail?.startsWith('No USB host') ?? false =>
        "No USB host: the head unit's USB port is not in host mode. Dash "
            'switch still works.',
      'offline' => 'Relay box offline. Dash switch still works for headlights.',
      'yielded' => 'Another device has the relay box',
      'unbound' => 'New relay box found: bind it in Settings › Relay box',
      'wrong_box' => "Not this cart's relay box: nothing is switched",
      'misconfigured' => 'Some channels are not on this box',
      _ => null,
    };
