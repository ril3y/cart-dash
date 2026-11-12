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

/// Mute and a volume slider for the Media pane, which is full screen and
/// so has no rail (owner, 2026-11-06). The head unit's own level, as on the
/// rail; nothing without one ([NoMediaSource]).
class MediaVolume extends StatelessWidget {
  const MediaVolume({super.key, required this.media, required this.state});
  final MediaSource media;
  final MediaState state;

  @override
  Widget build(BuildContext context) {
    if (media is NoMediaSource) return const SizedBox.shrink();
    final p = context.palette;
    final max = media.maxVolume <= 0 ? 1 : media.maxVolume;
    final muted = state.muted;
    return Row(children: [
      Semantics(
        button: true,
        label: muted ? 'Unmute' : 'Mute',
        child: GestureDetector(
          key: const Key('media.mute'),
          behavior: HitTestBehavior.opaque,
          onTap: media.toggleMute,
          child: SizedBox(
            width: 64,
            height: 64,
            child: Icon(
                muted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
                size: 30,
                color: muted ? p.textFaint : p.text),
          ),
        ),
      ),
      Expanded(
        child: SliderTheme(
          data: SliderThemeData(
            trackHeight: 10,
            activeTrackColor: muted ? p.textFaint : p.accent,
            inactiveTrackColor: p.line,
            thumbColor: p.text,
            overlayColor: p.accent.withValues(alpha: .15),
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 13),
            overlayShape: const RoundSliderOverlayShape(overlayRadius: 30),
            showValueIndicator: ShowValueIndicator.never,
            tickMarkShape: SliderTickMarkShape.noTickMark,
          ),
          child: Slider(
            key: const Key('media.volume'),
            value: state.volume.clamp(0, max).toDouble(),
            max: max.toDouble(),
            divisions: max,
            semanticFormatterCallback: (v) => '${v.round()}',
            onChanged: (v) => media.setVolume(v.round()),
          ),
        ),
      ),
      SizedBox(
        width: 44,
        child: Text('${state.volume}',
            key: const Key('media.volume.value'),
            textAlign: TextAlign.end,
            style: context.type.body
                .copyWith(color: muted ? p.textFaint : p.text)),
      ),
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

/// Media, parked: now playing, transport, and the phones. In the focus
/// layout (wider than [kWidePane]) the cover is the hero, the pane's full
/// height (owner, 2026-10-27: bigger art, less room for text), beside the
/// title, progress and transport; beside the car stage it is
/// 168 px above them. The phone list shows the connected phone (others on
/// demand); "+" in the header opens Add phone.
///
/// The progress bar is read-only: the head unit's Bluetooth app takes only
/// previous / next / play / pause (docs/head-units/k706.md, "Phone
/// Bluetooth: seeking"), so seeking stays on the phone.
class MediaPane extends StatelessWidget {
  const MediaPane({super.key});

  /// The cover's share of the pane's width in the focus layout (it is
  /// also capped by the pane's height).
  static const double heroShare = .58;

  @override
  Widget build(BuildContext context) {
    return PaneMaxWidth(
        maxWidth: 1040,
        child: _Media(builder: (context, m, s) {
          return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                PaneHeader(
                  title: 'Media',
                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                    Semantics(
                      button: true,
                      label: 'Add phone',
                      child: IconButton(
                        key: const Key('media.addPhone'),
                        iconSize: 30,
                        constraints:
                            const BoxConstraints(minWidth: 64, minHeight: 56),
                        onPressed: () => context.dashRead
                            .openSettings('addphone', kMediaAppId),
                        icon: const Icon(Icons.add_rounded),
                      ),
                    ),
                    // The head unit's EQ and balance, where it has them.
                    if (context.dash.sound != null)
                      TextButton.icon(
                        key: const Key('media.sound'),
                        style: TextButton.styleFrom(
                            minimumSize: const Size(64, 56)),
                        onPressed: () => context.dashRead.open(kSoundAppId),
                        icon: const Icon(Icons.graphic_eq_rounded, size: 26),
                        label: const Text('Sound'),
                      ),
                  ]),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: LayoutBuilder(
                      builder: (context, box) => box.maxWidth >= kWidePane
                          ? _wide(context, m, s, box)
                          : _narrow(context, m, s)),
                ),
              ]);
        }));
  }

  Widget _wide(
      BuildContext context, MediaSource m, MediaState s, BoxConstraints box) {
    final art = [box.maxHeight, box.maxWidth * heroShare]
        .reduce((a, b) => a < b ? a : b);
    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      AlbumArt(track: s.track, size: art),
      const SizedBox(width: 28),
      Expanded(
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _titles(context, s, titleSize: 28),
          const Spacer(),
          _progress(context, s),
          const SizedBox(height: 8),
          Center(child: Transport(media: m, state: s, size: 80)),
          const SizedBox(height: 12),
          MediaVolume(media: m, state: s),
          const Spacer(),
          _Phones(phones: s.phones),
        ]),
      ),
    ]);
  }

  Widget _narrow(BuildContext context, MediaSource m, MediaState s) =>
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          AlbumArt(track: s.track, size: 168),
          const SizedBox(width: 24),
          Expanded(child: _titles(context, s, titleSize: 26)),
        ]),
        const SizedBox(height: 22),
        _progress(context, s),
        const SizedBox(height: 4),
        Center(child: Transport(media: m, state: s, size: 72)),
        const SizedBox(height: 8),
        MediaVolume(media: m, state: s),
        const Spacer(),
        _Phones(phones: s.phones),
      ]);

  Widget _titles(BuildContext context, MediaState s,
      {required double titleSize}) {
    final p = context.palette;
    final t = context.type;
    final track = s.track;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(
          track?.title ??
              (s.source != null && s.playing
                  ? 'Bluetooth audio'
                  : 'Nothing playing'),
          key: const Key('media.title'),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: t.title.copyWith(fontSize: titleSize)),
      const SizedBox(height: 6),
      if (track != null && track.artist.isNotEmpty)
        Text(track.artist,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: t.body.copyWith(color: p.textDim)),
      if (track?.album case final album? when album.isNotEmpty)
        Text(album,
            maxLines: 1, overflow: TextOverflow.ellipsis, style: t.small),
      if (s.source != null) ...[
        const SizedBox(height: 4),
        Text('From ${s.source!.name}', style: t.small),
      ],
    ]);
  }

  /// The bar and its times, kept in place while hidden; read-only.
  Widget _progress(BuildContext context, MediaState s) {
    final t = context.type;
    return Visibility.maintain(
      visible: _timed(s),
      child: Semantics(
        label: 'Track progress; skip within a track on the phone',
        child: Column(children: [
          _Progress(value: s.progress),
          const SizedBox(height: 6),
          Row(children: [
            Text(formatTrackTime(s.position),
                key: const Key('media.position'), style: t.caption),
            Expanded(
              child: Text('Seek on the phone',
                  key: const Key('media.seekNote'),
                  textAlign: TextAlign.center,
                  style: t.caption.copyWith(
                      fontSize: 13, color: context.palette.textFaint)),
            ),
            Text(formatTrackTime(s.track?.duration ?? Duration.zero),
                style: t.caption),
          ]),
        ]),
      ),
    );
  }
}

