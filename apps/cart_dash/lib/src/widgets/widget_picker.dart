import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../shell/pane.dart';
import 'home_layout.dart';
import 'widget_spec.dart';

/// Add widget: every enabled app's widgets that are not on Home, grouped by
/// app, each drawn live (not interactive) at its default span. Tapping one
/// adds it to [page] (the Home page the picker was opened from). Widgets
/// never seen in the picker before are marked New (cleared once it has
/// opened).
class WidgetPicker extends StatefulWidget {
  const WidgetPicker(
      {super.key, required this.layout, required this.onClose, this.page});
  final HomeLayout layout;

  /// The stored page to add to; null for the last page.
  final int? page;

  /// Called when the picker ends: with the id of the widget just added, or
  /// null for a plain back.
  final void Function(String? added) onClose;

  @override
  State<WidgetPicker> createState() => _WidgetPickerState();
}

class _WidgetPickerState extends State<WidgetPicker> {
  late final Set<String> _new;

  @override
  void initState() {
    super.initState();
    final l = widget.layout;
    _new = {
      for (final w in l.available)
        if (l.isNew(w.spec.id)) w.spec.id
    };
    WidgetsBinding.instance.addPostFrameCallback((_) => l.markSeen());
  }

  @override
  Widget build(BuildContext context) {
    final avail = widget.layout.available;
    final byApp = <String, List<PlacedWidget>>{};
    for (final w in avail) {
      (byApp[w.app.label] ??= []).add(w);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      PaneHeader(
          title: 'Add widget', back: true, onBack: () => widget.onClose(null)),
      const SizedBox(height: 8),
      Expanded(
        child: avail.isEmpty
            ? Center(
                child: Text('Every widget is on Home',
                    key: const Key('picker.empty'), style: context.type.body))
            : ListView(children: [
                for (final e in byApp.entries) ...[
                  SectionLabel(e.key),
                  for (final w in e.value)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: _Entry(
                        placed: w,
                        isNew: _new.contains(w.spec.id),
                        onTap: () {
                          widget.layout.add(w.spec.id, page: widget.page);
                          widget.onClose(w.spec.id);
                        },
                      ),
                    ),
                ],
              ]),
      ),
    ]);
  }
}

class _Entry extends StatelessWidget {
  const _Entry(
      {required this.placed, required this.isNew, required this.onTap});
  final PlacedWidget placed;
  final bool isNew;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final spec = placed.spec;
    return CartTile(
      key: Key('picker.${spec.id}'),
      semanticLabel: 'Add ${spec.title}',
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
      onTap: onTap,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Text(spec.title, style: t.body.copyWith(fontWeight: FontWeight.w700)),
          if (isNew) ...[
            const SizedBox(width: 10),
            Container(
              key: Key('picker.${spec.id}.new'),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
              decoration: BoxDecoration(
                  color: p.accent, borderRadius: BorderRadius.circular(12)),
              child: Text('New',
                  style: t.caption.copyWith(
                      color: p.background, fontWeight: FontWeight.w700)),
            ),
          ],
        ]),
        const SizedBox(height: 10),
        SizedBox(
          height: 150,
          child: FractionallySizedBox(
            alignment: Alignment.centerLeft,
            widthFactor: placed.span.cols == kHomeCols ? 1 : .5,
            child: IgnorePointer(child: spec.builder(context, placed.span)),
          ),
        ),
      ]),
    );
  }
}
