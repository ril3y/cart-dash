import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../dash_controller.dart';
import 'driving_hud.dart';

// The HUD's safe area, for every pane.
export 'driving_hud.dart'
    show HudArea, HudAvoid, HudAvoidMode, HudClear, HudInsets;

/// A pane at least this wide (an app with focus, about 960 px inside its
/// padding; 512 px beside the car stage) lays its figures beside its chart.
const double kWidePane = 800;

/// Marks a pane shown full screen ([AppEntry.fullScreen]): no stage, top
/// bar or HUD around it, so the pane shows what they would have.
class FullScreen extends InheritedWidget {
  const FullScreen({super.key, required super.child});

  /// Inside a full-screen pane.
  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<FullScreen>() != null;

  @override
  bool updateShouldNotify(FullScreen oldWidget) => false;
}

/// Keeps a list-like pane (Settings, Media) to a readable width, centred,
/// when the pane is wider (the focus layout); beside the car stage it is a
/// no-op. Under the driving HUD it centres in the width beside the HUD's
/// column ([HudClear]), so nothing in it, scrolled or not, passes under it.
class PaneMaxWidth extends StatelessWidget {
  const PaneMaxWidth({super.key, this.maxWidth = 820, required this.child});
  final double maxWidth;
  final Widget child;

  @override
  Widget build(BuildContext context) => HudClear(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxWidth), child: child),
        ),
      );
}

/// A pane's title row: an optional back chevron (64 px target; Home by
/// default), the title, and an optional trailing action. At the top of a
/// focused pane it stops short of the driving HUD ([HudClear]): the
/// trailing action on the right, the chevron on the left.
class PaneHeader extends StatelessWidget {
  const PaneHeader({
    super.key,
    required this.title,
    this.back = false,
    this.onBack,
    this.trailing,
  });

  final String title;

  /// Show the back chevron (panes opened from Home tiles or sub-pages).
  final bool back;

  /// Where back goes; Home when null.
  final VoidCallback? onBack;
  final Widget? trailing;

  static const double height = 64;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return HudClear(
        child: SizedBox(
      height: height,
      child: Row(children: [
        if (back)
          Semantics(
            button: true,
            label: 'Back',
            child: GestureDetector(
              key: const Key('pane.back'),
              behavior: HitTestBehavior.opaque,
              onTap: onBack ?? () => context.dashRead.goHome(),
              child: SizedBox(
                width: 64,
                height: 64,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child:
                      Icon(Icons.chevron_left_rounded, size: 40, color: p.text),
                ),
              ),
            ),
          ),
        Expanded(
          child: Text(title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.type.title),
        ),
        if (trailing != null) trailing!,
      ]),
    ));
  }
}

/// A small section heading inside a pane ("Phones", "History").
class SectionLabel extends StatelessWidget {
  const SectionLabel(this.text, {super.key, this.trailing});
  final String text;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Row(children: [
          Expanded(
            child: Text(text.toUpperCase(),
                style: context.type.caption.copyWith(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.6,
                    color: context.palette.textDim)),
          ),
          if (trailing != null) trailing!,
        ]),
      );
}

/// A label left, its value right, hairline under (no box).
class FactRow extends StatelessWidget {
  const FactRow(
      {super.key,
      required this.label,
      required this.value,
      this.stale = false,
      this.last = false});
  final String label;
  final String? value;
  final bool stale;
  final bool last;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Container(
      height: 52,
      decoration: BoxDecoration(
        border: last ? null : Border(bottom: BorderSide(color: p.line)),
      ),
      child: Row(children: [
        Expanded(child: Text(label, style: context.type.small)),
        Text(value ?? '—',
            maxLines: 1,
            style: context.type.numberM
                .copyWith(color: stale ? p.textFaint : p.text)),
      ]),
    );
  }
}

/// A label over a plain value (no box): "Pack / 50.4 V".
class Fact extends StatelessWidget {
  const Fact(
      {super.key,
      required this.label,
      required this.value,
      this.stale = false,
      this.valueKey});
  final String label;
  final String? value;
  final bool stale;
  final Key? valueKey;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label, style: context.type.caption),
      const SizedBox(height: 2),
      Text(value ?? '—',
          key: valueKey,
          maxLines: 1,
          softWrap: false,
          overflow: TextOverflow.fade,
          style: context.type.numberM
              .copyWith(color: stale ? p.textFaint : p.text)),
    ]);
  }
}
