import 'dart:ui' show ImageFilter;

import 'package:cart_core/cart_core.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../bus_model.dart';
import '../format.dart';
import '../info_side.dart';
import 'rail.dart';

/// The driving HUD (2026-10-26, replacing the focus cluster column): a
/// small floating card over a focused app, in the corner just under the top
/// bar on the driver-info side (top right on the right, against the rail;
/// top left on the left). Apps get the whole width and keep clear of the
/// card's reserved rect ([HudInsets]).
///
/// Only the absolute driving facts, each in a slot of fixed size so nothing
/// moves when a value changes:
///
///     ┌────────────────────────────┐
///     │ [turnL]     25     [turnR] │  speed: [speedSize], tabular, fixed
///     │ [lights]   MPH     [gear]  │  gear: an "R" badge in reverse only
///     ├────────────────────────────┤
///     │        Limit 25 mph        │  only while something limits
///     └────────────────────────────┘
///
/// No P and no SOC: the gear, the parking brake and the battery are in the
/// top bar. The turn-signal and lights slots ([HudSlot]) are reserved for
/// when the cart reports them and render nothing until a builder fills
/// them. Every text is >= 24 px (on screen while moving). The card never
/// animates: it is there whenever an app has focus, and the limit row
/// appears and leaves at once.
class DrivingHud extends StatelessWidget {
  const DrivingHud({super.key, this.slots = const {}});

  /// Content for the reserved slots (nothing yet: the cart does not report
  /// its turn signals or lights). A slot without a builder, or whose
  /// builder returns null, stays empty at its fixed size.
  final Map<HudSlot, WidgetBuilder> slots;

  /// The card's width.
  static const double width = 208;

  /// The card without the limit row.
  static const double baseHeight = 112;

  /// The limit row, below the base, only while something limits.
  static const double limitHeight = 30;

  /// The reserved height: the card at its tallest. Apps keep clear of all
  /// of it, so nothing reflows when the limit row comes and goes.
  static const double height = baseHeight + limitHeight;

  /// From the top bar and from the screen edge (or the rail).
  static const double margin = 12;

  /// The speed's one size: "0", "25" and "100" share it (tabular figures,
  /// never fitted).
  static const double speedSize = 68;

  static const double _padH = 10;
  static const double _speedRow = 68;
  static const double _unitRow = 30;
  static const double radius = 20;

