import 'package:cart_core/cart_core.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../bus_model.dart';
import '../format.dart';
import '../info_side.dart';

/// The compact cluster: the narrow column beside a focused app (the focus
/// layout, see ShellScaffold) standing in for the car stage, on the
/// driver-info side. Only the always-on driving facts, each in a slot of
/// fixed height so nothing moves when a value changes, top to bottom:
///
/// - the speed at one fixed size ([speedSize], tabular figures, never
///   scaled to fit), so "0" parked and "25" moving sit at the same size and
///   height (owner, 2026-10-26: the 0 must not grow once the cart moves);
///   MPH under it;
/// - the drive state, only while it matters: a clear "R" in reverse, or a
///   red "P" while the parking brake is on (the same verified, fresh input
///   as the status-bar telltale);
/// - the limit reason in up to two lines, only while something limits.
///
/// No SOC or range: the battery is in the status bar. Every text here is
/// >= 24 px: it is on screen while moving.
class FocusCluster extends StatelessWidget {
  const FocusCluster({super.key, this.side = InfoSide.left});

  /// Which screen edge the cluster is on: its hairline faces the pane.
  final InfoSide side;

  /// The column's width, its hairline included (176 until 2026-10-26; the
  /// owner asked for about 15 % more).
  static const double width = 202;

  /// The speed's one size: "100" (were it ever needed) still fits the
  /// column's 176 px inside, and it stays over the 80 px moving minimum.
  static const double speedSize = 88;

  /// The drive-state slot (reverse / park), reserved even while empty.
  static const double stateHeight = 52;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final bus = context.bus;
    final speedStale = bus.stale(Keys.speedMph);
    final limit = limitLine(bus.text(Keys.ctrlLimitReason));
    final limitStale = bus.stale(Keys.ctrlLimitReason);
    final hairline = BorderSide(color: p.line);
    return Container(
      key: const Key('cluster'),
      decoration: BoxDecoration(
          border: switch (side) {
        InfoSide.left => Border(right: hairline),
        InfoSide.right => Border(left: hairline),
      }),
      padding: const EdgeInsets.fromLTRB(12, 20, 12, 20),
      child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
        SizedBox(
          height: speedSize,
          width: double.infinity,
          child: SmoothNumber(
            value: bus.number(Keys.speedMph),
            snap: speedStale,
            snapDelta: kSnapMph,
            // No speed yet: a faint 0, as on the stage. Centred in a fixed
            // box, never fitted: the digits keep their size and baseline.
            builder: (context, mph) => Text(speedText(mph) ?? '0',
                key: const Key('cluster.speed'),
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.visible,
                textAlign: TextAlign.center,
                style: t.speed.copyWith(
                    fontSize: speedSize,
                    color: speedStale || mph == null ? p.textFaint : p.text)),
          ),
        ),
        const SizedBox(height: 4),
        Text('MPH', style: t.unit.copyWith(color: p.text)),
        const SizedBox(height: 10),
        const SizedBox(height: stateHeight, child: _DriveState()),
        const SizedBox(height: 8),
        SizedBox(
          height: 60,
          width: double.infinity,
          child: limit == null
              ? null
              // "Limited to / 25 mph", never "... 25 / mph".
              : Text(limit.text.replaceAll(' mph', '\u00A0mph'),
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
    );
  }
}

/// Reverse ("R", amber, filled so it reads at a glance) or the parking
/// brake ("P", red); nothing in forward or neutral. Reverse wins: it is
/// the one that needs eyes behind the cart.
class _DriveState extends StatelessWidget {
  const _DriveState();

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final bus = context.bus;
    final reverse = bus.text(Keys.gear) == 'R' && !bus.stale(Keys.gear);
    final park = bus.list(Keys.ctrlInputsVerified).contains('park_brake') &&
        (bus.flag(Keys.parkBrake) ?? false) &&
        !bus.stale(Keys.parkBrake);
    if (!reverse && !park) return const SizedBox.shrink();
    final (letter, word, color) =
        reverse ? ('R', 'Reverse', p.warn) : ('P', 'Park', p.fault);
    final t = context.type;
    return Semantics(
      label: word,
      excludeSemantics: true,
      child: Row(
        key: Key(reverse ? 'cluster.reverse' : 'cluster.park'),
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            width: 46,
            height: 46,
            alignment: Alignment.center,
            decoration: BoxDecoration(
                color: reverse ? color : null,
                shape: BoxShape.circle,
                border: Border.all(color: color, width: 3)),
            child: Text(letter,
                style: t.title.copyWith(
                    color: reverse ? p.background : color,
                    fontWeight: FontWeight.w800,
                    height: 1)),
          ),
          const SizedBox(width: 10),
          Flexible(
            child: Text(word,
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.fade,
                style: t.label
                    .copyWith(color: color, fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    );
  }
}
