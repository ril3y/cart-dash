import 'dart:math' as math;

import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../dash_controller.dart';
import '../../media/head_unit_volume.dart';
import '../../media/volume_limit.dart';
import '../../shell/pane.dart';
import '../../time/wall_clock.dart';
import 'head_unit_audio.dart';
import 'sound_profile.dart';
import 'sound_sync.dart';

/// The Sound app's registry id.
const kSoundAppId = 'builtin.sound';

/// Wider than this, the Sound app uses its wide layout (the focus layout's
/// ~1000 px pane); narrower, today's ~512 px content pane.
const double kSoundWideFrom = 800;

/// The Sound app (docs/specs/head-unit-audio-eq.md): the owner's
/// hardware-neutral profile, always kept on the head unit by [SoundSync].
/// One screen with no scrolling: the EQ graph fills the top, the presets
/// sit above it, the balance/fader pad and loudness below. Handles and the
/// balance puck move only from a touch that starts on them. Nothing
/// animates, so reduced motion needs nothing.
class SoundPane extends StatelessWidget {
  const SoundPane({super.key});

  @override
  Widget build(BuildContext context) {
    final sync = context.dash.sound;
    if (sync == null) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const PaneHeader(title: 'Sound'),
        const SizedBox(height: 8),
        HudAvoid(
            child: Text(
                key: const Key('sound.none'),
                'This head unit has no sound settings Cart Dash can change. '
                'Use its own sound app.',
                style: context.type.small)),
      ]);
    }
    return ListenableBuilder(
      listenable: sync,
      builder: (context, _) => LayoutBuilder(
        builder: (context, c) =>
            _SoundBody(sync: sync, wide: c.maxWidth >= kSoundWideFrom),
      ),
    );
  }
}

class _SoundBody extends StatelessWidget {
  const _SoundBody({required this.sync, required this.wide});
  final SoundSync sync;
  final bool wide;

