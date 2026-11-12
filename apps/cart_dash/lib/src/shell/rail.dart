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
        if (a.rail && (a.railWhen?.call(context) ?? true)) a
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
            // Five rail apps (Messages joins once a relay box is bound)
            // still leave the volume its room.
            padding: EdgeInsets.only(bottom: apps.length > 4 ? 6 : 10),
            child: _RailButton(
              key: Key('rail.${a.id}'),
              icon: a.icon,
              label: a.label,
              badge: a.badge?.call(context),
              selected: dash.currentApp == a.id,
              onTap: () => a.id == kSettingsAppId
                  ? context.dashRead.openSettings()
                  : context.dashRead.open(a.id),
            ),
          ),
        const SizedBox(height: 4),
        Container(width: 48, height: 1.5, color: p.line),
        const Spacer(),
        // Lighting and Messages join the rail once a relay box is bound;
        // the volume track gives them the room.
        _Volume(
            media: dash.media,
            track: switch (apps.length) {
              <= 4 => 170,
              5 => 140,
              _ => 84,
            }),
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
    this.badge,
  });

  final IconData icon;
  final String label;
  final Widget? badge;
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
          child: Stack(clipBehavior: Clip.none, children: [
            Center(
                child:
                    Icon(icon, size: 32, color: selected ? p.accent : p.text)),
            if (badge != null) Positioned(top: 2, right: 0, child: badge!),
          ]),
        ),
      ),
    );
  }
}

class _Volume extends StatelessWidget {
  const _Volume({required this.media, this.track = 170});
  final MediaSource media;

  /// The volume track's height: shorter as relay apps join the rail.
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
