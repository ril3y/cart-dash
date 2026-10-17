import 'package:cart_core/cart_core.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../bus_model.dart';
import '../dash_controller.dart';
import '../format.dart';

/// Temperature chip thresholds. Estimates, not controller settings (the
/// limit analysis uses IGBT 80 °C / motor 140 °C as "thermal").
const double kWarmIgbtC = 65;
const double kWarmMotorC = 110;

/// Drive: big mph, gear, kW bar centred on zero, SOC + pack V, the limit
/// chip, and a temperature chip only when warm. Text >= 24 px, <= 3
/// numbers per tile, no scrolling.
class DriveScreen extends StatelessWidget {
  const DriveScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final bus = context.bus;
    final profile = context.dash.profile;
    final kw = bus.number(Keys.powerKw);
    final kwStale = bus.stale(Keys.powerKw);
    final odoKm = bus.number(Keys.ctrlOdometerKm);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 56,
          child: Row(children: [
            LimitChip(
                key: const Key('drive.limit'),
                reason: bus.text(Keys.ctrlLimitReason),
                stale: bus.stale(Keys.ctrlLimitReason)),
            const Spacer(),
            const _TempChip(),
          ]),
        ),
        Expanded(
          child: Center(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(
                speedText(bus.number(Keys.speedMph)) ?? '—',
                key: const Key('drive.speed'),
                style: t.speed.copyWith(
                    color: bus.stale(Keys.speedMph) ? p.textFaint : p.text),
              ),
              Text('mph', style: t.label),
              const SizedBox(height: 14),
              GearSelector(
                  gear: bus.text(Keys.gear), stale: bus.stale(Keys.gear)),
            ]),
          ),
        ),
        Row(children: [
          Text('Regen', style: t.label.copyWith(color: p.charge)),
          const Spacer(),
          Text(
            kw == null
                ? '— kW'
                : '${kw < 0 ? '−' : ''}${kw.abs().toStringAsFixed(1)} kW',
            key: const Key('drive.kw'),
            style: t.numberM.copyWith(
                color: kwStale
                    ? p.textFaint
                    : (kw != null && kw < 0 ? p.charge : p.text)),
          ),
          const Spacer(),
          Text('Power', style: t.label),
        ]),
        const SizedBox(height: 10),
        PowerBar(
            kw: kw,
            stale: kwStale,
            maxDrawKw: profile.maxDrawKw,
            maxRegenKw: profile.maxRegenKw),
        const SizedBox(height: 22),
        SizedBox(
          height: 128,
          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Expanded(
              child: StatTile(
                  label: 'Battery',
                  icon: Icons.battery_std_rounded,
                  value: fixed(bus.number(Keys.packSocPct)),
                  unit: '%',
                  stale: bus.stale(Keys.packSocPct)),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: StatTile(
                  label: 'Pack',
                  icon: Icons.electric_bolt_rounded,
                  value: fixed(bus.number(Keys.packVoltage), 1),
                  unit: 'V',
                  stale: bus.stale(Keys.packVoltage)),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: StatTile(
                  label: 'Odometer',
                  icon: Icons.route_rounded,
                  value: odoKm == null
                      ? null
                      : (odoKm / kmPerMile).toStringAsFixed(1),
                  unit: 'mi',
                  stale: bus.stale(Keys.ctrlOdometerKm)),
            ),
          ]),
        ),
      ],
    );
  }
}

/// Only when the controller or motor runs warm.
class _TempChip extends StatelessWidget {
  const _TempChip();

  @override
  Widget build(BuildContext context) {
    final bus = context.bus;
    final igbt = bus.number(Keys.ctrlIgbtTempC);
    final motor = bus.number(Keys.ctrlMotorTempC);
    final hotIgbt = igbt != null && igbt >= kWarmIgbtC;
    final hotMotor = motor != null && motor >= kWarmMotorC;
    if (!hotIgbt && !hotMotor) return const SizedBox.shrink();
    final label =
        hotMotor ? 'Motor ${motor.round()}°C' : 'Controller ${igbt!.round()}°C';
    return StatusChip(
        key: const Key('drive.temp'),
        label: label,
        icon: Icons.device_thermostat_rounded,
        tone: ChipTone.warn,
        large: true);
  }
}
