import 'dart:math' as math;

import 'package:cart_core/cart_core.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:sky/sky.dart';

import '../bus_model.dart';
import '../cart_profile.dart';
import '../charge_stage.dart';
import '../dash_controller.dart';
import '../format.dart';
import '../info_side.dart';
import '../sky/sky_context.dart';
import 'rail.dart';
import 'status_bar.dart';

/// The car stage (544 px on the driver-info side; it gives way to the
/// driving HUD while an app has focus): the cart inside the arch frame,
/// standing in the theme's scene (Classic: the wireframe ground grid;
/// Island: sky, sea and sand lit by the sun). The scene is not the stage's:
/// it is behind the whole screen ([ShellScenery]), lined up so the cart
/// stands on its ground; the stage itself is see-through. Each fact appears
/// here once:
///
/// - SOC on top of the arch (inside it, big, while charging), and beside
///   it the range estimate from the Trip meter (not while charging, and
///   only while the SOC is known and fresh);
/// - speed + MPH inside the arch, and the limit reason as one quiet line
///   under MPH only while something limits;
/// - kW on the arch's outer side (towards the screen edge with the stage
///   on the left, towards the rail with it on the right) with a thin
///   centre-zero power line inside the arch (draw up, regen down in
///   green);
/// - ODO, small, under the cart while parked.
///
/// The gear letter and the telltales (parking brake, brake pedal,
/// headlights) are in the status bar ([DriveTelltales]), so the stage is
/// 15 % narrower than it was (640 px) and Home's widgets get the width.
///
/// On the right ([InfoSide.right]) the layout is mirrored: the arch keeps
/// its 28 px margin on the pane's side and the kW column moves to the
/// rail's side. The cart render itself is never mirrored (it is lit and
/// drawn for one side, and the sun in the Island scene stays put).
///
/// Driving: blue arch. Charging or plugged in (and not moving): green arch,
/// rising fill, SOC in the arch and time to full under it; while the
/// charger reports (fresh) that it is charging, soft bands rise from the
/// bottom of the arch to the level, behind the cart (static under reduced
/// motion or while the app is hidden).
class CarStage extends StatelessWidget {
  const CarStage({super.key, this.side = InfoSide.left});

  /// The screen edge the stage is on; it sets which way it is mirrored.
  final InfoSide side;

  static const double width = 544;
  // Owner, 2026-10-27: the arch and cart are centred in the stage; the kW
  // read-out moved inside the arch, beside its power line, so no column
  // beside the arch pushes the cart off centre.
  static const double archWidth = 440, archTop = 52, archHeight = 560;
  static const double archLeft = (width - archWidth) / 2;

  /// The arch's (and the cart's) centre line: the stage's middle.
  static const double centre = width / 2;

  /// The cart render's box (aspect 0.8), bottom at [cartBottom].
  static const double cartWidth = 280, cartHeight = 350, cartBottom = 604;

  /// The arch's left edge. Centred, so the same on either side; [side]
  /// only picks which leg carries the power line and kW.
  static double archLeftFor(InfoSide side) => archLeft;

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
    final pulse = charging && isPostCharge(stage);
    final lights = bus.flag(Keys.bodyLights) ?? false;
    // The relay box's light functions, from its readback (fresh only).
    bool lit(String id) {
      final s = bus[Keys.accessory(id)];
      return s != null && s.isFresh && (s.asBool ?? false);
    }

    final high = lit('light.high_beam');
    // Post-charge (equalize / balance) is blue: the pack is full.
    final chargeColor = pulse ? p.accent : p.charge;
    final archColor = chargeMode ? chargeColor : p.accent;
    // The rising charge animation: only on a fresh "charging".
    final surge = chargeMode && charging && !bus.stale(Keys.chargerCharging);
    final range =
        chargeMode || soc.stale ? null : dash.trip.meter.rangeMiles(soc.value);
    final archLeft = archLeftFor(side);
    final centre = archLeft + archWidth / 2;

