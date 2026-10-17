import 'package:cart_core/cart_core.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../bus_model.dart';
import '../cart_profile.dart';
import '../backend.dart';
import '../dash_controller.dart';
import '../format.dart';

const _phases = ['Bulk', 'Absorb', 'Finish', 'Equalize'];

int? phaseIndex(String? stage) => switch (stage) {
      'bulk' => 0,
      'absorb' => 1,
      'finish' => 2,
      'equalize' || 'balance' => 3,
      _ => null,
    };

/// Charging: see-through side view with the one generic pack slab under the
/// middle bench (fills with SOC, pulses during equalize/balance), big %,
/// volts/amps, phase track, time to full, and hold-to-confirm
/// Start / Stop / Equalize (ConfirmedIntent; M0: sim only, logged).
class ChargingScreen extends StatefulWidget {
  const ChargingScreen({super.key});

  @override
  State<ChargingScreen> createState() => _ChargingScreenState();
}

class _ChargingScreenState extends State<ChargingScreen> {
  String? _note;
  bool _noteIsError = false;

  /// The hold in progress; cart_core times it from here to the release.
  ChargerHold? _hold;

  void _begin(ChargerCommandPort? port, ChargerCommand c) =>
      _hold = port?.beginHold(c);

  Future<void> _confirm(ChargerCommandPort? port, ChargerCommand c) async {
    final hold = _hold;
    _hold = null;
    if (port == null || hold == null || hold.command != c) return;
    try {
      final note = await port.release(hold);
      if (!mounted) return;
      setState(() {
        _note = '${_label(c)}: $note';
        _noteIsError = false;
      });
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _note = '${_label(c)} refused: ${e is IntentRejected ? e.reason : e}';
        _noteIsError = true;
      });
    }
  }

  static String _label(ChargerCommand c) => switch (c) {
        ChargerCommand.start => 'Start',
        ChargerCommand.stop => 'Stop',
        ChargerCommand.equalize => 'Equalize',
      };

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final bus = context.bus;
    final dash = context.dash;
    final port = ChargerCommandScope.of(context);
    final stage = bus.text(Keys.chargerStage);
    final charging = bus.flag(Keys.chargerCharging) ?? false;
    final ac = bus.flag(Keys.chargerAcPresent) ?? false;
    final released = bus.flag(Keys.chargerReleased) ?? false;
    final chargerSoc = bus.number(Keys.chargerSocPct);
    final soc = charging
        ? (chargerSoc ?? bus.number(Keys.packSocPct))
        : (bus.number(Keys.packSocPct) ?? chargerSoc);
    final socStale =
        charging ? bus.stale(Keys.chargerSocPct) : bus.stale(Keys.packSocPct);
    final idx = phaseIndex(stage);
    final pulse = stage == 'equalize' || stage == 'balance';
    final complete = !charging && ac && (soc ?? 0) >= 99.5;

    String? reason(ChargerCommand c) {
      if (port == null) return 'not available here';
      final r = port.blockedReason(c);
      if (r != null) return r;
      if (c == ChargerCommand.start && charging) return 'already charging';
      if (c == ChargerCommand.stop && !charging) return 'not charging';
      if (c == ChargerCommand.equalize && pulse) return 'already equalizing';
      if (c != ChargerCommand.stop && !ac) return 'not plugged in';
      return null;
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Expanded(
        child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Expanded(
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: _SideView(
                      side: dash.profile.side,
                      soc: soc,
                      charging: charging,
                      pulse: pulse,
                      stale: socStale,
                      plugged: ac,
                    ),
                  ),
                  const SizedBox(height: 18),
                  PhaseTrack(
                      key: const Key('charging.phases'),
                      steps: _phases,
                      active: idx,
                      complete: complete),
                ]),
          ),
          const SizedBox(width: 16),
          SizedBox(
            width: 250,
            child: _ChargeFacts(
              soc: soc,
              socStale: socStale,
              stage: stage,
              charging: charging,
              plugged: ac,
              released: released,
              complete: complete,
              socFromCharger: charging && chargerSoc != null,
            ),
          ),
        ]),
      ),
      const SizedBox(height: 16),
      Row(children: [
        Expanded(
          child: HoldToConfirmButton(
            key: const Key('charging.start'),
            label: 'Start',
            icon: Icons.play_arrow_rounded,
            tone: ChipTone.charge,
            hold: IntentIssuer.minHold,
            disabledReason: reason(ChargerCommand.start),
            onHoldStart: () => _begin(port, ChargerCommand.start),
            onHoldCancel: () => _hold = null,
            onConfirmed: (_) => _confirm(port, ChargerCommand.start),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: HoldToConfirmButton(
            key: const Key('charging.stop'),
            label: 'Stop',
            icon: Icons.stop_rounded,
            tone: ChipTone.warn,
            hold: IntentIssuer.minHold,
            disabledReason: reason(ChargerCommand.stop),
            onHoldStart: () => _begin(port, ChargerCommand.stop),
            onHoldCancel: () => _hold = null,
            onConfirmed: (_) => _confirm(port, ChargerCommand.stop),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: HoldToConfirmButton(
            key: const Key('charging.equalize'),
            label: 'Equalize',
            icon: Icons.waves_rounded,
            tone: ChipTone.accent,
            hold: IntentIssuer.minHold,
            disabledReason: reason(ChargerCommand.equalize),
            onHoldStart: () => _begin(port, ChargerCommand.equalize),
            onHoldCancel: () => _hold = null,
            onConfirmed: (_) => _confirm(port, ChargerCommand.equalize),
          ),
        ),
      ]),
      SizedBox(
        height: 30,
        child: Align(
          alignment: Alignment.bottomLeft,
          child: Text(
            _note ?? '',
            key: const Key('charging.note'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: t.caption.copyWith(color: _noteIsError ? p.warn : p.textDim),
          ),
        ),
      ),
    ]);
  }
}

