import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';
import 'package:media_source/media_source.dart';

import '../dash_controller.dart';

/// The right icon rail (96 px): the rail apps in registry order (Home,
/// Media, Apps, Settings), a separator, and the head unit's volume. The
/// Settings gear is locked on, so the owner can always get back.
class Rail extends StatelessWidget {
  const Rail({super.key});

  static const double width = 96;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final dash = context.dash;
    final apps = [
      for (final a in dash.registry.enabled)
        if (a.rail || (a.railIf?.call(context) ?? false)) a
    ];
    return Container(
      width: width,
      margin: const EdgeInsets.only(bottom: 20),
      decoration: BoxDecoration(
        border: Border(left: BorderSide(color: p.line, width: 1.5)),
      ),
      child: Column(children: [
        const SizedBox(height: 8),
        for (final a in apps)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _RailButton(
              key: Key('rail.${a.id}'),
              icon: a.icon,
              label: a.label,
              selected: dash.currentApp == a.id,
              onTap: () => a.id == kSettingsAppId
                  ? context.dashRead.openSettings()
                  : context.dashRead.open(a.id),
            ),
          ),
        const SizedBox(height: 4),
        Container(width: 48, height: 1.5, color: p.line),
        const Spacer(),
        // A fifth rail app (Lighting, once a relay box is bound) takes room
        // from the volume track.
        _Volume(media: dash.media, track: apps.length > 4 ? 140 : 170),
      ]),
    );
  }
}

class _RailButton extends StatelessWidget {
  const _RailButton({
    super.key,
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          width: 64,
          height: 64,
          decoration: BoxDecoration(
            color: selected ? p.surface : null,
            borderRadius: BorderRadius.circular(CartMetrics.tileRadius),
          ),
          child: Icon(icon, size: 32, color: selected ? p.accent : p.text),
        ),
      ),
    );
  }
}

class _Volume extends StatelessWidget {
  const _Volume({required this.media, this.track = 170});
  final MediaSource media;
  final double track;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return ValueListenableBuilder<MediaState>(
      valueListenable: media.state,
      builder: (context, s, _) => Column(children: [
        VolumeSlider(
          key: const Key('rail.volume'),
          value: s.volume,
          max: media.maxVolume,
          muted: s.muted,
          trackHeight: track,
          onChanged: media.setVolume,
        ),
        const SizedBox(height: 6),
        Semantics(
          button: true,
          label: s.muted ? 'Unmute' : 'Mute',
          child: GestureDetector(
            key: const Key('rail.mute'),
            behavior: HitTestBehavior.opaque,
            onTap: media.toggleMute,
            child: SizedBox(
              width: 64,
              height: 64,
              child: Icon(
                  s.muted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
                  size: 30,
                  color: s.muted ? p.textFaint : p.text),
            ),
          ),
        ),
      ]),
    );
  }
}
