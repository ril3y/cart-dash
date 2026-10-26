import 'package:cart_core/cart_core.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../bus_model.dart';
import '../cart_profile.dart';
import '../dash_controller.dart';
import '../format.dart';

/// The persistent car stage (left 640 px): the cart on a wireframe ground
/// grid inside the arch frame. Each fact appears here once:
///
/// - SOC on top of the arch (inside it, big, while charging), and beside
///   it the range estimate from the Trip meter (not while charging, and
///   only while the SOC is known and fresh);
/// - speed + MPH inside the arch, and the limit reason as one quiet line
///   under MPH only while something limits;
/// - the circled gear letter top right, a headlight icon beside it only
///   while the lights are on, the parking-brake telltale while
///   `drive.park_brake` is on and a brake telltale while `drive.brake_pedal`
///   is on: each only while fresh and only when the active input map has
///   checked that input on a real cart (`ctrl.inputs_verified`); unknown,
///   stale, unverified or not sensed shows nothing;
/// - kW (left) with a thin centre-zero power line inside the arch (draw up,
///   regen down in green), and ODO (right) while parked.
///
/// Driving: blue arch. Charging or plugged in (and not moving): green arch,
/// rising fill, SOC in the arch and time to full under it.
class CarStage extends StatelessWidget {
  const CarStage({super.key});

  static const double width = 640;
  static const double archLeft = 155, archTop = 52, archWidth = 330;
  static const double archHeight = 470;

  /// The side columns left and right of the arch (kW, ODO).
  static const double side = archLeft;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final bus = context.bus;
    final dash = context.dash;
    final art = dash.profile.stage;
    final moving = bus.moving;
    final charging = bus.flag(Keys.chargerCharging) ?? false;
    final plugged = bus.flag(Keys.chargerAcPresent) ?? false;
    final released = bus.flag(Keys.chargerReleased) ?? false;
    final chargeMode = !moving && !released && (charging || plugged);
    final soc = bus.displaySoc;
    final stage = bus.text(Keys.chargerStage);
    final pulse = charging && (stage == 'equalize' || stage == 'balance');
    final lights = bus.flag(Keys.bodyLights) ?? false;
    // The Lighting pane's switch shows the state while it is open.
    final lamp = lights && dash.currentApp != 'builtin.lighting';
    final verified = bus.list(Keys.ctrlInputsVerified);
    bool telltale(String key, String input) =>
        verified.contains(input) && (bus.flag(key) ?? false) && !bus.stale(key);
    final park = telltale(Keys.parkBrake, 'park_brake');
    final pedal = telltale(Keys.brakePedal, 'brake_pedal');
    final archColor = chargeMode ? p.charge : p.accent;
    final range =
        chargeMode || soc.stale ? null : dash.trip.meter.rangeMiles(soc.value);