  @override
  Widget build(BuildContext context) {
    final s = context.dash.settings;
    final audio = sync.audio;
    final p = s.soundProfile;
    final t = context.type;
    final pal = context.palette;
    void set(SoundProfile n) => s.soundProfile = n;
    final err = sync.lastError;
    final at = sync.lastSentAt;
    final bottomHeight = wide ? 228.0 : 196.0;

    final presets = SegmentedButton<String>(
      key: const Key('sound.presets'),
      showSelectedIcon: false,
      emptySelectionAllowed: true,
      segments: [
        for (final pr in kSoundPresets)
          ButtonSegment(value: pr.name, label: Text(pr.name)),
      ],
      selected: {if (p.preset != kCustomPreset) p.preset},
      onSelectionChanged: (v) {
        if (v.isEmpty) return;
        set(p.withPreset(kSoundPresets.firstWhere((x) => x.name == v.single)));
      },
    );

    final loudness = audio.hasLoudness
        ? CartTile(
            padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
            onTap: () => set(p.copyWith(loudness: !p.loudness)),
            child: Row(children: [
              Expanded(
                child: Text('Loudness',
                    style: t.body.copyWith(fontWeight: FontWeight.w600)),
              ),
              Switch(
                key: const Key('sound.loudness'),
                value: p.loudness,
                onChanged: (v) => set(p.copyWith(loudness: v)),
              ),
            ]),
          )
        : null;

    final bf = audio.balance;
    final pad = bf == null
        ? null
        : BalancePad(
            key: const Key('sound.pad'),
            balance: p.balance,
            fader: p.fader,
            steps: bf.stepsPerSide,
            hasFader: bf.hasFader,
            size: bottomHeight,
            onChanged: (b, f) => set(p.copyWith(balance: b, fader: f)),
          );

    final side =
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (bf != null) ...[
        Text(bf.hasFader ? 'Balance and fader' : 'Balance',
            style: t.body.copyWith(fontWeight: FontWeight.w600)),
        Text(_balanceText(p, bf),
            key: const Key('sound.balance'), style: t.small),
        const SizedBox(height: 4),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            key: const Key('sound.centre'),
            style: TextButton.styleFrom(minimumSize: const Size(64, 48)),
            onPressed: p.balance == 0 && p.fader == 0
                ? null
                : () => set(p.copyWith(balance: 0, fader: 0)),
            child: const Text('Centre'),
          ),
        ),
      ],
      const Spacer(),
      if (loudness != null) loudness,
    ]);

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      PaneHeader(
        title: 'Sound',
        trailing: TextButton(
          key: const Key('sound.reapply'),
          style: TextButton.styleFrom(minimumSize: const Size(64, 56)),
          onPressed: sync.reapply,
          child: const Text('Re-apply'),
        ),
      ),
      // The status, the note and the presets keep beside the HUD.
      HudAvoid(
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(
              key: const Key('sound.status'),
              err != null
                  ? 'Not sent: $err'
                  : at != null
                      ? 'Sent at ${displayClock.time(at)}'
                      : 'Sending…',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: t.small.copyWith(color: err != null ? pal.warn : null)),
          Text(
              key: const Key('sound.info'),
              "${switch (audio.scope) {
                AudioScope.allSources =>
                  'Applies to everything the stereo plays',
                AudioScope.androidMediaOnly =>
                  'Applies only to audio this unit plays itself',
              }}. The unit's own Sound app won't show these settings.",
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: t.caption),
          if (context.dash.volumeLimit case final limiter?)
            VolumeLimitRow(limiter: limiter),
          const SizedBox(height: 8),
          if (audio.eq != null)
            SizedBox(width: double.infinity, child: presets),
        ]),
      ),
      if (audio.eq != null) ...[
        const SizedBox(height: 6),
        Expanded(
          child: EqCurveEditor(
            key: const Key('sound.eq'),
            curveDb: p.curveDb,
            custom: p.preset == kCustomPreset,
            bands: audio.eq!,
            onChanged: (i, db) => set(p.withBand(i, db)),
          ),
        ),
      ] else
        const Spacer(),
      const SizedBox(height: 10),
      SizedBox(
        height: bottomHeight,
        child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (pad != null) ...[pad, const SizedBox(width: 18)],
          Expanded(child: side),
        ]),
      ),
    ]);
  }

  static String _balanceText(SoundProfile p, BalanceFader bf) {
    String side(double v, String neg, String pos) => v == 0
        ? 'centre'
        : '${(v.abs() * bf.stepsPerSide).round()} ${v < 0 ? neg : pos}';
    final b = side(p.balance, 'left', 'right');
    return bf.hasFader ? '$b · ${side(p.fader, 'rear', 'front')}' : b;
  }
}

/// How far from a handle (or the balance puck) a touch may start and still
/// grab it. Bounded, so a touch on the empty graph changes nothing.
const double kHandleHitRadius = 32;

/// The neutral EQ curve (dB at [kIsoOctaveHz]) with a handle per reference
/// point, drawn over the unit's own bands as they will play
/// ([EqBands.fit]).
///
/// - A vertical drag that STARTS within [kHandleHitRadius] of a handle moves
///   that handle (1 dB steps); nothing else moves a handle.
/// - A tap anywhere selects the nearest band without changing it; − and +
///   then step it by 1 dB.
/// Sound › Max volume: the owner's limit on the unit's own scale, set by
/// ear (LimitedVolume enforces it on every slider and the hardware keys).
class VolumeLimitRow extends StatelessWidget {
  const VolumeLimitRow({super.key, required this.limiter});
  final LimitedVolume limiter;