  /// The reserved rect inside the shell's body (below the top bar, the
  /// rail included) of [body] size, for the info [side].
  static Rect rectIn(Size body, InfoSide side) => Rect.fromLTWH(
      switch (side) {
        InfoSide.left => margin,
        InfoSide.right => body.width - Rail.width - margin - width,
      },
      margin,
      width,
      height);

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final bus = context.bus;
    final mph = bus.number(Keys.speedMph);
    final speedStale = bus.stale(Keys.speedMph);
    final limit = hudLimitLine(bus.text(Keys.ctrlLimitReason));
    final limitStale = bus.stale(Keys.ctrlLimitReason);
    Widget slot(HudSlot s, double w, double h) => SizedBox(
          key: Key('hud.slot.${s.name}'),
          width: w,
          height: h,
          child: slots[s]?.call(context),
        );
    final card = Column(mainAxisSize: MainAxisSize.min, children: [
      const SizedBox(height: 8),
      SizedBox(
        height: _speedRow,
        child: Row(children: [
          slot(HudSlot.turnLeft, 24, _speedRow),
          Expanded(
            child: SmoothNumber(
              value: mph,
              snap: speedStale,
              snapDelta: kSnapMph,
              // No speed yet: a faint 0. Centred in a fixed box, never
              // fitted: the digits keep their size and baseline.
              builder: (context, v) => Text(speedText(v) ?? '0',
                  key: const Key('hud.speed'),
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.visible,
                  textAlign: TextAlign.center,
                  style: t.speed.copyWith(
                      fontSize: speedSize,
                      letterSpacing: -2,
                      color: speedStale || v == null ? p.textFaint : p.text)),
            ),
          ),
          slot(HudSlot.turnRight, 24, _speedRow),
        ]),
      ),
      SizedBox(
        height: _unitRow,
        child: Row(children: [
          slot(HudSlot.lights, 40, _unitRow),
          Expanded(
            child: Text('MPH',
                key: const Key('hud.unit'),
                textAlign: TextAlign.center,
                maxLines: 1,
                style: t.unit.copyWith(color: p.textDim)),
          ),
          SizedBox(
              key: Key('hud.slot.${HudSlot.gear.name}'),
              width: 40,
              height: _unitRow,
              child:
                  slots[HudSlot.gear]?.call(context) ?? const _ReverseBadge()),
        ]),
      ),
      if (limit != null)
        Container(
          height: limitHeight,
          alignment: Alignment.center,
          decoration:
              BoxDecoration(border: Border(top: BorderSide(color: p.line))),
          child: Text(limit.text,
              key: const Key('hud.limit'),
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.fade,
              style: t.label.copyWith(
                  height: 1.1,
                  color: limitStale
                      ? p.textFaint
                      : (limit.warning ? p.warn : p.textDim))),
        ),
      const SizedBox(height: 6),
    ]);
    final shape = BorderRadius.circular(radius);
    return Semantics(
      container: true,
      label: [
        'Speed ${speedText(mph) ?? 0} miles per hour',
        if (bus.text(Keys.gear) == 'R' && !bus.stale(Keys.gear)) 'Reverse',
        if (limit != null) limit.text,
      ].join(', '),
      child: AbsorbPointer(
        // A tap on the card never reaches the app below it.
        child: Align(
          alignment: Alignment.topCenter,
          child: SizedBox(
            key: const Key('hud'),
            width: width,
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: shape,
                boxShadow: [
                  BoxShadow(
                      color: p.shadow.withValues(alpha: p.isNight ? .35 : .14),
                      blurRadius: 18,
                      offset: const Offset(0, 4)),
                ],
              ),
              child: ClipRRect(
                borderRadius: shape,
                child: BackdropFilter(
                  // Reads over anything, the Map included.
                  filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: p.background.withValues(alpha: SceneGlass.hud),
                      borderRadius: shape,
                      border: Border.all(color: p.line),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: _padH),
                      child: ExcludeSemantics(child: card),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The HUD's reserved slots. [gear] holds the "R" badge by default; the
/// others are empty until the cart reports turn signals and lights.
enum HudSlot {
  /// Left of the speed.
  turnLeft,

  /// Right of the speed.
  turnRight,

  /// Headlights or high beam, left of MPH.
  lights,

  /// Right of MPH: "R" in reverse.
  gear,
}

/// A filled amber "R" while in reverse (fresh); nothing otherwise. Park is
/// the top bar's red P, not here.
class _ReverseBadge extends StatelessWidget {
  const _ReverseBadge();

  @override
  Widget build(BuildContext context) {
    final bus = context.bus;
    if (bus.text(Keys.gear) != 'R' || bus.stale(Keys.gear)) {
      return const SizedBox.shrink();
    }
    final p = context.palette;
    return Semantics(
      label: 'Reverse',
      child: Container(
        key: const Key('hud.reverse'),
        alignment: Alignment.center,
        decoration: BoxDecoration(
            color: p.warn, borderRadius: BorderRadius.circular(8)),
        child: Text('R',
            style: context.type.title.copyWith(
                fontSize: 24,
                color: p.background,
                fontWeight: FontWeight.w800,
                height: 1)),
      ),
    );
  }
}

/// The part of a focused pane the [DrivingHud] covers, so apps can keep
/// their controls clear of it (`HudInsets.of(context)`).
///
/// [rect] is in the pane's own content coordinates (inside its padding;
/// it may reach past the content edge into the padding); [paneSize] is
/// that content box. Without a HUD (Home, an app beside the stage, or
/// below a widget that already cleared it) [rect] is null and every inset
/// is zero.
@immutable
class HudArea {
  const HudArea(
      {required this.rect,
      required this.paneSize,
      required this.side,
      this.screenRect});

  static const none =
      HudArea(rect: null, paneSize: Size.zero, side: InfoSide.left);

  /// Space kept between the HUD and an app's controls.
  static const double gap = 8;

  final Rect? rect;
  final Size paneSize;
  final InfoSide side;

  /// The same rect on screen (for [HudAvoid], which measures itself).
  final Rect? screenRect;

  bool get active => rect != null;

  /// How far the HUD (plus [gap]) reaches in from the pane's side edge.
  double get sideInset {
    final r = rect;
    if (r == null) return 0;
    return switch (side) {
      InfoSide.left => (r.right + gap).clamp(0, paneSize.width),
      InfoSide.right =>
        (paneSize.width - r.left + gap).clamp(0, paneSize.width),
    };
  }

  /// Content from this y down (pane coordinates) is clear of the HUD.
  double get bottom => rect == null ? 0 : rect!.bottom + gap;

  /// Horizontal padding that keeps a full-width row clear of the HUD
  /// (on the info side only).
  EdgeInsets get clearance => switch (side) {
        InfoSide.left => EdgeInsets.only(left: sideInset),
        InfoSide.right => EdgeInsets.only(right: sideInset),
      };

  /// The end padding for a scrollable list that passes under the HUD.
  EdgeInsets get listPadding => clearance;

  @override
  bool operator ==(Object other) =>
      other is HudArea &&
      other.rect == rect &&
      other.paneSize == paneSize &&
      other.side == side &&
      other.screenRect == screenRect;

  @override
  int get hashCode => Object.hash(rect, paneSize, side, screenRect);
}

/// Hands the [HudArea] down to a focused pane. [HudClear] and
/// [PaneMaxWidth] reset it to [HudArea.none] for what they have already
/// moved clear.
class HudInsets extends InheritedWidget {
  const HudInsets({super.key, required this.area, required super.child});

  final HudArea area;

  /// The HUD over this pane, or [HudArea.none].
  static HudArea of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<HudInsets>()?.area ??
      HudArea.none;

  @override
  bool updateShouldNotify(HudInsets old) => old.area != area;
}

/// How [HudAvoid] keeps its child clear of the HUD.
enum HudAvoidMode {
  /// Pad the info side (a row, a toolbar, a list that scrolls under it).
  beside,

  /// Pad the top, so the child starts below the HUD (a column of figures,
  /// a chart, map buttons).
  below,
}

/// Keeps [child] clear of the HUD wherever it lands in the pane: after
/// layout it measures where it is and, only if it meets the HUD's rect,
/// pads itself [beside] or [below] it (HudAvoidMode). A no-op without a
/// HUD, so the same widget works beside the stage.
class HudAvoid extends StatefulWidget {
  const HudAvoid(
      {super.key, this.mode = HudAvoidMode.beside, required this.child});
  final HudAvoidMode mode;
  final Widget child;

  @override
  State<HudAvoid> createState() => _HudAvoidState();
}

class _HudAvoidState extends State<HudAvoid> {
  EdgeInsets _pad = EdgeInsets.zero;

  /// Measured at least once under this HUD: until then the child is laid
  /// out but not shown, so it never flashes under the HUD for a frame.
  bool _measured = false;

  void _measure(HudArea hud) {
    if (!mounted) return;
    final box = context.findRenderObject();
    final r = hud.screenRect;
    var pad = EdgeInsets.zero;
    if (r != null && box is RenderBox && box.hasSize && box.attached) {
      final me = box.localToGlobal(Offset.zero) & box.size;
      final zone = r.inflate(HudArea.gap);
      if (me.overlaps(zone)) {
        pad = switch ((widget.mode, hud.side)) {
          (HudAvoidMode.below, _) => EdgeInsets.only(top: zone.bottom - me.top),
          (HudAvoidMode.beside, InfoSide.left) =>
            EdgeInsets.only(left: zone.right - me.left),
          (HudAvoidMode.beside, InfoSide.right) =>
            EdgeInsets.only(right: me.right - zone.left),
        };
      }
    }
    if (pad != _pad || !_measured) {
      setState(() {
        _pad = pad;
        _measured = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final hud = HudInsets.of(context);
    if (hud.active) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _measure(hud));
    } else {
      _measured = false;
    }
    // Always the same wrappers, so the child keeps its state when the HUD
    // comes and goes.
    return Opacity(
      opacity: hud.active && !_measured ? 0 : 1,
      child: Padding(
        padding: hud.active ? _pad : EdgeInsets.zero,
        child: HudInsets(area: HudArea.none, child: widget.child),
      ),
    );
  }
}

/// Pads [child] clear of the HUD on the info side (a full-width row at the
/// top of the pane: a header, a whole list) and tells what is inside that
/// it is clear.
class HudClear extends StatelessWidget {
  const HudClear({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final hud = HudInsets.of(context);
    if (!hud.active) return child;
    return Padding(
      padding: hud.clearance,
      child: HudInsets(area: HudArea.none, child: child),
    );
  }
}