    return ClipRect(
      child: Stack(clipBehavior: Clip.none, children: [
        const Positioned.fill(child: GroundGrid(horizon: .6)),
        Positioned(
          left: archLeft,
          top: archTop,
          width: archWidth,
          height: archHeight,
          child: _Arch(
            key: const Key('stage.arch'),
            color: archColor,
            gap: chargeMode ? 64 : (range == null ? 150 : 264),
            fill: chargeMode ? (soc.value ?? 0) / 100 : null,
            pulse: pulse,
          ),
        ),
        // The cart, seated on the grid by a soft contact shadow; the
        // render's cropped bottom edge fades into the ground.
        const Positioned(
            left: 320 - 160,
            top: 604,
            width: 320,
            height: 54,
            child: ContactShadow()),
        Positioned(
          left: 320 - 140,
          top: 284,
          width: 280,
          height: 350,
          child: RepaintBoundary(
            child: CartArtFrame(
              aspect: art.aspect,
              builder: (context, box) => ShaderMask(
                blendMode: BlendMode.dstIn,
                shaderCallback: (r) => const LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0xFF000000), Color(0x00000000)],
                  stops: [.955, 1],
                ).createShader(r),
                child: Stack(fit: StackFit.expand, children: [
                  StageArtLayer(art: art, tint: dash.settings.cartColor),
                  if (p.isNight)
                    HeadlightGlow(
                        key: const Key('stage.glow'),
                        on: lights,
                        lamps: art.headlights,
                        beams: art.beams,
                        beamTo: art.beamTo),
                ]),
              ),
            ),
          ),
        ),
        // On top of the arch: SOC (driving) or the charge glyph.
        Positioned(
          left: 0,
          right: 0,
          top: archTop - 21,
          height: 44,
          child: Center(
              child: chargeMode
                  ? _ChargeGlyph(color: p.charge)
                  : _ArchSoc(soc: soc, rangeMiles: range)),
        ),
        Positioned(
          left: archLeft,
          width: archWidth,
          top: archTop + 34,
          child: chargeMode
              ? _ChargeReadout(soc: soc, charging: charging)
              : const _SpeedReadout(),
        ),
        Positioned(
          top: 22,
          right: 28,
          child: Row(children: [
            if (lamp) ...[
              const HeadlampIcon(
                  key: Key('stage.headlights'),
                  size: 30,
                  label: 'Headlights on'),
              const SizedBox(width: 18),
            ],
            if (pedal) ...[
              const BrakeIcon(
                  key: Key('stage.brake'), size: 30, label: 'Brake on'),
              const SizedBox(width: 18),
            ],
            if (park) ...[
              ParkingBrakeIcon(
                  key: const Key('stage.park_brake'),
                  size: 30,
                  color: context.palette.fault,
                  label: 'Parking brake'),
              const SizedBox(width: 18),
            ],
            GearCircle(
                key: const Key('stage.gear'),
                gear: bus.text(Keys.gear),
                stale: bus.stale(Keys.gear)),
          ]),
        ),
        if (!chargeMode)
          const Positioned(
              left: 0,
              width: side + 30,
              top: _PowerReadout.zero - _PowerReadout.up,
              height: _PowerReadout.up + _PowerReadout.down,
              child: _PowerReadout()),
        if (!moving)
          const Positioned(
              right: 0,
              width: side,
              top: _PowerReadout.zero - 18,
              child: Center(child: _OdoReadout())),
      ]),
    );
  }
}

/// The stage render with the body-paint mask, or the vector silhouette.
class StageArtLayer extends StatelessWidget {
  const StageArtLayer({super.key, required this.art, required this.tint});
  final StageArt art;
  final Color tint;

  @override
  Widget build(BuildContext context) => RecolorableImage(
        key: const Key('stage.art'),
        image: AssetImage(art.image),
        mask: art.mask == null ? null : AssetImage(art.mask!),
        tint: tint,
        fallback: CartSilhouette(body: tint),
      );
}

/// The arch; breathes while equalizing/balancing.
class _Arch extends StatefulWidget {
  const _Arch({
    super.key,
    required this.color,
    required this.gap,
    required this.fill,
    required this.pulse,
  });
  final Color color;
  final double gap;
  final double? fill;
  final bool pulse;

  @override
  State<_Arch> createState() => _ArchState();
}

class _ArchState extends State<_Arch> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 1800));

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(_Arch old) {
    super.didUpdateWidget(old);
    _sync();
  }

  void _sync() {
    if (widget.pulse && !_c.isAnimating) {
      _c.repeat(reverse: true);
    } else if (!widget.pulse && _c.isAnimating) {
      _c.stop();
      _c.value = 1;
    }
    if (!widget.pulse) _c.value = 1;
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: _c,
        builder: (context, _) => StageArch(
          color: widget.color,
          gap: widget.gap,
          fill: widget.fill,
          pulse: Curves.easeInOut.transform(_c.value),
        ),
      );
}

class _ArchSoc extends StatelessWidget {
  const _ArchSoc({required this.soc, this.rangeMiles});
  final DisplaySoc soc;

  /// Miles left (Trip meter); null hides it.
  final double? rangeMiles;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Container(
        width: 30,
        height: 30,
        decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: p.accent, width: 2.5)),
        child: Icon(Icons.bolt_rounded, size: 20, color: p.accent),
      ),
      const SizedBox(width: 10),
      SmoothNumber(
        value: soc.value,
        snap: soc.stale,
        snapDelta: kSnapSoc,
        builder: (context, v) => ValueText(fixed(v),
            key: const Key('stage.soc'),
            unit: '%',
            gap: '',
            stale: soc.stale,
            style: t.numberL,
            unitStyle: t.numberL.copyWith(color: p.text)),
      ),
      if (rangeMiles case final mi?) ...[
        const SizedBox(width: 14),
        Container(width: 2, height: 24, color: p.line),
        const SizedBox(width: 14),
        Semantics(
          label: 'Range',
          child: ValueText(fixed(mi),
              key: const Key('stage.range'),
              unit: 'mi',
              style: t.numberL.copyWith(fontWeight: FontWeight.w600),
              unitStyle: t.label),
        ),
      ],
    ]);
  }
}