  @override
  Widget build(BuildContext context) {
    final s = context.dash.settings;
    final t = context.type;
    return ValueListenableBuilder<VolumeReading?>(
      valueListenable: limiter.unlimited,
      builder: (context, r, _) {
        final max = r?.max ?? 32;
        final lim = limiter.limit;
        final now = r?.volume;
        // At or over the unit's top is no limit at all.
        void set(int? v) => s.setVolumeLimit(
            limiter.key, v == null || v >= max ? null : v.clamp(1, max));
        return SizedBox(
          height: 48,
          child: Row(children: [
            Text('Max volume',
                style: t.body.copyWith(fontWeight: FontWeight.w600)),
            IconButton(
              key: const Key('sound.limit.minus'),
              tooltip: 'Lower the limit',
              onPressed: r == null ? null : () => set((lim ?? max) - 1),
              icon: const Icon(Icons.remove_rounded),
            ),
            SizedBox(
              width: 92,
              child: Text(lim == null ? 'No limit' : '$lim / $max',
                  key: const Key('sound.limit'),
                  textAlign: TextAlign.center,
                  style: t.body.copyWith(
                      fontFeatures: const [FontFeature.tabularFigures()])),
            ),
            IconButton(
              key: const Key('sound.limit.plus'),
              tooltip: 'Raise the limit',
              onPressed: lim == null ? null : () => set(lim + 1),
              icon: const Icon(Icons.add_rounded),
            ),
            Flexible(
              child: TextButton(
                key: const Key('sound.limit.current'),
                onPressed: now == null || now < 1 ? null : () => set(now),
                child: Text(now == null ? 'Use current' : 'Use current ($now)',
                    overflow: TextOverflow.ellipsis),
              ),
            ),
            if (lim != null)
              TextButton(
                key: const Key('sound.limit.none'),
                onPressed: () => set(null),
                child: const Text('No limit'),
              ),
          ]),
        );
      },
    );
  }
}

class EqCurveEditor extends StatefulWidget {
  const EqCurveEditor(
      {super.key,
      required this.curveDb,
      required this.bands,
      required this.onChanged,
      this.custom = false});

  final List<double> curveDb;
  final EqBands bands;
  final bool custom;
  final void Function(int index, double db) onChanged;

  @override
  State<EqCurveEditor> createState() => _EqCurveEditorState();
}

class _EqCurveEditorState extends State<EqCurveEditor> {
  int? _selected;
  int? _dragging;