    return _ArchGapScope(
        child: ClipRect(
      child: Stack(clipBehavior: Clip.none, children: [
        Positioned(
          left: archLeft,
          top: archTop,
          width: archWidth,
          height: archHeight,
          // Driving, the gap opens to the SOC / range label as laid out
          // (it widens with "100%" and two-digit miles) plus a margin, so
          // the line never runs under the bolt or "mi".
          child: Builder(
            builder: (context) => ValueListenableBuilder<double?>(
              valueListenable: _ArchGapScope.of(context),
              builder: (context, label, _) => _Arch(
                key: const Key('stage.arch'),
                color: archColor,
                gap: chargeMode
                    ? 64
                    : math.max(range == null ? 176 : 316,
                        label == null ? 0 : label + 2 * _labelMargin),
                fill: chargeMode ? (soc.value ?? 0) / 100 : null,
                surge: surge,
                breathe: pulse,
              ),
            ),
          ),
        ),
        // The cart, seated on the grid by a soft contact shadow; the
        // render's cropped bottom edge fades into the ground.
        // Rope lights and underglow: a pool of light on the ground the
        // cart sits on.
        Positioned(
            left: centre - 230,
            top: cartBottom - 66,
            width: 460,
            height: 84,
            child: CartGroundGlow(
                key: const Key('stage.ground'),
                rope: lit('light.rope'),
                underglow: lit('light.underglow'))),
        Positioned(
            left: centre - 162,
            top: cartBottom - 30,
            width: 324,
            height: 58,
            child: const ContactShadow()),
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
                        on: lights || lit('light.low_beam'),
                        lamps: art.headlights,
                        beams: art.beams,
                        beamTo: art.beamTo),
                  if (p.isNight)
                    HeadlightGlow(
                        key: const Key('stage.highbeam'),
                        on: high,
                        high: true,
                        color: CartAccentLights.highWhite,
                        lamps: art.headlights,
                        beams: art.beams,
                        beamTo: art.beamTo),
                  CartAccentLights(
                      key: const Key('stage.accents'),
                      lamps: art.headlights,
                      running: lit('light.running'),
                      high: high,
                      overhead: lit('light.overhead')),
                ]),
              ),
            ),
          ),
        ),
        // On top of the arch: SOC (driving) or the charge glyph.
        Positioned(
          left: centre - 230,
          width: 460,
          top: archTop - 25,
          height: 50,
          child: Center(
              child: chargeMode
                  ? _OpenCharging(
                      key: const Key('stage.openCharging.glyph'),
                      child: _ChargeGlyph(color: chargeColor))
                  : Builder(
                      builder: (context) => _ReportWidth(
                          to: _ArchGapScope.of(context),
                          child: _ArchSoc(soc: soc, rangeMiles: range)))),
        ),
        Positioned(
          left: archLeft,
          width: archWidth,
          top: readoutTop,
          child: chargeMode
              ? _OpenCharging(
                  key: const Key('stage.openCharging'),
                  child: _ChargeReadout(soc: soc, charging: charging))
              : const _SpeedReadout(),
        ),
        if (!chargeMode)
          Positioned(
              left: switch (side) {
                InfoSide.left => archLeft,
                InfoSide.right => archLeft + archWidth - _PowerReadout.width,
              },
              width: _PowerReadout.width,
              top: _PowerReadout.zero - _PowerReadout.up,
              height: _PowerReadout.up + _PowerReadout.down,
              child: _PowerReadout(side: side)),
        // ODO, small, on the ground under the cart.
        if (!moving)
          Positioned(
              left: archLeft,
              width: archWidth,
              top: cartBottom + 2,
              height: 48,
              child: const Center(child: _OdoReadout())),
      ]),
    ));
  }
}

/// Clear space (px) each side of the SOC / range label in the arch's top.
const double _labelMargin = 14;

/// Holds the arch label's laid-out width for the arch's gap.
class _ArchGapScope extends StatefulWidget {
  const _ArchGapScope({required this.child});
  final Widget child;

  static ValueNotifier<double?> of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_ArchGapInherited>()!.width;

  @override
  State<_ArchGapScope> createState() => _ArchGapScopeState();
}

class _ArchGapScopeState extends State<_ArchGapScope> {
  final _width = ValueNotifier<double?>(null);

  @override
  void dispose() {
    _width.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      _ArchGapInherited(width: _width, child: widget.child);
}

class _ArchGapInherited extends InheritedWidget {
  const _ArchGapInherited({required this.width, required super.child});
  final ValueNotifier<double?> width;

  @override
  bool updateShouldNotify(_ArchGapInherited old) => old.width != width;
}

/// Reports [child]'s laid-out width to [to] after the frame (a listener
/// may not rebuild during layout). The last width stays when the label is
/// gone (charging uses its own gap).
class _ReportWidth extends SingleChildRenderObjectWidget {
  const _ReportWidth({required this.to, super.child});
  final ValueNotifier<double?> to;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderReportWidth(to);

