import 'package:cart_core/cart_core.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../bus_model.dart';
import '../dash_controller.dart';
import '../format.dart';

/// The compact cluster: the narrow column left of a focused app (the focus
/// layout, see ShellScaffold) standing in for the car stage. Only what must
/// always be in view, each once (the stage is gone), top to bottom (the
/// gear letter and the red parking brake are in the status bar, for both
/// layouts):
///
/// - the speed, big (the stage's size class, so it reads the same parked or
///   moving and nothing jumps when the cart sets off), MPH under it, and
///   the limit reason in up to two lines only while something limits;
/// - SOC at the foot, green with a bolt while the charger reports (fresh)
///   that it is charging (blue post-charge, equalizing or balancing), and
///   the range under it on the stage's rule (not while plugged in or
///   charging, only while the SOC is known and fresh).
///
/// Every text here is >= 24 px: it is on screen while moving.
class FocusCluster extends StatelessWidget {
  const FocusCluster({super.key});

  /// The column's width, its hairline included.
  static const double width = 176;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final bus = context.bus;
    final dash = context.dash;
    final on = bus.flag(Keys.chargerCharging) ?? false;
    final charging = on && !bus.stale(Keys.chargerCharging);
    final plugged = bus.flag(Keys.chargerAcPresent) ?? false;
    final released = bus.flag(Keys.chargerReleased) ?? false;
    final chargeMode = !bus.moving && !released && (on || plugged);
    final soc = bus.displaySoc;
    final range =
        chargeMode || soc.stale ? null : dash.trip.meter.rangeMiles(soc.value);
    final speedStale = bus.stale(Keys.speedMph);
    final limit = limitLine(bus.text(Keys.ctrlLimitReason));
    final limitStale = bus.stale(Keys.ctrlLimitReason);
    // Post-charge (equalize / balance) is blue, as on the stage: the pack
    // is full.
    final stage = bus.text(Keys.chargerStage);
    final chargeColor =
        stage == 'equalize' || stage == 'balance' ? p.accent : p.charge;
    final socColor = charging ? chargeColor : p.text;
    return Container(
      key: const Key('cluster'),
      decoration:
          BoxDecoration(border: Border(right: BorderSide(color: p.line))),
      padding: const EdgeInsets.fromLTRB(14, 20, 14, 20),
      child: Column(children: [
        Expanded(
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            SmoothNumber(
              value: bus.number(Keys.speedMph),
              snap: speedStale,
              snapDelta: kSnapMph,
              builder: (context, mph) => FittedBox(
                fit: BoxFit.scaleDown,
                // No speed yet: a faint 0, as on the stage.
                child: Text(speedText(mph) ?? '0',
                    key: const Key('cluster.speed'),
                    maxLines: 1,
                    style: t.speed.copyWith(
                        fontSize: 112,
                        color:
                            speedStale || mph == null ? p.textFaint : p.text)),
              ),
            ),
            const SizedBox(height: 2),
            Text('MPH', style: t.unit.copyWith(color: p.text)),
            const SizedBox(height: 8),
            SizedBox(
              height: 60,
              child: limit == null
                  ? null
                  : Text(limit.text,
                      key: const Key('cluster.limit'),
                      maxLines: 2,
                      textAlign: TextAlign.center,
                      overflow: TextOverflow.fade,
                      style: t.label.copyWith(
                          height: 1.1,
                          color: limitStale
                              ? p.textFaint
                              : (limit.warning ? p.warn : p.textDim))),
            ),
          ]),
        ),
        Semantics(
          label: charging ? 'Charging' : null,
          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            if (charging)
              Icon(Icons.bolt_rounded,
                  key: const Key('cluster.charging'),
                  size: 30,
                  color: chargeColor),
            Flexible(
              child: SmoothNumber(
                value: soc.value,
                snap: soc.stale,
                snapDelta: kSnapSoc,
                builder: (context, v) => FittedBox(
                  fit: BoxFit.scaleDown,
                  child: ValueText(fixed(v),
                      key: const Key('cluster.soc'),
                      unit: '%',
                      gap: '',
                      stale: soc.stale,
                      color: socColor,
                      style: t.numberL.copyWith(fontSize: 40),
                      unitStyle: t.unit.copyWith(color: socColor)),
                ),
              ),
            ),
          ]),
        ),
        SizedBox(
          height: 32,
          child: range == null
              ? null
              : Semantics(
                  label: 'Range',
                  child: ValueText(fixed(range),
                      key: const Key('cluster.range'),
                      unit: 'mi',
                      style: t.numberL,
                      unitStyle: t.label),
                ),
        ),
      ]),
    );
  }
}