  void _step(int i, double by) {
    final v = (widget.curveDb[i] + by).clamp(kCurveMinDb, kCurveMaxDb);
    if (v != widget.curveDb[i]) widget.onChanged(i, v);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final sel = _selected;
    final bands = widget.bands;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SizedBox(
        height: 48,
        child: Row(children: [
          Expanded(
            child: Text(
                key: const Key('sound.eq.readout'),
                sel == null
                    ? 'Equalizer${widget.custom ? ' · Custom' : ''} · '
                        '${bands.count} bands, ${_num(bands.stepDb)} dB steps'
                        '${bands.approximateCentres ? ' (approx.)' : ''}'
                    : '${hzLabel(kIsoOctaveHz[sel])} Hz  '
                        '${_signed(widget.curveDb[sel])} dB',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: sel == null
                    ? t.small
                    : t.body.copyWith(fontWeight: FontWeight.w600)),
          ),
          if (sel != null) ...[
            IconButton(
              key: const Key('sound.eq.minus'),
              tooltip: 'Lower ${hzLabel(kIsoOctaveHz[sel])} Hz',
              iconSize: 30,
              constraints: const BoxConstraints(minWidth: 56, minHeight: 48),
              onPressed: () => _step(sel, -1),
              icon: const Icon(Icons.remove_rounded),
            ),
            IconButton(
              key: const Key('sound.eq.plus'),
              tooltip: 'Raise ${hzLabel(kIsoOctaveHz[sel])} Hz',
              iconSize: 30,
              constraints: const BoxConstraints(minWidth: 56, minHeight: 48),
              onPressed: () => _step(sel, 1),
              icon: const Icon(Icons.add_rounded),
            ),
          ],
        ]),
      ),
      Expanded(
        child: LayoutBuilder(builder: (context, c) {
          final g = _EqGeometry(Size(c.maxWidth, c.maxHeight - 22));
          int? handleAt(Offset o) {
            int? best;
            var bestD = kHandleHitRadius;
            for (var i = 0; i < kIsoOctaveHz.length; i++) {
              final d =
                  (Offset(g.x(kIsoOctaveHz[i]), g.y(widget.curveDb[i])) - o)
                      .distance;
              if (d <= bestD) {
                best = i;
                bestD = d;
              }
            }
            return best;
          }

          return Column(children: [
            Semantics(
              label: 'Equalizer curve',
              value: [
                for (var i = 0; i < kIsoOctaveHz.length; i++)
                  '${hzLabel(kIsoOctaveHz[i])} ${_signed(widget.curveDb[i])} dB'
              ].join(', '),
              child: RawGestureDetector(
                behavior: HitTestBehavior.opaque,
                gestures: {
                  _StartsOnTarget:
                      GestureRecognizerFactoryWithHandlers<_StartsOnTarget>(
                    _StartsOnTarget.new,
                    (r) => r
                      ..hit = ((o) => handleAt(o) != null)
                      ..dragStartBehavior = DragStartBehavior.down
                      ..onDown = ((d) => setState(() {
                            _dragging = handleAt(d.localPosition);
                            _selected = _dragging;
                          }))
                      ..onUpdate = (d) {
                        final i = _dragging;
                        if (i == null) return;
                        final db = g.dbAt(d.localPosition.dy).roundToDouble();
                        if (db != widget.curveDb[i]) widget.onChanged(i, db);
                      }
                      ..onEnd = ((_) => setState(() => _dragging = null))
                      ..onCancel = (() => setState(() => _dragging = null)),
                  ),
                  TapGestureRecognizer: GestureRecognizerFactoryWithHandlers<
                      TapGestureRecognizer>(
                    TapGestureRecognizer.new,
                    (r) => r.onTapUp = (d) => setState(
                        () => _selected = g.nearest(d.localPosition.dx)),
                  ),
                },
                child: CustomPaint(
                  key: const Key('sound.eq.graph'),
                  size: g.size,
                  painter: _EqPainter(
                      g: g,
                      curve: widget.curveDb,
                      bands: bands,
                      active: _dragging ?? _selected,
                      palette: p,
                      labelStyle: t.caption),
                ),
              ),
            ),
            SizedBox(
              height: 22,
              child: Stack(children: [
                for (final hz in kIsoOctaveHz)
                  Positioned(
                    left: g.x(hz) - 22,
                    width: 44,
                    child: Text(hzLabel(hz),
                        textAlign: TextAlign.center,
                        style: t.caption.copyWith(fontSize: 14)),
                  ),
              ]),
            ),
          ]);
        }),
      ),
    ]);
  }

  static String _num(double v) =>
      v == v.roundToDouble() ? '${v.round()}' : v.toStringAsFixed(1);
}

String _signed(double v) => v > 0
    ? '+${v.round()}'
    : v < 0
        ? '−${(-v).round()}'
        : '0';

bool _never(Offset _) => false;

/// A vertical drag that only takes part when the touch starts on a target
/// ([hit]); otherwise it never enters the gesture arena.
class _StartsOnTarget extends VerticalDragGestureRecognizer {
  /// Set on every build (the targets move with the curve).
  bool Function(Offset local) hit = _never;

  @override
  bool isPointerAllowed(PointerEvent event) =>
      hit(event.localPosition) && super.isPointerAllowed(event);
}

/// A pan (both axes) that only takes part when the touch starts on [hit].
class _PanFromTarget extends PanGestureRecognizer {
  /// Set on every build (the puck moves).
  bool Function(Offset local) hit = _never;

  @override
  bool isPointerAllowed(PointerEvent event) =>
      hit(event.localPosition) && super.isPointerAllowed(event);
}

/// Log-frequency x (20 Hz .. 20 kHz) and dB y (±12) inside the plot.
class _EqGeometry {
  _EqGeometry(this.size);
  final Size size;
  static const _left = 40.0, _right = 22.0, _top = 14.0, _bottom = 14.0;
  static final _lo = math.log(20), _hi = math.log(20000);