  @override
  void updateRenderObject(BuildContext context, _RenderReportWidth r) =>
      r.to = to;
}

class _RenderReportWidth extends RenderProxyBox {
  _RenderReportWidth(this.to);
  ValueNotifier<double?> to;

  @override
  void performLayout() {
    super.performLayout();
    final w = size.width;
    if (to.value == w) return;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (attached) to.value = w;
    });
  }
}

/// The light for a scene from the sun context and the moon (null without
/// sun data: the scene then stands in a light that matches the palette).
SceneLight? sceneLightFor(Sky? s, [MoonNow? moon]) => s == null
    ? null
    : SceneLight(
        sunElevationDeg: s.sun.elevationDeg,
        sunAzimuthDeg: s.sun.azimuthDeg,
        rising: s.at.isBefore(s.day.solarNoon),
        moonPhase: s.moon.phase,
        moonIllumination: s.moon.illumination,
        moonAltitudeDeg: moon?.position.altitudeDeg,
        moonAzimuthDeg: moon?.position.azimuthDeg ?? 180,
        moonLimbDeg: moon?.position.brightLimbScreenDeg);

/// The theme's scene behind the whole screen ([StageBackdrop]): under the
/// status bar, the stage, Home's widgets, the panes and the rail, lined up
/// so the cart stands on its ground ([SceneFrame]: the stage's centre line
/// on the driver-info [side], the cart's wheels at [CarStage.cartBottom]).
/// Classic's grid takes no context; the Island scene is lit by the sun
/// context, and only this layer rebuilds when the sun moves (once a
/// minute), never with the bus or the widgets over it. Its own repaint
/// boundary, so nothing above repaints it.
class ShellScenery extends StatelessWidget {
  const ShellScenery({super.key, this.side = InfoSide.left});
  final InfoSide side;

  /// Where the cart stands on a [size] screen.
  static SceneFrame frameFor(Size size, InfoSide side) {
    final centre = switch (side) {
      InfoSide.left => CarStage.centre,
      InfoSide.right =>
        size.width - Rail.width - CarStage.width + CarStage.centre,
    };
    return SceneFrame(
        focusX: centre / size.width,
        ground: (StatusBar.height + CarStage.cartBottom) / size.height);
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
        key: const Key('shell.scenery'),
        child: LayoutBuilder(builder: (context, box) {
          final frame = frameFor(box.biggest, side);
          // Only a scene lit by the real sun follows the sky.
          if (!context.themePack.scene.followsSky) {
            return StageBackdrop(frame: frame);
          }
          final sky = context.dash.sky;
          return ListenableBuilder(
            listenable: sky,
            builder: (context, _) => StageBackdrop(
                light: sceneLightFor(sky.sky, sky.moon), frame: frame),
          );
        }),
      );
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
  late final AppLifecycleListener _life;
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
    _life = AppLifecycleListener(onStateChange: (_) => setState(_sync));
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
    // 32 px until 2026-10-26; about 15 % larger since (owner: wider
    // driver info).
    // The charge % glows with the theme (it rarely changes).
    final big = t.numberL.copyWith(fontSize: 36, shadows: p.glowFor(p.text));
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Container(
        width: 38,
        height: 38,
        decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: p.accent, width: 2.5)),
        child: Icon(Icons.bolt_rounded, size: 25, color: p.accent),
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
        Container(width: 2, height: 32, color: p.line),
        const SizedBox(width: 14),
        // An estimate (the pack's charge over recent Wh/mi), so it says
        // so: on the cart, "27 mi" read as the trip's distance.
        Semantics(
          label: 'Estimated range',
          child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text('est ',
                    key: const Key('stage.rangeEst'),
                    style: t.label.copyWith(fontSize: 24)),
                ValueText(fixed(mi),
                    key: const Key('stage.range'),
                    unit: 'mi',
                    style: big.copyWith(fontWeight: FontWeight.w600),
                    unitStyle: t.label.copyWith(fontSize: 29)),
              ]),
        ),
      ],
    ]);
  }
}

/// While charging, the bolt on the arch and the charge readout in the
/// speed's place open the Charging app.
class _OpenCharging extends StatelessWidget {
  const _OpenCharging({super.key, required this.child});
  final Widget child;

