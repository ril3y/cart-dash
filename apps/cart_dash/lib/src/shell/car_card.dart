import 'package:cart_core/cart_core.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../bus_model.dart';
import '../cart_profile.dart';
import '../dash_controller.dart';
import '../format.dart';

/// Always-visible hero (spec 6.3): the cart render (recoloured live),
/// headlight glow when `body.lights` is on, a green under-glow while
/// charging, a red one for active faults, and the readout: speed with
/// 120 px digits, gear, the power bar (regen left of zero, draw right),
/// SOC and pack V. Every text is >= 24 px (on screen while driving).
class CarCard extends StatelessWidget {
  const CarCard({super.key});

  static const double width = 440;

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    final bus = context.bus;
    final hero = dash.profile.hero;
    final lights = bus.flag(Keys.bodyLights) ?? false;
    final charging = bus.flag(Keys.chargerCharging) ?? false;
    final faulted = bus.list(Keys.faultCodes).isNotEmpty;
    // The stage is always dark, so the card always uses the night palette.
    return CartTheme(
      palette: CartPalette.night,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(24),
          child: ColoredBox(
            color: CartPalette.stage,
            child: Stack(fit: StackFit.expand, children: [
              // The art (image, recolour layer, blurred beams) repaints only
              // when it changes, not with every frame of the eased readout.
              RepaintBoundary(
                  child: Padding(
                padding: const EdgeInsets.only(bottom: _Readout.height - 8),
                child: CartArtFrame(
                  aspect: hero.aspect,
                  builder: (context, box) =>
                      Stack(fit: StackFit.expand, children: [
                    HeroArtLayer(hero: hero, tint: dash.settings.cartColor),
                    HeadlightGlow(
                        key: const Key('car.headlights'),
                        on: lights,
                        lamps: hero.headlights,
                        beams: hero.beams,
                        beamTo: hero.beamTo),
                  ]),
                ),
              )),
              // Under-glows over the art, spanning the card width (not just the
              // art box), so they have no visible side edges.
              Positioned(
                left: 0,
                right: 0,
                top: 0,
                bottom: _Readout.height - 8,
                child: Stack(fit: StackFit.expand, children: [
                  UnderGlow(color: CartPalette.night.charge, on: charging),
                  UnderGlow(color: CartPalette.night.fault, on: faulted),
                ]),
              ),
              const Positioned(left: 0, right: 0, bottom: 0, child: _Readout()),
              Positioned(top: 12, left: 14, child: _StateLine()),
            ]),
          ),
        ),
      ),
    );
  }
}

/// The hero render with the body-paint mask, or the vector silhouette.
class HeroArtLayer extends StatelessWidget {
  const HeroArtLayer({super.key, required this.hero, required this.tint});
  final HeroArt hero;
  final Color tint;

  @override
  Widget build(BuildContext context) => RecolorableImage(
        key: const Key('car.hero'),
        image: AssetImage(hero.image),
        mask: hero.mask == null ? null : AssetImage(hero.mask!),
        tint: tint,
        fallback: CartSilhouette(body: tint),
      );
}

class _StateLine extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final bus = context.bus;
    final (String label, ChipTone tone, IconData icon) = switch (()) {
      _ when bus.list(Keys.faultCodes).isNotEmpty => (
          'Fault',
          ChipTone.fault,
          Icons.error_rounded
        ),
      _ when bus.flag(Keys.chargerCharging) ?? false => (
          'Charging',
          ChipTone.charge,
          Icons.bolt_rounded
        ),
      _ when bus.moving => (
          'Driving',
          ChipTone.accent,
          Icons.navigation_rounded
        ),
      _ when bus.text(Keys.ctrlLink) == 'off' => (
          'Key off',
          ChipTone.neutral,
          Icons.key_off_rounded
        ),
      _ => ('Parked', ChipTone.neutral, Icons.local_parking_rounded),
    };
    return StatusChip(
        key: const Key('car.state'),
        label: label,
        icon: icon,
        tone: tone,
        dense: true);
  }
}

class _Readout extends StatelessWidget {
  const _Readout();

  static const double height = 162;

  /// Width of "88" in [style] (tabular figures: every two-digit speed).
  static double _twoDigits(TextStyle style) {
    final tp = TextPainter(
        text: TextSpan(text: '88', style: style),
        textDirection: TextDirection.ltr)
      ..layout();
    final w = tp.width;
    tp.dispose();
    return w.ceilToDouble();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final bus = context.bus;
    final profile = context.dash.profile;
    final soc = bus.displaySoc;
    final kw = bus.number(Keys.powerKw);
    return Container(
      height: height,
      padding: const EdgeInsets.fromLTRB(22, 4, 22, 16),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x0016181B), CartPalette.stageHigh],
          stops: [0, .16],
        ),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          // Two digits wide, right-aligned, so the gear and "mph" don't
          // shift when the speed crosses 10.
          SizedBox(
            width: _twoDigits(t.cardSpeed),
            child: SmoothNumber(
              value: bus.number(Keys.speedMph),
              snap: bus.stale(Keys.speedMph),
              snapDelta: kSnapMph,
              builder: (context, mph) => Text(speedText(mph) ?? '—',
                  key: const Key('car.speed'),
                  textAlign: TextAlign.right,
                  maxLines: 1,
                  softWrap: false,
                  style: t.cardSpeed.copyWith(
                      color: bus.stale(Keys.speedMph) ? p.textFaint : p.text)),
            ),
          ),
          const SizedBox(width: 10),
          Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(bus.text(Keys.gear) ?? '',
                      key: const Key('car.gear'),
                      style: t.title.copyWith(
                          color: bus.stale(Keys.gear) ? p.textFaint : p.text)),
                  Text('mph', style: t.label.copyWith(color: p.textDim)),
                ]),
          ),
          const Spacer(),
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                mainAxisSize: MainAxisSize.min,
                children: [
                  SmoothNumber(
                    value: soc.value,
                    snap: soc.stale,
                    snapDelta: kSnapSoc,
                    builder: (context, v) => ValueText(fixed(v),
                        key: const Key('car.soc'),
                        unit: '%',
                        stale: soc.stale,
                        style: t.numberM.copyWith(color: p.text),
                        unitStyle: t.label.copyWith(color: p.textDim)),
                  ),
                  const SizedBox(height: 4),
                  SmoothNumber(
                    value: bus.number(Keys.packVoltage),
                    snap: bus.stale(Keys.packVoltage),
                    snapDelta: kSnapVolts,
                    builder: (context, v) => ValueText(fixed(v, 1),
                        key: const Key('car.packV'),
                        unit: 'V',
                        stale: bus.stale(Keys.packVoltage),
                        style: t.numberM.copyWith(color: p.text),
                        unitStyle: t.label.copyWith(color: p.textDim)),
                  ),
                ]),
          ),
        ]),
        const SizedBox(height: 10),
        SmoothNumber(
          value: kw,
          snap: bus.stale(Keys.powerKw),
          builder: (context, v) => PowerBar(
              key: const Key('car.power'),
              kw: v,
              stale: bus.stale(Keys.powerKw),
              height: 12,
              maxDrawKw: profile.maxDrawKw,
              maxRegenKw: profile.maxRegenKw),
        ),
      ]),
    );
  }
}
