import 'dart:math' as math;

import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../dash_controller.dart';
import '../../settings.dart';
import '../../shell/pane.dart';
import '../../time/wall_clock.dart';
import 'head_unit_audio.dart';
import 'sound_profile.dart';
import 'sound_sync.dart';

/// Settings › Sound: the owner's hardware-neutral sound profile and whether
/// Cart Dash sends it to the head unit (docs/specs/head-unit-audio-eq.md).
/// Edits are always saved; they reach the unit only while "Cart Dash
/// controls sound" is on. Nothing animates, so reduced motion needs nothing.
class SoundPage extends StatelessWidget {
  const SoundPage({super.key, required this.onBack});
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final sync = context.dash.sound;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      PaneHeader(title: 'Sound', back: true, onBack: onBack),
      const SizedBox(height: 8),
      Expanded(
        child: sync == null
            ? Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                    key: const Key('sound.none'),
                    'This head unit has no sound settings Cart Dash can '
                    'change. Use its own sound app.',
                    style: context.type.small),
              )
            : ListenableBuilder(
                listenable: sync,
                builder: (context, _) => _SoundBody(sync: sync),
              ),
      ),
    ]);
  }
}

class _SoundBody extends StatelessWidget {
  const _SoundBody({required this.sync});
  final SoundSync sync;

  @override
  Widget build(BuildContext context) {
    final s = context.dash.settings;
    final audio = sync.audio;
    final p = s.soundProfile;
    final t = context.type;
    void set(SoundProfile n) => s.soundProfile = n;
    return ListView(children: [
      CartTile(
        padding: const EdgeInsets.fromLTRB(20, 16, 12, 16),
        onTap: () => s.soundControl = !s.soundControl,
        child: Row(children: [
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Cart Dash controls sound',
                  style: t.body.copyWith(fontWeight: FontWeight.w600)),
              Text(
                  'The unit\'s own Sound app will then show out-of-date '
                  'values.',
                  style: t.caption),
            ]),
          ),
          const SizedBox(width: 12),
          Switch(
            key: const Key('sound.control'),
            value: s.soundControl,
            onChanged: (v) => s.soundControl = v,
          ),
        ]),
      ),
      const SizedBox(height: 10),
      _Status(sync: sync, settings: s),
      const SizedBox(height: 18),
      Text(
          switch (audio.scope) {
            AudioScope.allSources =>
              'Sent to the head unit\'s own sound processor, like its Sound '
                  'app does.',
            AudioScope.androidMediaOnly =>
              'Applies to audio this unit plays itself, not a phone '
                  'connected to the stereo.',
          },
          style: t.caption),
      const SizedBox(height: 16),
      if (audio.eq case final eq?) ...[
        Text('Equalizer', style: t.body.copyWith(fontWeight: FontWeight.w600)),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final pr in kSoundPresets)
            ChoiceChip(
              key: Key('sound.preset.${pr.name}'),
              label: Text(pr.name),
              selected: p.preset == pr.name,
              onSelected: (_) => set(p.withPreset(pr)),
            ),
          if (p.preset == kCustomPreset)
            const ChoiceChip(
              key: Key('sound.preset.Custom'),
              label: Text(kCustomPreset),
              selected: true,
              onSelected: null,
            ),
        ]),
        const SizedBox(height: 12),
        EqCurveEditor(
          key: const Key('sound.eq'),
          curveDb: p.curveDb,
          bands: eq,
          onChanged: (i, db) => set(p.withBand(i, db)),
        ),
        const SizedBox(height: 6),
        Text(
            key: const Key('sound.bands'),
            'This head unit has ${eq.count} bands in '
            '${_db(eq.stepDb)} dB steps${eq.approximateCentres ? ' '
                '(centres approximate)' : ''}. Cart Dash fits your curve to '
            'them; the bars show what it will play.',
            style: t.caption),
        const SizedBox(height: 22),
      ],
      if (audio.balance case final bf?) ...[
        Row(children: [
          Expanded(
            child: Text(bf.hasFader ? 'Balance and fader' : 'Balance',
                style: t.body.copyWith(fontWeight: FontWeight.w600)),
          ),
          TextButton(
            key: const Key('sound.centre'),
            style: TextButton.styleFrom(minimumSize: const Size(64, 56)),
            onPressed: p.balance == 0 && p.fader == 0
                ? null
                : () => set(p.copyWith(balance: 0, fader: 0)),
            child: const Text('Centre'),
          ),
        ]),
        const SizedBox(height: 8),
        Center(
          child: BalancePad(
            key: const Key('sound.pad'),
            balance: p.balance,
            fader: p.fader,
            steps: bf.stepsPerSide,
            hasFader: bf.hasFader,
            onChanged: (b, f) => set(p.copyWith(balance: b, fader: f)),
          ),
        ),
        const SizedBox(height: 22),
      ],
      if (audio.hasLoudness)
        CartTile(
          padding: const EdgeInsets.fromLTRB(20, 16, 12, 16),
          onTap: () => set(p.copyWith(loudness: !p.loudness)),
          child: Row(children: [
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Loudness',
                        style: t.body.copyWith(fontWeight: FontWeight.w600)),
                    Text('The unit\'s bass and treble lift for low volume',
                        style: t.caption),
                  ]),
            ),
            const SizedBox(width: 12),
            Switch(
              key: const Key('sound.loudness'),
              value: p.loudness,
              onChanged: (v) => set(p.copyWith(loudness: v)),
            ),
          ]),
        ),
      const SizedBox(height: 16),
    ]);
  }

  static String _db(double v) =>
      v == v.roundToDouble() ? '${v.round()}' : v.toStringAsFixed(1);
}