/// The phones: the connected one, the paired others behind "N more".
class _Phones extends StatefulWidget {
  const _Phones({required this.phones});
  final List<MediaPhone> phones;

  @override
  State<_Phones> createState() => _PhonesState();
}

class _PhonesState extends State<_Phones> {
  bool _all = false;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final connected = [
      for (final ph in widget.phones)
        if (ph.connected) ph
    ];
    final others = widget.phones.length - connected.length;
    final shown = _all ? widget.phones : connected;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SectionLabel('Phones',
          trailing: others == 0
              ? null
              : TextButton(
                  key: const Key('media.phones.more'),
                  onPressed: () => setState(() => _all = !_all),
                  child: Text(_all ? 'Less' : '$others more'))),
      if (shown.isEmpty)
        SizedBox(
          height: 44,
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text('No phone connected',
                key: const Key('media.phones.none'), style: t.small),
          ),
        ),
      for (final phone in shown)
        SizedBox(
          key: Key('media.phone.${phone.id}'),
          height: 48,
          child: Row(children: [
            Icon(Icons.smartphone_rounded,
                size: 26, color: phone.connected ? p.text : p.textDim),
            const SizedBox(width: 14),
            Expanded(
              child: Text(phone.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.body
                      .copyWith(color: phone.connected ? p.text : p.textDim)),
            ),
            Text(phone.connected ? 'Connected' : 'Paired',
                style: t.small.copyWith(
                    color: phone.connected ? p.accent : p.textFaint,
                    fontWeight: FontWeight.w600)),
          ]),
        ),
    ]);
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
                    // A note, not Sound's equaliser bars: it opens Media.
                    child: Icon(Icons.music_note_rounded,
                        size: 28, color: context.palette.textDim),
                  ),
                ),
              ),
      );
}