  static const appId = 'builtin.charging';

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: 'Open Charging',
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => context.dashRead.open(appId),
          child: child,
        ),
      );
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
    final off = bus.cartOff;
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
      // 24 px until 2026-10-26, about 15 % larger since; still about 16 px
      // clear of the cart's roof.
      SizedBox(
        height: 34,
        // The key is off: one quiet line where the limit goes.
        child: off
            ? Text('Cart off',
                key: const Key('stage.cartOff'),
                maxLines: 1,
                softWrap: false,
                style: t.label.copyWith(fontSize: 27, color: p.textDim))
            : limit == null
                ? null
                : Text(limit.text,
                    key: const Key('stage.limit'),
                    maxLines: 1,
                    overflow: TextOverflow.fade,
                    softWrap: false,
                    style: t.label.copyWith(
                        fontSize: 27,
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
    // Post-charge (equalize / balance): the pack is full and "Full in 0 m"
    // would be wrong, so say what the charger is doing, in blue.
    final post = postChargeLine(stage);
    final line = !charging
        ? null
        : chargeCountdownLine(stage, bus.number(Keys.chargerMinutesLeft),
            soc: soc.value);
    return Column(mainAxisSize: MainAxisSize.min, children: [
      SmoothNumber(
        value: soc.value,
        snap: soc.stale,
        snapDelta: kSnapSoc,
        builder: (context, v) => SizedBox(
          width: CarStage.archWidth - 56,
          // Sized so the "Full in" line below stays clear of the cart's
          // roof (the render's top edge sits about 120 px under this box).
          height: 128,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: ValueText(fixed(v),
                key: const Key('stage.soc'),
                unit: '%',
                gap: '',
                stale: soc.stale,
                // The theme's glow on the charge %, which rarely changes;
                // the moving speed does not glow (its cost is unmeasured
                // on the head unit).
                style:
                    t.speed.copyWith(fontSize: 128, shadows: p.glowFor(p.text)),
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

/// The one kW number in the column on the arch's outer side and, just
/// inside that leg of the arch, a thin centre-zero power line: draw grows
/// up in ink to the profile's `maxDrawKw`, regen grows down in green to
/// `maxRegenKw`; the zero tick sits level with the number. Unknown or
/// stale: the faint track only.
class _PowerReadout extends StatelessWidget {
  const _PowerReadout({required this.side});
  final InfoSide side;

  /// Inside the arch, from its outer leg to just short of the speed
  /// digits: the power line, then the kW number beside it.
  static const double width = 140;

  /// The kW number's box, beside the line.
  static const double _number = 104;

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
      value: bus.number(Keys.powerKw),
      snap: stale,
      builder: (context, kw) {
        final regen = kw != null && kw < -0.05;
        final c = stale ? p.textFaint : (regen ? p.charge : p.text);
        final v = kw == null ? null : kwText(kw).replaceAll(' kW', '');
        final live = kw != null && !stale && kw.abs() >= 0.05;
        // The line 12 px inside the outer leg, the number beside it.
        final (numberLeft, lineLeft, align) = switch (side) {
          InfoSide.left => (12.0 + 16 + 6, 12.0, Alignment.centerLeft),
          InfoSide.right => (
              width - 12 - 16 - 6 - _number,
              width - 12 - 16,
              Alignment.centerRight
            ),
        };
        return Semantics(
          label: 'Power',
          child: Stack(children: [
            Positioned(
              left: numberLeft,
              width: _number,
              top: up - 20,
              height: 40,
              // Shrinks a long reading ("−12.4 kW") to its box rather than
              // running into the speed digits.
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: align,
                child: ValueText(v,
                    key: const Key('stage.kw'),
                    unit: 'kW',
                    stale: stale,
                    color: c,
                    style: context.type.numberL.copyWith(fontSize: 24),
                    unitStyle: context.type.label.copyWith(color: c)),
              ),
            ),
            Positioned(
              left: lineLeft,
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

/// How opaque the backing behind the odometer is.
const double odoBackingAlpha = .7;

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
        color: p.textDim);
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
      // A soft backing in the page colour: the small words stay readable
      // over any theme's scene, its grid lines included
      // ([odoBackingAlpha], tested against every scene).
      builder: (context, mi) => Semantics(
        label: 'Odometer',
        child: DecoratedBox(
          key: const Key('stage.odoBacking'),
          decoration: BoxDecoration(
              color: p.background.withValues(alpha: odoBackingAlpha),
              borderRadius: BorderRadius.circular(10)),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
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
                            color: p.textDim)),
                  ]),
            ]),
          ),
        ),
      ),
    );
  }
}