/// Whether the profile is being sent, when it last went out, and Re-apply.
class _Status extends StatelessWidget {
  const _Status({required this.sync, required this.settings});
  final SoundSync sync;
  final DashSettings settings;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final on = settings.soundControl;
    final err = sync.lastError;
    final at = sync.lastSentAt;
    final text = !on
        ? 'Off: the unit keeps its own sound. Changes here are saved, not sent.'
        : err != null
            ? 'Not sent: $err'
            : at != null
                ? 'Sent at ${displayClock.time(at)}'
                : 'Not sent yet';
    return Row(children: [
      Expanded(
        child: Text(text,
            key: const Key('sound.status'),
            style: t.small.copyWith(color: on && err != null ? p.warn : null)),
      ),
      const SizedBox(width: 12),
      FilledButton.tonal(
        key: const Key('sound.reapply'),
        style: FilledButton.styleFrom(minimumSize: const Size(64, 56)),
        onPressed: on ? sync.reapply : null,
        child: const Text('Re-apply'),
      ),
    ]);
  }
}

/// The neutral EQ curve (dB at [kIsoOctaveHz]) with a handle per reference
/// point, drawn over the unit's own bands as they will play ([EqBands.fit]).
/// Drag a handle up or down (1 dB steps).
class EqCurveEditor extends StatefulWidget {
  const EqCurveEditor(
      {super.key,
      required this.curveDb,
      required this.bands,
      required this.onChanged,
      this.height = 220});

  final List<double> curveDb;
  final EqBands bands;
  final void Function(int index, double db) onChanged;
  final double height;

  @override
  State<EqCurveEditor> createState() => _EqCurveEditorState();
}

class _EqCurveEditorState extends State<EqCurveEditor> {
  int? _active;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return LayoutBuilder(builder: (context, c) {
      final g = _EqGeometry(Size(c.maxWidth, widget.height));
      void drag(Offset at, {bool pick = false}) {
        if (pick || _active == null) {
          setState(() => _active = g.nearest(at.dx));
        }
        final db = g.dbAt(at.dy).roundToDouble();
        if (db != widget.curveDb[_active!]) widget.onChanged(_active!, db);
      }

      return Column(children: [
        Semantics(
          label: 'Equalizer curve',
          value: [
            for (var i = 0; i < kIsoOctaveHz.length; i++)
              '${hzLabel(kIsoOctaveHz[i])} ${_signed(widget.curveDb[i])} dB'
          ].join(', '),
          child: _ImmediatePanDetector(
            onDown: (o) => drag(o, pick: true),
            onUpdate: drag,
            onEnd: () => setState(() => _active = null),
            child: CustomPaint(
              size: Size(c.maxWidth, widget.height),
              painter: _EqPainter(
                  g: g,
                  curve: widget.curveDb,
                  bands: widget.bands,
                  active: _active,
                  palette: p,
                  labelStyle: context.type.caption),
            ),
          ),
        ),
        const SizedBox(height: 4),
        SizedBox(
          height: 22,
          child: Stack(children: [
            for (final hz in kIsoOctaveHz)
              Positioned(
                left: g.x(hz) - 22,
                width: 44,
                child: Text(hzLabel(hz),
                    textAlign: TextAlign.center,
                    style: context.type.caption.copyWith(fontSize: 14)),
              ),
          ]),
        ),
      ]);
    });
  }
}