class _ChargeGlyph extends StatelessWidget {
  const _ChargeGlyph({required this.color});
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
        key: const Key('stage.chargeGlyph'),
        width: 36,
        height: 36,
        decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: color, width: 2.5)),
        child: Icon(Icons.bolt_rounded,
            size: 24, color: color, semanticLabel: 'Charging'),
      );
}

class _SpeedReadout extends StatelessWidget {
  const _SpeedReadout();

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final bus = context.bus;
    final stale = bus.stale(Keys.speedMph);
    final limit = limitLine(bus.text(Keys.ctrlLimitReason));
    final limitStale = bus.stale(Keys.ctrlLimitReason);
    return Column(mainAxisSize: MainAxisSize.min, children: [
      SmoothNumber(
        value: bus.number(Keys.speedMph),
        snap: stale,
        snapDelta: kSnapMph,
        // No speed yet: a faint 0 (an em dash at this size is a bar).
        builder: (context, mph) => Text(speedText(mph) ?? '0',
            key: const Key('stage.speed'),
            maxLines: 1,
            style: t.speed
                .copyWith(color: stale || mph == null ? p.textFaint : p.text)),
      ),
      const SizedBox(height: 2),
      Text('MPH', style: t.unit.copyWith(color: p.text)),
      const SizedBox(height: 10),
      SizedBox(
        height: 30,
        child: limit == null
            ? null
            : Text(limit.text,
                key: const Key('stage.limit'),
                maxLines: 1,
                overflow: TextOverflow.fade,
                softWrap: false,
                style: t.label.copyWith(
                    color: limitStale
                        ? p.textFaint
                        : (limit.warning ? p.warn : p.textDim))),
      ),
    ]);
  }
}

class _ChargeReadout extends StatelessWidget {
  const _ChargeReadout({required this.soc, required this.charging});
  final DisplaySoc soc;
  final bool charging;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final bus = context.bus;
    // Only while charging: "Plugged in" / "Charge complete" are the
    // Charging pane's (and its tile's) to say.
    final left = durationText(bus.number(Keys.chargerMinutesLeft));
    final line = !charging ? null : (left == null ? null : 'Full in $left');
    return Column(mainAxisSize: MainAxisSize.min, children: [
      SmoothNumber(
        value: soc.value,
        snap: soc.stale,
        snapDelta: kSnapSoc,
        builder: (context, v) => SizedBox(
          width: CarStage.archWidth - 56,
          height: 132,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: ValueText(fixed(v),
                key: const Key('stage.soc'),
                unit: '%',
                gap: '',
                stale: soc.stale,
                style: t.speed,
                unitStyle: t.speed.copyWith(fontSize: 52, color: p.text)),
          ),
        ),
      ),
      const SizedBox(height: 14),
      SizedBox(
        height: 30,
        child: line == null
            ? null
            : Text(line,
                key: const Key('stage.charge'),
                style: t.label
                    .copyWith(color: p.text, fontWeight: FontWeight.w600)),
      ),
    ]);
  }
}

/// The one kW number and, just inside the arch's left leg, a thin
/// centre-zero power line: draw grows up in ink to the profile's
/// `maxDrawKw`, regen grows down in green to `maxRegenKw`; the zero tick
/// sits level with the number. Unknown or stale: the faint track only.
class _PowerReadout extends StatelessWidget {
  const _PowerReadout();

  /// Zero tick to the top (draw) and bottom (regen) of the line; regen
  /// stops short of the limit line under MPH.
  static const double up = 76, down = 58;

