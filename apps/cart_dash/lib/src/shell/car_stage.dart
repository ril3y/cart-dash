import 'package:cart_core/cart_core.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:sky/sky.dart';

import '../bus_model.dart';
import '../charge_stage.dart';
import '../cart_profile.dart';
import '../dash_controller.dart';
import '../format.dart';

/// The persistent car stage (left 640 px): the cart inside the arch frame,
/// in front of the theme's scene (Classic: the wireframe ground grid;
/// Island: sky, sea and sand lit by the sun). Each fact appears here once:
///
/// - SOC on top of the arch (inside it, big, while charging), and beside
///   it the range estimate from the Trip meter (not while charging, and
///   only while the SOC is known and fresh);
/// - speed + MPH inside the arch, and the limit reason as one quiet line
///   under MPH only while something limits;
/// - the circled gear letter top right and, in a column under it, the
///   parking-brake telltale while
///   `drive.park_brake` is on and a brake telltale while `drive.brake_pedal`
///   is on (each only while fresh and only when the active input map has
///   checked that input on a real cart, `ctrl.inputs_verified`; unknown,
///   stale, unverified or not sensed shows nothing), then a headlight icon
///   only while the lights are on;
/// - kW (left) with a thin centre-zero power line inside the arch (draw up,
///   regen down in green);
/// - ODO, small, under the cart while parked.
///
/// Driving: blue arch. Charging or plugged in (and not moving): green arch,
/// rising fill, SOC in the arch and time to full under it; while the
/// charger reports (fresh) that it is charging, soft bands rise from the
/// bottom of the arch to the level, behind the cart (static under reduced
/// motion or while the app is hidden).
class CarStage extends StatelessWidget {
  const CarStage({super.key});

  static const double width = 640;
  static const double archLeft = 150, archTop = 52, archWidth = 390;
  static const double archHeight = 560;

  /// The arch's (and the cart's) centre line.
  static const double centre = archLeft + archWidth / 2;

  /// The cart render's box (aspect 0.8), bottom at [cartBottom].
  static const double cartWidth = 304, cartHeight = 380, cartBottom = 604;

  /// The kW column left of the arch.
  static const double side = archLeft;

  /// The arch readouts' top (speed, or SOC while charging).
  static const double readoutTop = archTop + 28;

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
    // Post-charge (equalize / balance) is blue: the pack is full.
    final chargeColor = pulse ? p.accent : p.charge;
    final archColor = chargeMode ? chargeColor : p.accent;
    // The rising charge animation: only on a fresh "charging".
    final surge = chargeMode && charging && !bus.stale(Keys.chargerCharging);
    final range =
        chargeMode || soc.stale ? null : dash.trip.meter.rangeMiles(soc.value);

    return ClipRect(
      child: Stack(clipBehavior: Clip.none, children: [
        const Positioned.fill(child: StageScenery()),
        Positioned(
          left: archLeft,
          top: archTop,
          width: archWidth,
          height: archHeight,
          child: _Arch(
            key: const Key('stage.arch'),
            color: archColor,
            gap: chargeMode ? 64 : (range == null ? 160 : 290),
            fill: chargeMode ? (soc.value ?? 0) / 100 : null,
            surge: surge,
            breathe: pulse,
          ),
        ),
        // The cart, seated on the grid by a soft contact shadow; the
        // render's cropped bottom edge fades into the ground.
        const Positioned(
            left: centre - 175,
            top: cartBottom - 30,
            width: 350,
            height: 58,
            child: ContactShadow()),
        Positioned(
          left: centre - cartWidth / 2,
          top: cartBottom - cartHeight,
          width: cartWidth,
          height: cartHeight,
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
          width: centre * 2,
          top: archTop - 23,
          height: 46,
          child: Center(
              child: chargeMode
                  ? _ChargeGlyph(color: chargeColor)
                  : _ArchSoc(soc: soc, rangeMiles: range)),
        ),
        Positioned(
          left: archLeft,
          width: archWidth,
          top: readoutTop,
          child: chargeMode
              ? _ChargeReadout(soc: soc, charging: charging)
              : const _SpeedReadout(),
        ),
        Positioned(
          top: 22,
          right: 28,
          // Telltales stack under the gear, clear of the wide arch.
          child: Column(children: [
            GearCircle(
                key: const Key('stage.gear'),
                gear: bus.text(Keys.gear),
                stale: bus.stale(Keys.gear)),
            if (park) ...[
              const SizedBox(height: 16),
              ParkingBrakeIcon(
                  key: const Key('stage.park_brake'),
                  size: 32,
                  color: context.palette.fault,
                  label: 'Parking brake'),
            ],
            if (pedal) ...[
              const SizedBox(height: 16),
              const BrakeIcon(
                  key: Key('stage.brake'), size: 32, label: 'Brake on'),
            ],
            if (lamp) ...[
              const SizedBox(height: 16),
              const HeadlampIcon(
                  key: Key('stage.headlights'),
                  size: 32,
                  label: 'Headlights on'),
            ],
          ]),
        ),
        if (!chargeMode)
          const Positioned(
              left: 0,
              width: side + 30,
              top: _PowerReadout.zero - _PowerReadout.up,
              height: _PowerReadout.up + _PowerReadout.down,
              child: _PowerReadout()),
        // ODO, small, on the ground under the cart.
        if (!moving)
          const Positioned(
              left: archLeft,
              width: archWidth,
              top: cartBottom + 2,
              height: 48,
              child: Center(child: _OdoReadout())),
      ]),
    );
  }
}

