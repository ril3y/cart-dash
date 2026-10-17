import 'package:cart_core/cart_core.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../bus_model.dart';
import '../cart_profile.dart';
import '../dash_controller.dart';
import '../format.dart';

/// Always-visible hero: the cart render (recoloured live), headlight glow
/// when `body.lights` is on, a green under-glow while charging, a red one
/// for active faults, and a compact readout.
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
              Padding(
                padding: const EdgeInsets.only(bottom: 70),
                child: CartArtFrame(
                  aspect: hero.aspect,
                  builder: (context, box) =>
                      Stack(fit: StackFit.expand, children: [
                    HeroArtLayer(hero: hero, tint: dash.settings.cartColor),
                    UnderGlow(color: CartPalette.night.charge, on: charging),
                    UnderGlow(color: CartPalette.night.fault, on: faulted),
                    HeadlightGlow(
                        key: const Key('car.headlights'),
                        on: lights,
                        lamps: hero.headlights,
                        beamTo: hero.beamTo),
                  ]),
                ),
              ),
              const Positioned(left: 0, right: 0, bottom: 0, child: _Readout()),
              Positioned(top: 16, left: 18, child: _StateLine()),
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
        key: const Key('car.state'), label: label, icon: icon, tone: tone);
  }
}

class _Readout extends StatelessWidget {
  const _Readout();

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final bus = context.bus;
    final soc = bus.number(Keys.packSocPct);
    return Container(
      height: 70,
      padding: const EdgeInsets.symmetric(horizontal: 22),
      decoration: const BoxDecoration(
        color: CartPalette.stageHigh,
      ),
      child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
        ValueText(speedText(bus.number(Keys.speedMph)),
            unit: 'mph',
            stale: bus.stale(Keys.speedMph),
            style: t.numberL.copyWith(color: p.text),
            unitStyle: t.label.copyWith(color: p.textDim)),
        const SizedBox(width: 16),
        Text(bus.text(Keys.gear) ?? '',
            style: t.title.copyWith(color: p.textDim)),
        const Spacer(),
        Icon(Icons.battery_std_rounded, size: 26, color: p.textDim),
        const SizedBox(width: 6),
        ValueText(fixed(soc),
            unit: '%',
            stale: bus.stale(Keys.packSocPct),
            style: t.numberM.copyWith(color: p.text),
            unitStyle: t.label.copyWith(color: p.textDim)),
      ]),
    );
  }
}