  double x(double hz) =>
      _left +
      (math.log(hz) - _lo) / (_hi - _lo) * (size.width - _left - _right);

  double y(double db) =>
      _top +
      (kCurveMaxDb - db) /
          (kCurveMaxDb - kCurveMinDb) *
          (size.height - _top - _bottom);

  double dbAt(double py) => (kCurveMaxDb -
          (py - _top) /
              (size.height - _top - _bottom) *
              (kCurveMaxDb - kCurveMinDb))
      .clamp(kCurveMinDb, kCurveMaxDb);

  int nearest(double px) {
    var best = 0;
    for (var i = 1; i < kIsoOctaveHz.length; i++) {
      if ((x(kIsoOctaveHz[i]) - px).abs() <
          (x(kIsoOctaveHz[best]) - px).abs()) {
        best = i;
      }
    }
    return best;
  }
}

class _EqPainter extends CustomPainter {
  _EqPainter(
      {required this.g,
      required this.curve,
      required this.bands,
      required this.active,
      required this.palette,
      required this.labelStyle});

  final _EqGeometry g;
  final List<double> curve;
  final EqBands bands;
  final int? active;
  final CartPalette palette;
  final TextStyle labelStyle;

  @override
  void paint(Canvas canvas, Size size) {
    final p = palette;
    final grid = Paint()
      ..color = p.grid
      ..strokeWidth = 1;
    for (final db in const [12.0, 6.0, -6.0, -12.0]) {
      canvas.drawLine(
          Offset(g.x(20), g.y(db)), Offset(g.x(20000), g.y(db)), grid);
    }
    canvas.drawLine(
        Offset(g.x(20), g.y(0)),
        Offset(g.x(20000), g.y(0)),
        Paint()
          ..color = p.line
          ..strokeWidth = 1.5);
    for (final (db, text) in const [
      (12.0, '+12'),
      (0.0, '0'),
      (-12.0, '−12')
    ]) {
      final tp = TextPainter(
          text: TextSpan(text: text, style: labelStyle.copyWith(fontSize: 13)),
          textDirection: TextDirection.ltr)
        ..layout();
      tp.paint(canvas, Offset(0, g.y(db) - tp.height / 2));
    }

    // The selected band's column, so a tap shows what − / + will move.
    if (active case final a?) {
      final x = g.x(kIsoOctaveHz[a]);
      canvas.drawRRect(
          RRect.fromRectAndRadius(
              Rect.fromLTRB(x - 20, g.y(12) - 8, x + 20, g.y(-12) + 8),
              const Radius.circular(10)),
          Paint()..color = p.accent.withValues(alpha: .10));
    }

    // The unit's own bands, as they will play.
    final fit = bands.fit(curve);
    final bar = Paint()..color = p.accent.withValues(alpha: .28);
    for (var i = 0; i < bands.count; i++) {
      final cx = g.x(bands.centresHz[i]);
      final y0 = g.y(0), y1 = g.y(fit[i]);
      final w = math.max(4.0, math.min(10.0, size.width / 90));
      canvas.drawRRect(
          RRect.fromRectAndRadius(
              Rect.fromLTRB(cx - w / 2, math.min(y0, y1) - (y0 == y1 ? 1.5 : 0),
                  cx + w / 2, math.max(y0, y1) + (y0 == y1 ? 1.5 : 0)),
              const Radius.circular(2)),
          bar);
    }

    // The neutral curve, smooth in log frequency.
    final path = Path();
    for (var i = 0; i <= 160; i++) {
      final hz = 20 * math.pow(1000, i / 160).toDouble();
      final pt = Offset(g.x(hz), g.y(curveDbAt(curve, hz)));
      i == 0 ? path.moveTo(pt.dx, pt.dy) : path.lineTo(pt.dx, pt.dy);
    }
    canvas.drawPath(
        path,
        Paint()
          ..color = p.accent
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3
          ..strokeCap = StrokeCap.round);
    for (var i = 0; i < kIsoOctaveHz.length; i++) {
      final c = Offset(g.x(kIsoOctaveHz[i]), g.y(curve[i]));
      final r = i == active ? 14.0 : 11.0;
      canvas.drawCircle(c, r, Paint()..color = p.surface);
      canvas.drawCircle(
          c,
          r,
          Paint()
            ..color = p.accent
            ..style = PaintingStyle.stroke
            ..strokeWidth = 3);
    }
  }