/// The light for a scene from the sun context (null without sun data: the
/// scene then stands in a light that matches the palette).
SceneLight? sceneLightFor(Sky? s) => s == null
    ? null
    : SceneLight(
        sunElevationDeg: s.sun.elevationDeg,
        sunAzimuthDeg: s.sun.azimuthDeg,
        rising: s.at.isBefore(s.day.solarNoon),
        moonPhase: s.moon.phase,
        moonIllumination: s.moon.illumination);

/// What is behind the cart: the theme's scene ([StageBackdrop]). Classic's
/// grid takes no context; the Island scene is lit by the sun context and
/// only this layer rebuilds when the sun moves (once a minute), never with
/// the bus.
class StageScenery extends StatelessWidget {
  const StageScenery({super.key});

  @override
  Widget build(BuildContext context) {
    if (context.themePack.scene == StageScene.grid) {
      return const StageBackdrop();
    }
    final sky = context.dash.sky;
    return ListenableBuilder(
      listenable: sky,
      builder: (context, _) => StageBackdrop(light: sceneLightFor(sky.sky)),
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

/// The arch and its charge level. One repeating controller drives the
/// level: rising bands while [surge] (charging), breathing while
/// [breathe] (equalizing/balancing). It runs only while one of those is
/// on, the platform allows motion (`MediaQuery.disableAnimations` off) and
/// the app is in front; otherwise the level is static. Frames repaint the
/// level's own layer only (see [StageArch]); nothing rebuilds.
class _Arch extends StatefulWidget {
  const _Arch({
    super.key,
    required this.color,
    required this.gap,
    required this.fill,
    required this.surge,
    required this.breathe,
  });
  final Color color;
  final double gap;
  final double? fill;
  final bool surge;
  final bool breathe;

  /// One surge (and one breath).
  static const Duration period = Duration(milliseconds: 2600);

  @override
  State<_Arch> createState() => _ArchState();
}

class _ArchState extends State<_Arch> with SingleTickerProviderStateMixin {
  late final AnimationController _c =
      AnimationController(vsync: this, duration: _Arch.period);
  late final AppLifecycleListener _life =
      AppLifecycleListener(onStateChange: (_) => setState(_sync));
  bool _still = false;

  bool get _visible => switch (SchedulerBinding.instance.lifecycleState) {
        AppLifecycleState.hidden ||
        AppLifecycleState.paused ||
        AppLifecycleState.detached =>
          false,
        _ => true,
      };

  bool get _run =>
      widget.fill != null &&
      (widget.surge || widget.breathe) &&
      !_still &&
      _visible;

  @override
  void initState() {
    super.initState();
    _life;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _still = MediaQuery.disableAnimationsOf(context);
    _sync();
  }

  @override
  void didUpdateWidget(_Arch old) {
    super.didUpdateWidget(old);
    _sync();
  }

  void _sync() {
    final run = _run;
    if (run && !_c.isAnimating) {
      _c.repeat();
    } else if (!run && _c.isAnimating) {
      _c.stop();
    }
    _running = run;
  }

  /// Whether the level gets the phase (it repaints from it, no rebuilds).
  bool _running = false;

  @override
  void dispose() {
    _life.dispose();
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => StageArch(
        color: widget.color,
        gap: widget.gap,
        fill: widget.fill,
        phase: _running ? _c : null,
        surge: widget.surge,
        breathe: widget.breathe,
        fillKey: const Key('stage.chargeFlow'),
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
    final big = t.numberL.copyWith(fontSize: 32);
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Container(
        width: 34,
        height: 34,
        decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: p.accent, width: 2.5)),
        child: Icon(Icons.bolt_rounded, size: 22, color: p.accent),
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
            style: big,
            unitStyle: big.copyWith(color: p.text)),
      ),
      if (rangeMiles case final mi?) ...[
        const SizedBox(width: 14),
        Container(width: 2, height: 28, color: p.line),
        const SizedBox(width: 14),
        Semantics(
          label: 'Range',
          child: ValueText(fixed(mi),
              key: const Key('stage.range'),
              unit: 'mi',
              style: big.copyWith(fontWeight: FontWeight.w600),
              unitStyle: t.label.copyWith(fontSize: 26)),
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
        width: 40,
        height: 40,
        decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: color, width: 2.5)),
        child: Icon(Icons.bolt_rounded,
            size: 27, color: color, semanticLabel: 'Charging'),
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
      const SizedBox(height: 6),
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
    final stage = bus.text(Keys.chargerStage);
    final minutes = bus.number(Keys.chargerMinutesLeft);
    final left = durationText(minutes);
    // Post-charge (equalize / balance): the pack is full and "Full in 0 m"
    // would be wrong, so say what the charger is doing, in blue.
    final post = postChargeLine(stage);
    final line = !charging
        ? null
        : post ??
            (minutes != null && minutes <= 0
                ? 'Topping off'
                : (left == null ? null : 'Full in $left'));
    return Column(mainAxisSize: MainAxisSize.min, children: [
      SmoothNumber(
        value: soc.value,
        snap: soc.stale,
        snapDelta: kSnapSoc,
        builder: (context, v) => SizedBox(
          width: CarStage.archWidth - 56,
          // Sized so the "Full in" line below stays clear of the cart's
          // roof (the render's top edge sits about 90 px under this box).
          height: 128,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: ValueText(fixed(v),
                key: const Key('stage.soc'),
                unit: '%',
                gap: '',
                stale: soc.stale,
                style: t.speed.copyWith(fontSize: 128),
                unitStyle: t.speed.copyWith(fontSize: 50, color: p.text)),
          ),
        ),
      ),
      const SizedBox(height: 4),
      SizedBox(
        height: 30,
        child: line == null
            ? null
            : Text(line,
                key: const Key('stage.charge'),
                style: t.label.copyWith(
                    color: post != null ? p.accent : p.text,
                    fontWeight: FontWeight.w600)),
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
  /// digits.
  static const double zero = 166;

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
    final caption = context.type.caption.copyWith(
        fontSize: 11,
        fontWeight: FontWeight.w700,
        letterSpacing: 3,
        color: p.textFaint);
    Widget rule() => Container(
        width: 28,
        height: 1,
        decoration: BoxDecoration(
            gradient: LinearGradient(
                colors: [p.textFaint.withValues(alpha: 0), p.textFaint])));
    return SmoothNumber(
      value: km == null ? null : km / kmPerMile,
      snap: stale,
      snapDelta: kSnapMiles,
      builder: (context, mi) => Semantics(
        label: 'Odometer',
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          // ── ODOMETER ──, hairlines fading in towards the word.
          Row(mainAxisSize: MainAxisSize.min, children: [
            rule(),
            const SizedBox(width: 10),
            Text('ODOMETER', style: caption),
            const SizedBox(width: 7),
            Transform.flip(flipX: true, child: rule()),
          ]),
          const SizedBox(height: 2),
          Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                ValueText(fixed(mi, 1),
                    key: const Key('stage.odo'),
                    stale: stale,
                    style: context.type.numberM
                        .copyWith(fontSize: 22, color: p.textDim)),
                const SizedBox(width: 5),
                Text('mi',
                    style: context.type.caption.copyWith(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: p.textFaint)),
              ]),
        ]),
      ),
    );
  }
}
