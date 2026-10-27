import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';
import 'package:media_source/media_source.dart';

import '../dash_controller.dart';
import '../head_unit/audio/sound_page.dart' show kSoundAppId;
import '../shell/pane.dart';

/// Rebuilds on every media change.
class _Media extends StatelessWidget {
  const _Media({required this.builder});
  final Widget Function(BuildContext context, MediaSource m, MediaState s)
      builder;

  @override
  Widget build(BuildContext context) {
    final m = context.dash.media;
    return ValueListenableBuilder<MediaState>(
      valueListenable: m.state,
      builder: (context, s, _) => builder(context, m, s),
    );
  }
}

/// Cover art: the album cover when the opt-in online lookup has one
/// (Settings › Media), else a gradient placeholder from the track.
class AlbumArt extends StatelessWidget {
  const AlbumArt({super.key, required this.track, required this.size});
  final MediaTrack? track;
  final double size;

  @override
  Widget build(BuildContext context) {
    final art = context.dash.albumArt;
    if (art == null) return _placeholder(context);
    return ListenableBuilder(
      listenable: art,
      builder: (context, _) {
        final bytes = art.artFor(track);
        if (bytes == null) return _placeholder(context);
        return ClipRRect(
          key: const Key('media.art.cover'),
          borderRadius: BorderRadius.circular(size * .1),
          child: Image.memory(bytes,
              width: size,
              height: size,
              fit: BoxFit.cover,
              gaplessPlayback: true,
              errorBuilder: (context, _, __) => _placeholder(context)),
        );
      },
    );
  }

  Widget _placeholder(BuildContext context) {
    final p = context.palette;
    final (a, b) =
        track?.artColors ?? (p.surfaceHigh.toARGB32(), p.line.toARGB32());
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(size * .1),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(a), Color(b)],
        ),
      ),
      child: Icon(Icons.music_note_rounded,
          size: size * .38, color: Colors.white.withValues(alpha: .55)),
    );
  }
}

class _Progress extends StatelessWidget {
  const _Progress({required this.value});
  final double value;
  static const double height = 4;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Container(
      height: height,
      decoration: BoxDecoration(
          color: p.line, borderRadius: BorderRadius.circular(height)),
      alignment: Alignment.centerLeft,
      child: FractionallySizedBox(
        widthFactor: value,
        heightFactor: 1,
        child: Container(
          decoration: BoxDecoration(
              color: p.text, borderRadius: BorderRadius.circular(height)),
        ),
      ),
    );
  }
}

/// Previous / play-pause / next. [size] is the touch target (>= 56; 64+
/// in panes).
class Transport extends StatelessWidget {
  const Transport(
      {super.key,
      required this.media,
      required this.state,
      this.size = 64,
      this.keyPrefix = 'media',
      this.playOnly = false});
  final MediaSource media;
  final MediaState state;
  final double size;
  final String keyPrefix;

  /// Only play/pause (the small Home widget).
  final bool playOnly;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    Widget button(String key, IconData icon, String label, VoidCallback onTap,
            {bool primary = false}) =>
        Semantics(
          button: true,
          label: label,
          child: GestureDetector(
            key: Key('$keyPrefix.$key'),
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: SizedBox(
              width: size,
              height: size,
              child: Center(
                child: Container(
                  width: primary ? size * .86 : size,
                  height: primary ? size * .86 : size,
                  decoration: primary
                      ? BoxDecoration(color: p.text, shape: BoxShape.circle)
                      : null,
                  child: Icon(icon,
                      size: size * (primary ? .5 : .52),
                      color: primary ? p.background : p.text),
                ),
              ),
            ),
          ),
        );
    final play = button(
        'play',
        state.playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
        state.playing ? 'Pause' : 'Play',
        media.togglePlay,
        primary: true);
    if (playOnly) return play;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      button('prev', Icons.skip_previous_rounded, 'Previous', media.previous),
      SizedBox(width: size * .2),
      play,
      SizedBox(width: size * .2),
      button('next', Icons.skip_next_rounded, 'Next', media.next),
    ]);
  }
}