  @override
  bool shouldRepaint(_EqPainter o) =>
      o.curve != curve ||
      o.active != active ||
      o.palette != palette ||
      o.bands != bands ||
      o.g.size != g.size;
}

/// Balance (x, right +1) and fader (y, front +1 at the top) as a puck on a
/// square pad. The puck moves only by a drag that starts on it (within
/// [kHandleHitRadius]) or by a deliberate tap, which places it there.
/// Snaps to the unit's [steps] each side of centre.
class BalancePad extends StatelessWidget {
  const BalancePad(
      {super.key,
      required this.balance,
      required this.fader,
      required this.steps,
      required this.onChanged,
      this.hasFader = true,
      this.size = 240});

  final double balance, fader;
  final int steps;
  final bool hasFader;
  final double size;
  final void Function(double balance, double fader) onChanged;

  static const _inset = 18.0;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final span = size - 2 * _inset;
    double snap(double v) => (v * steps).round() / steps;
    void at(Offset o) {
      final b = snap((((o.dx - _inset) / span) * 2 - 1).clamp(-1.0, 1.0));
      final f = hasFader
          ? snap((1 - ((o.dy - _inset) / span) * 2).clamp(-1.0, 1.0))
          : 0.0;
      if (b != balance || f != fader) onChanged(b, f);
    }

    final puck = Offset(_inset + (balance + 1) / 2 * span,
        _inset + (1 - (fader + 1) / 2) * span);
    bool onPuck(Offset o) => (o - puck).distance <= kHandleHitRadius;
    final label = t.caption.copyWith(fontSize: 13);
    return Semantics(
      label: 'Balance and fader pad',
      child: RawGestureDetector(
        behavior: HitTestBehavior.opaque,
        gestures: {
          _PanFromTarget: GestureRecognizerFactoryWithHandlers<_PanFromTarget>(
            _PanFromTarget.new,
            (r) => r
              ..hit = onPuck
              ..onUpdate = (d) => at(d.localPosition),
          ),
          TapGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
            TapGestureRecognizer.new,
            (r) => r.onTapUp = (d) => at(d.localPosition),
          ),
        },
        child: SizedBox(
          width: size,
          height: size,
          child: Stack(children: [
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: p.surface,
                  borderRadius: BorderRadius.circular(CartMetrics.tileRadius),
                  border: Border.all(color: p.line),
                ),
              ),
            ),
            Positioned(
                left: size / 2 - .5,
                top: _inset,
                bottom: _inset,
                child: Container(width: 1, color: p.grid)),
            Positioned(
                top: size / 2 - .5,
                left: _inset,
                right: _inset,
                child: Container(height: 1, color: p.grid)),
            if (hasFader) ...[
              Positioned(
                  top: 2,
                  left: 0,
                  right: 0,
                  child:
                      Text('Front', textAlign: TextAlign.center, style: label)),
              Positioned(
                  bottom: 2,
                  left: 0,
                  right: 0,
                  child:
                      Text('Rear', textAlign: TextAlign.center, style: label)),
            ],
            Positioned(
                left: 4, top: size / 2 + 4, child: Text('L', style: label)),
            Positioned(
                right: 4, top: size / 2 + 4, child: Text('R', style: label)),
            Positioned(
              left: puck.dx - 15,
              top: puck.dy - 15,
              child: Container(
                key: const Key('sound.pad.puck'),
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  color: p.accent,
                  shape: BoxShape.circle,
                  border: Border.all(color: p.surface, width: 3),
                ),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}