class _SideView extends StatelessWidget {
  const _SideView({
    required this.side,
    required this.soc,
    required this.charging,
    required this.pulse,
    required this.stale,
    required this.plugged,
  });

  final SideArt side;
  final double? soc;
  final bool charging, pulse, stale, plugged;

  @override
  Widget build(BuildContext context) {
    final tint = context.dash.settings.cartColor;
    final green = CartPalette.night.charge;
    return ClipRRect(
      borderRadius: BorderRadius.circular(24),
      child: ColoredBox(
        color: CartPalette.stage,
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: CartArtFrame(
            aspect: side.aspect,
            builder: (context, box) {
              final r = side.pack;
              final slab = Rect.fromLTWH(r.left * box.width, r.top * box.height,
                  r.width * box.width, r.height * box.height);
              final port = side.chargePort;
              return Stack(fit: StackFit.expand, children: [
                // "See-through": the render, desaturated and dimmed.
                Opacity(
                  opacity: .5,
                  child: ColorFiltered(
                    colorFilter: const ColorFilter.matrix(_greyMatrix),
                    child: Image.asset(
                      side.image,
                      key: const Key('charging.side'),
                      fit: BoxFit.fill,
                      errorBuilder: (_, __, ___) => CartSilhouette(body: tint),
                    ),
                  ),
                ),
                if (port != null)
                  Positioned(
                    left: port.dx * box.width - 22,
                    top: port.dy * box.height - 22,
                    width: 44,
                    height: 44,
                    child: AnimatedOpacity(
                      opacity: plugged ? 1 : 0,
                      duration: const Duration(milliseconds: 300),
                      child: DecoratedBox(
                        key: const Key('charging.port'),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: RadialGradient(colors: [
                            (charging ? green : CartPalette.night.textDim)
                                .withValues(alpha: .9),
                            green.withValues(alpha: 0),
                          ]),
                        ),
                      ),
                    ),
                  ),
                Positioned.fromRect(
                  rect: slab,
                  child: PackSlab(
                      key: const Key('charging.pack'),
                      soc: soc,
                      charging: charging,
                      pulse: pulse,
                      stale: stale),
                ),
                Positioned(
                  left: slab.left,
                  width: slab.width,
                  top: slab.top - 64,
                  height: 56,
                  child: FittedBox(
                    child: ValueText(fixed(soc),
                        key: const Key('charging.soc'),
                        unit: '%',
                        stale: stale,
                        style: CartType(CartPalette.night).numberL,
                        unitStyle: CartType(CartPalette.night).label),
                  ),
                ),
              ]);
            },
          ),
        ),
      ),
    );
  }
}