  /// The zero tick (and the kW number's middle), level with the speed
  /// digits; ODO matches it on the right.
  static const double zero = 172;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final bus = context.bus;
    final profile = context.dash.profile;
    final stale = bus.stale(Keys.powerKw);
    return SmoothNumber(
      value: profile.packSign(bus.number(Keys.powerKw)),
      snap: stale,
      builder: (context, kw) {
        final regen = kw != null && kw < -0.05;
        final c = stale ? p.textFaint : (regen ? p.charge : p.text);
        final v = kw == null ? null : kwText(kw).replaceAll(' kW', '');
        final live = kw != null && !stale && kw.abs() >= 0.05;
        return Semantics(
          label: 'Power',
          child: Stack(children: [
            Positioned(
              left: 0,
              width: CarStage.side,
              top: up - 30,
              height: 60,
              child: Center(
                child: ValueText(v,
                    key: const Key('stage.kw'),
                    unit: 'kW',
                    stale: stale,
                    color: c,
                    style: context.type.numberL,
                    unitStyle: context.type.label.copyWith(color: c)),
              ),
            ),
            Positioned(
              left: CarStage.side + 12,
              width: 16,
              top: 0,
              bottom: 0,
              child: PowerLine(
                key: const Key('stage.power'),
                draw: live && !regen ? (kw / profile.maxDrawKw).clamp(0, 1) : 0,
                regen:
                    live && regen ? (-kw / profile.maxRegenKw).clamp(0, 1) : 0,
                drawColor: p.text,
                regenColor: p.charge,
                track: p.line,
                tick: stale || kw == null ? p.textFaint : p.textDim,
                up: up,
                down: down,
              ),
            ),
          ]),
        );
      },
    );
  }
}

/// A vertical zero-centred line: [draw] (0..1) fills up from the zero
/// tick, [regen] (0..1) fills down, over a thin [track]. [up] : [down] sets
/// where along the line the zero sits.
class PowerLine extends StatelessWidget {
  const PowerLine({
    super.key,
    required this.draw,
    required this.regen,
    required this.drawColor,
    required this.regenColor,
    required this.track,
    required this.tick,
    this.up = 1,
    this.down = 1,
  });
  final double draw;
  final double regen;
  final Color drawColor;
  final Color regenColor;
  final Color track;
  final Color tick;
  final double up;
  final double down;

  @override
  Widget build(BuildContext context) =>
      CustomPaint(painter: _PowerLinePainter(this), size: Size.infinite);
}

class _PowerLinePainter extends CustomPainter {
  _PowerLinePainter(this.w);
  final PowerLine w;

  @override
  void paint(Canvas canvas, Size size) {
    // Zero where the two reaches meet; 3 px left for the round caps.
    final x = size.width / 2;
    final mid = size.height * w.up / (w.up + w.down);
    canvas.drawLine(
        Offset(x, 3),
        Offset(x, size.height - 3),
        Paint()
          ..color = w.track
          ..strokeWidth = 2
          ..strokeCap = StrokeCap.round);
    final fill = Paint()
      ..strokeWidth = 6
      ..strokeCap = StrokeCap.round;
    if (w.draw > 0) {
      canvas.drawLine(Offset(x, mid), Offset(x, mid - (mid - 3) * w.draw),
          fill..color = w.drawColor);
    }
    if (w.regen > 0) {
      canvas.drawLine(
          Offset(x, mid),
          Offset(x, mid + (size.height - mid - 3) * w.regen),
          fill..color = w.regenColor);
    }
    canvas.drawLine(
        Offset(0, mid),
        Offset(size.width, mid),
        Paint()
          ..color = w.tick
          ..strokeWidth = 2
          ..strokeCap = StrokeCap.round);
  }

  @override
  bool shouldRepaint(_PowerLinePainter old) =>
      old.w.draw != w.draw ||
      old.w.regen != w.regen ||
      old.w.drawColor != w.drawColor ||
      old.w.regenColor != w.regenColor ||
      old.w.track != w.track ||
      old.w.tick != w.tick ||
      old.w.up != w.up ||
      old.w.down != w.down;
}

class _OdoReadout extends StatelessWidget {
  const _OdoReadout();

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final bus = context.bus;
    final km = bus.number(Keys.ctrlOdometerKm);
    final stale = bus.stale(Keys.ctrlOdometerKm);
    return SmoothNumber(
      value: km == null ? null : km / kmPerMile,
      snap: stale,
      snapDelta: kSnapMiles,
      builder: (context, mi) => Semantics(
        label: 'Odometer',
        child: Column(children: [
          ValueText(fixed(mi, 1),
              key: const Key('stage.odo'),
              stale: stale,
              style: context.type.numberL),
          Text('ODO',
              style: context.type.caption.copyWith(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 2.5,
                  color: p.textDim)),
        ]),
      ),
    );
  }
}