String _signed(double v) => v > 0
    ? '+${v.round()}'
    : v < 0
        ? '−${(-v).round()}'
        : '0';

/// Log-frequency x (20 Hz .. 20 kHz) and dB y (±12) inside the plot.
class _EqGeometry {
  _EqGeometry(this.size);
  final Size size;
  static const _left = 40.0, _right = 22.0, _top = 12.0, _bottom = 12.0;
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

    // The unit's own bands, as they will play.
    final fit = bands.fit(curve);
    final bar = Paint()..color = p.accent.withValues(alpha: .28);
    for (var i = 0; i < bands.count; i++) {
      final cx = g.x(bands.centresHz[i]);
      final y0 = g.y(0), y1 = g.y(fit[i]);
      canvas.drawRRect(
          RRect.fromRectAndRadius(
              Rect.fromLTRB(cx - 5, math.min(y0, y1) - (y0 == y1 ? 1.5 : 0),
                  cx + 5, math.max(y0, y1) + (y0 == y1 ? 1.5 : 0)),
              const Radius.circular(2)),
          bar);
    }

    // The neutral curve, smooth in log frequency.
    final path = Path();
    for (var i = 0; i <= 120; i++) {
      final hz = 20 * math.pow(1000, i / 120).toDouble();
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
      final r = i == active ? 13.0 : 9.0;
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

/// Balance (x, right +1) and fader (y, front +1 at the top) as a dot on a
/// square pad; drag it. Snaps to the unit's [steps] each side of centre.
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
    double snap(double v) => (v * steps).round() / steps;
    void at(Offset o) {
      final span = size - 2 * _inset;
      final b = snap((((o.dx - _inset) / span) * 2 - 1).clamp(-1.0, 1.0));
      final f = hasFader
          ? snap((1 - ((o.dy - _inset) / span) * 2).clamp(-1.0, 1.0))
          : 0.0;
      if (b != balance || f != fader) onChanged(b, f);
    }

    final span = size - 2 * _inset;
    final dot = Offset(_inset + (balance + 1) / 2 * span,
        _inset + (1 - (fader + 1) / 2) * span);
    String side(double v, String neg, String pos) =>
        v == 0 ? 'centre' : '${(v.abs() * steps).round()} ${v < 0 ? neg : pos}';
    return Semantics(
      label: 'Balance and fader',
      value: 'balance ${side(balance, 'left', 'right')}, '
          'fader ${side(fader, 'rear', 'front')}',
      child: _ImmediatePanDetector(
        onDown: at,
        onUpdate: at,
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
                  child: Text('Front',
                      textAlign: TextAlign.center,
                      style: t.caption.copyWith(fontSize: 13))),
              Positioned(
                  bottom: 2,
                  left: 0,
                  right: 0,
                  child: Text('Rear',
                      textAlign: TextAlign.center,
                      style: t.caption.copyWith(fontSize: 13))),
            ],
            Positioned(
                left: 4,
                top: size / 2 + 4,
                child: Text('L', style: t.caption.copyWith(fontSize: 13))),
            Positioned(
                right: 4,
                top: size / 2 + 4,
                child: Text('R', style: t.caption.copyWith(fontSize: 13))),
            Positioned(
              left: dot.dx - 14,
              top: dot.dy - 14,
              child: Container(
                width: 28,
                height: 28,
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

/// A drag that belongs to the control from the first touch: inside the
/// Settings list a vertical drag would otherwise scroll the page instead of
/// moving the EQ handle or the balance dot.
class _ImmediatePanDetector extends StatelessWidget {
  const _ImmediatePanDetector(
      {required this.onDown,
      required this.onUpdate,
      this.onEnd,
      required this.child});

  final void Function(Offset local) onDown, onUpdate;
  final VoidCallback? onEnd;
  final Widget child;

  @override
  Widget build(BuildContext context) => RawGestureDetector(
        behavior: HitTestBehavior.opaque,
        gestures: {
          _ImmediatePan: GestureRecognizerFactoryWithHandlers<_ImmediatePan>(
            _ImmediatePan.new,
            (r) => r
              ..onDown = ((d) => onDown(d.localPosition))
              ..onUpdate = ((d) => onUpdate(d.localPosition))
              ..onEnd = ((_) => onEnd?.call())
              ..onCancel = onEnd,
          ),
        },
        child: child,
      );
}

class _ImmediatePan extends PanGestureRecognizer {
  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    resolve(GestureDisposition.accepted);
  }
}