String _subtitle(MediaState s) {
  final t = s.track;
  final phone = s.source?.name;
  if (t == null) {
    if (phone == null) return 'No phone connected';
    // Audio before the phone has named the track (it only does on a
    // change).
    return s.playing ? 'Playing from $phone' : 'Nothing playing';
  }
  return [if (t.artist.isNotEmpty) t.artist, if (phone != null) phone]
      .join(' · ');
}

/// Progress only for a track whose length is known.
bool _timed(MediaState s) =>
    (s.track?.duration ?? Duration.zero) > Duration.zero;

/// The wide Home widget: art, title, artist · phone, transport, progress.
class MediaTile extends StatelessWidget {
  const MediaTile({super.key});

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    return _Media(builder: (context, m, s) {
      return Row(children: [
        AlbumArt(track: s.track, size: 136),
        const SizedBox(width: 20),
        Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(s.track?.title ?? 'Media',
                key: const Key('media.tile.title'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style:
                    t.body.copyWith(fontSize: 22, fontWeight: FontWeight.w700)),
            const SizedBox(height: 2),
            Text(_subtitle(s),
                maxLines: 1, overflow: TextOverflow.ellipsis, style: t.small),
            const Spacer(),
            Transport(media: m, state: s, size: 64, keyPrefix: 'media.tile'),
            const SizedBox(height: 6),
            Visibility.maintain(
                visible: _timed(s), child: _Progress(value: s.progress)),
          ]),
        ),
      ]);
    });
  }
}

/// The small Home widget: title, artist · phone, play/pause.
class MediaSmallWidget extends StatelessWidget {
  const MediaSmallWidget({super.key});

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    return _Media(builder: (context, m, s) {
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(s.track?.title ?? 'Media',
            key: const Key('media.small.title'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: t.body.copyWith(fontWeight: FontWeight.w700)),
        Text(_subtitle(s),
            maxLines: 1, overflow: TextOverflow.ellipsis, style: t.small),
        const Spacer(),
        Transport(
            media: m,
            state: s,
            size: 64,
            keyPrefix: 'media.small',
            playOnly: true),
      ]);
    });
  }
}

/// The large (2x2) Home widget: bigger art, a two-line title, the times
/// under the progress bar, and the transport.
class MediaLargeWidget extends StatelessWidget {
  const MediaLargeWidget({super.key});

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    return _Media(builder: (context, m, s) {
      final track = s.track;
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          AlbumArt(track: track, size: 168),
          const SizedBox(width: 20),
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(track?.title ?? 'Media',
                  key: const Key('media.large.title'),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: t.body
                      .copyWith(fontSize: 24, fontWeight: FontWeight.w700)),
              const SizedBox(height: 4),
              Text(_subtitle(s),
                  maxLines: 2, overflow: TextOverflow.ellipsis, style: t.small),
            ]),
          ),
        ]),
        const Spacer(),
        Visibility.maintain(
          visible: _timed(s),
          child: Column(children: [
            _Progress(value: s.progress),
            const SizedBox(height: 4),
            Row(children: [
              Text(formatTrackTime(s.position), style: t.caption),
              const Spacer(),
              Text(formatTrackTime(track?.duration ?? Duration.zero),
                  style: t.caption),
            ]),
          ]),
        ),
        Center(
          child:
              Transport(media: m, state: s, size: 64, keyPrefix: 'media.large'),
        ),
      ]);
    });
  }
}