const _greyMatrix = <double>[
  0.30, 0.59, 0.11, 0, 0, //
  0.30, 0.59, 0.11, 0, 0, //
  0.30, 0.59, 0.11, 0, 0, //
  0, 0, 0, 1, 0,
];

class _ChargeFacts extends StatelessWidget {
  const _ChargeFacts({
    required this.soc,
    required this.socStale,
    required this.stage,
    required this.charging,
    required this.plugged,
    required this.released,
    required this.complete,
    required this.socFromCharger,
  });

  final double? soc;
  final bool socStale;
  final String? stage;
  final bool charging, plugged, released, complete, socFromCharger;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final bus = context.bus;
    final (String headline, ChipTone tone) = switch (()) {
      _ when released => ('Released to phone', ChipTone.neutral),
      _ when stage == 'equalize' => ('Equalizing', ChipTone.charge),
      _ when stage == 'balance' => ('Balancing', ChipTone.charge),
      _ when charging => ('Charging', ChipTone.charge),
      _ when complete => ('Charge complete', ChipTone.charge),
      _ when plugged => ('Plugged in', ChipTone.neutral),
      _ => ('Not plugged in', ChipTone.neutral),
    };
    final stageText = switch (stage) {
      'bulk' => 'Bulk stage',
      'absorb' => 'Absorb stage',
      'finish' => 'Finish stage',
      'equalize' => 'Equalize stage',
      'balance' => 'Balance stage',
      _ => null,
    };
    return CartPanel(
      padding: const EdgeInsets.all(20),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        StatusChip(
            key: const Key('charging.headline'),
            label: headline,
            tone: tone,
            icon: charging ? Icons.bolt_rounded : Icons.power_rounded),
        const SizedBox(height: 14),
        ValueText(fixed(soc), unit: '%', stale: socStale, style: t.numberXL),
        Text(socFromCharger ? 'charger estimate' : 'pack (controller)',
            style: t.caption),
        if (stageText != null) ...[
          const SizedBox(height: 6),
          Text(stageText, style: t.small.copyWith(color: p.text)),
        ],
        const Spacer(),
        _Fact(
            label: 'Charger',
            value: _va(
                bus.number(Keys.chargerVolts), bus.number(Keys.chargerAmps)),
            stale: bus.stale(Keys.chargerVolts)),
        _Fact(
            label: 'Time to full',
            value: charging
                ? durationText(bus.number(Keys.chargerMinutesLeft))
                : null,
            stale: bus.stale(Keys.chargerMinutesLeft)),
        _Fact(
            label: 'AC line',
            value: fixed(bus.number(Keys.chargerAcVolts)) == null
                ? null
                : '${fixed(bus.number(Keys.chargerAcVolts))} V',
            stale: bus.stale(Keys.chargerAcVolts)),
        _Fact(
            label: 'Put in',
            value: bus.number(Keys.chargerAmpHours) == null
                ? null
                : '${fixed(bus.number(Keys.chargerAmpHours), 1)} Ah',
            stale: bus.stale(Keys.chargerAmpHours)),
      ]),
    );
  }

  static String? _va(double? v, double? a) {
    if (v == null && a == null) return null;
    return '${fixed(v, 1) ?? '—'} V · ${fixed(a, 1) ?? '—'} A';
  }
}

class _Fact extends StatelessWidget {
  const _Fact({required this.label, required this.value, this.stale = false});
  final String label;
  final String? value;
  final bool stale;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: context.type.caption),
        Text(value ?? '—',
            style: context.type.body.copyWith(
                color: stale ? p.textFaint : p.text,
                fontWeight: FontWeight.w600)),
      ]),
    );
  }
}
