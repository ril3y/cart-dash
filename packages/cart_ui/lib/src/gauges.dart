import 'package:flutter/material.dart';

import 'tokens.dart';

/// Bulk -> Absorb -> Finish -> Equalize. [active] is the running step (or
/// null when idle); steps before it are done; [complete] marks all done.
/// Thin rounded segments with plain labels, green only for charge.
class PhaseTrack extends StatelessWidget {
  const PhaseTrack({
    super.key,
    required this.steps,
    required this.active,
    this.complete = false,
  });

  final List<String> steps;
  final int? active;
  final bool complete;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final children = <Widget>[];
    for (var i = 0; i < steps.length; i++) {
      final done = complete || (active != null && i < active!);
      final on = !complete && active == i;
      final c =
          on ? p.charge : (done ? p.charge.withValues(alpha: .45) : p.line);
      children.add(Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              height: 6,
              decoration: BoxDecoration(
                color: c,
                borderRadius: BorderRadius.circular(3),
              ),
            ),
            const SizedBox(height: 10),
            Text(
              steps[i],
              maxLines: 1,
              overflow: TextOverflow.fade,
              softWrap: false,
              style: context.type.small.copyWith(
                color: on ? p.text : (done ? p.textDim : p.textFaint),
                fontWeight: on ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ],
        ),
      ));
      if (i < steps.length - 1) children.add(const SizedBox(width: 8));
    }
    return Row(children: children);
  }
}
