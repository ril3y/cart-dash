import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

/// The body of a data widget on Home: a small label, one main figure and a
/// line or two under it. A bigger widget adds a [side] column: beside the
/// figure when wide, under it when tall ([stacked]). "—" stands in for
/// anything missing; a stale figure is drawn faint.
class Glance extends StatelessWidget {
  const Glance({
    super.key,
    required this.label,
    required this.figure,
    required this.figureKey,
    this.figureStyle,
    this.stale = false,
    this.lines = const [],
    this.side,
    this.stacked = false,
  });

  final String label;
  final String figure;
  final Key figureKey;

  /// Defaults to `numberL`; words (a charge state) use a smaller style.
  final TextStyle? figureStyle;
  final bool stale;
  final List<Widget> lines;
  final Widget? side;

  /// [side] goes under the figure (a one-column, two-row widget).
  final bool stacked;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final main = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text(label, style: t.caption.copyWith(fontWeight: FontWeight.w600)),
        const SizedBox(height: 4),
        Text(figure,
            key: figureKey,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: (figureStyle ?? t.numberL)
                .copyWith(color: stale ? p.textFaint : p.text)),
        for (final l in lines) ...[const SizedBox(height: 2), l],
      ],
    );
    final s = side;
    if (s == null) return main;
    if (stacked) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Expanded(child: main),
        const SizedBox(height: 16),
        Expanded(child: s),
      ]);
    }
    return Row(children: [
      Expanded(child: main),
      const SizedBox(width: 20),
      Expanded(child: s),
    ]);
  }

  /// A side column of [glanceLine]s, vertically centred.
  static Widget column(List<Widget> children) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: children,
      );
}

/// One line under a [Glance] figure or in its side column.
Widget glanceLine(BuildContext context, String text,
        {Key? key, Color? color}) =>
    Text(text,
        key: key,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: context.type.small.copyWith(color: color));