/// Media, parked: now playing, transport, and the phones.
class MediaPane extends StatelessWidget {
  const MediaPane({super.key});

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    return PaneMaxWidth(child: _Media(builder: (context, m, s) {
      final track = s.track;
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        PaneHeader(
          title: 'Media',
          // The head unit's EQ and balance, where it has them.
          trailing: context.dash.sound == null
              ? null
              : TextButton.icon(
                  key: const Key('media.sound'),
                  style: TextButton.styleFrom(minimumSize: const Size(64, 56)),
                  onPressed: () => context.dashRead.open(kSoundAppId),
                  icon: const Icon(Icons.graphic_eq_rounded, size: 26),
                  label: const Text('Sound'),
                ),
        ),
        const SizedBox(height: 8),
        Row(children: [
          AlbumArt(track: track, size: 168),
          const SizedBox(width: 24),
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(
                  track?.title ??
                      (s.source != null && s.playing
                          ? 'Bluetooth audio'
                          : 'Nothing playing'),
                  key: const Key('media.title'),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: t.title.copyWith(fontSize: 26)),
              const SizedBox(height: 6),
              if (track != null && track.artist.isNotEmpty)
                Text(track.artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: t.body.copyWith(color: p.textDim)),
              if (s.source != null) ...[
                const SizedBox(height: 4),
                Text('From ${s.source!.name}', style: t.small),
              ],
            ]),
          ),
        ]),
        const SizedBox(height: 22),
        Visibility.maintain(
          visible: _timed(s),
          child: Column(children: [
            _Progress(value: s.progress),
            const SizedBox(height: 6),
            Row(children: [
              Text(formatTrackTime(s.position),
                  key: const Key('media.position'), style: t.caption),
              const Spacer(),
              Text(formatTrackTime(track?.duration ?? Duration.zero),
                  style: t.caption),
            ]),
          ]),
        ),
        const SizedBox(height: 4),
        Center(child: Transport(media: m, state: s, size: 72)),
        const Spacer(),
        const SectionLabel('Phones'),
        for (final phone in s.phones)
          SizedBox(
            key: Key('media.phone.${phone.id}'),
            height: 52,
            child: Row(children: [
              Icon(Icons.smartphone_rounded,
                  size: 26, color: phone.connected ? p.text : p.textDim),
              const SizedBox(width: 14),
              Expanded(
                child: Text(phone.name,
                    style: t.body
                        .copyWith(color: phone.connected ? p.text : p.textDim)),
              ),
              Text(phone.connected ? 'Connected' : 'Paired',
                  style: t.small.copyWith(
                      color: phone.connected ? p.accent : p.textFaint,
                      fontWeight: FontWeight.w600)),
            ]),
          ),
        const SizedBox(height: 8),
        CartTile(
          key: const Key('media.addPhone'),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 0),
          onTap: () => _addPhone(context, m),
          child: SizedBox(
            height: 64,
            child: Row(children: [
              Icon(Icons.add_rounded, size: 28, color: p.text),
              const SizedBox(width: 12),
              Text('Add phone',
                  style: t.body.copyWith(fontWeight: FontWeight.w600)),
            ]),
          ),
        ),
      ]);
    }));
  }

  static Future<void> _addPhone(BuildContext context, MediaSource m) async {
    final note = await m.addPhone();
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        key: const Key('media.addPhone.sheet'),
        title: const Text('Add phone'),
        content: SizedBox(width: 420, child: Text(note)),
        actions: [
          FilledButton(
              key: const Key('media.addPhone.ok'),
              onPressed: () => Navigator.pop(c),
              child: const Text('OK')),
        ],
      ),
    );
  }
}

/// Status-bar widget: a quiet glyph while something plays and Media is
/// off screen; tap opens Media.
Widget? mediaStatus(BuildContext context) => const _MediaStatus();

class _MediaStatus extends StatelessWidget {
  const _MediaStatus();

  @override
  Widget build(BuildContext context) => _Media(
        builder: (context, m, s) => !s.playing
            ? const SizedBox.shrink()
            : Semantics(
                button: true,
                label: 'Now playing',
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => context.dashRead.open(kMediaAppId),
                  child: SizedBox(
                    width: 56,
                    height: 56,
                    child: Icon(Icons.graphic_eq_rounded,
                        size: 28, color: context.palette.textDim),
                  ),
                ),
              ),
      );
}
