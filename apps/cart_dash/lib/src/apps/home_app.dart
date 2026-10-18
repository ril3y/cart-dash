import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../dash_controller.dart';
import '../widgets/home_layout.dart';
import '../widgets/widget_picker.dart';
import '../widgets/widget_spec.dart';

/// Home: the owner's widgets ([HomeLayout]) in order, two columns, three
/// rows a page (a wide widget takes a whole row), paged sideways with dots
/// when there is more than one page. Tapping a widget opens its app in this
/// pane; the car stage stays. Long-press (or Settings › Home) enters edit
/// mode: × removes, the size button toggles small/wide, press-and-hold
/// drags to reorder, and Add widget (in the edit bar) opens the picker. An
/// empty Home shows an Add widget tile.
class HomePane extends StatefulWidget {
  const HomePane({super.key});

  static const double gap = 16;
  static const int rowsPerPage = 3;

  /// Rows: a wide widget alone, small ones in pairs, in list order (a wide
  /// widget closes a half-filled row). A null cell (Add widget) is small.
  static List<List<PlacedWidget?>> rows(List<PlacedWidget?> cells) {
    final out = <List<PlacedWidget?>>[];
    List<PlacedWidget?>? half;
    for (final c in cells) {
      if (c != null && c.size == WidgetSize.wide) {
        out.add([c]);
        half = null;
      } else if (half != null) {
        half.add(c);
        half = null;
      } else {
        half = [c];
        out.add(half);
      }
    }
    return out;
  }

  @override
  State<HomePane> createState() => _HomePaneState();
}

class _HomePaneState extends State<HomePane> {
  PageController _pager = PageController(keepPage: false);
  int _page = 0;
  bool _picking = false;
  bool _wasEditing = false;

  /// The picker ended. A fresh PageView starts on its controller's initial
  /// page, so show the page holding [added] (page 0 for a plain back) and
  /// keep the dots in step.
  void _closePicker(HomeLayout layout, String? added) {
    var page = 0;
    if (added != null) {
      final all = HomePane.rows(layout.visible);
      final row =
          all.indexWhere((r) => r.any((c) => c != null && c.spec.id == added));
      if (row >= 0) page = row ~/ HomePane.rowsPerPage;
    }
    setState(() {
      _picking = false;
      _page = page;
      _pager.dispose();
      _pager = PageController(initialPage: page, keepPage: false);
    });
  }

  @override
  void dispose() {
    _pager.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    final layout = dash.homeLayout;
    return ListenableBuilder(
      listenable: layout,
      builder: (context, _) {
        final editing = dash.editingHome;
        // Edit mode ended (Done, or the Home rail icon): leave the picker
        // too, back on the normal Home.
        if (_wasEditing && !editing && _picking) {
          _picking = false;
          _page = 0;
          _pager.dispose();
          _pager = PageController(keepPage: false);
        }
        _wasEditing = editing;
        if (_picking) {
          return WidgetPicker(
              layout: layout, onClose: (id) => _closePicker(layout, id));
        }
        final placed = layout.visible;
        void pick() => setState(() => _picking = true);
        // The Add widget tile only for an empty Home outside edit mode;
        // while editing, Add widget is in the edit bar.
        final cells = <PlacedWidget?>[
          ...placed,
          if (!editing && placed.isEmpty) null,
        ];
        final all = HomePane.rows(cells);
        final pages = <List<List<PlacedWidget?>>>[
          for (var i = 0; i < all.length; i += HomePane.rowsPerPage)
            all.sublist(i, (i + HomePane.rowsPerPage).clamp(0, all.length)),
        ];
        final last = pages.isEmpty ? 0 : pages.length - 1;
        if (_page > last) {
          _page = last;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _pager.hasClients) _pager.jumpToPage(_page);
          });
        }
        return Column(children: [
          if (editing) _EditBar(onAdd: pick, onDone: dash.doneEditingHome),
          Expanded(
            child: LayoutBuilder(builder: (context, box) {
              const rows = HomePane.rowsPerPage, gap = HomePane.gap;
              final rowHeight = (box.maxHeight - 24 - gap * rows) / rows;
              return Column(children: [
                Expanded(
                  child: PageView(
                    controller: _pager,
                    onPageChanged: (i) => setState(() => _page = i),
                    children: [
                      for (final page in pages)
                        Column(children: [
                          for (final row in page) ...[
                            SizedBox(
                              height: rowHeight,
                              child: Row(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    for (final (i, c) in row.indexed) ...[
                                      if (i > 0) const SizedBox(width: gap),
                                      Expanded(
                                        child: c == null
                                            ? _AddCell(onTap: pick)
                                            : HomeWidgetView(
                                                placed: c,
                                                editing: editing,
                                                index: placed.indexOf(c)),
                                      ),
                                    ],
                                    if (row.length == 1 &&
                                        (row.single == null ||
                                            row.single!.size ==
                                                WidgetSize.small))
                                      const Expanded(child: SizedBox()),
                                  ]),
                            ),
                            const SizedBox(height: gap),
                          ],
                        ]),
                    ],
                  ),
                ),
                SizedBox(
                  height: 24,
                  child: pages.length > 1
                      ? PageDots(count: pages.length, index: _page)
                      : null,
                ),
              ]);
            }),
          ),
        ]);
      },
    );
  }
}

/// One widget on Home. Normal: tap opens its app, long-press enters edit
/// mode. Editing: press and hold to drag it onto another widget's place,
/// × removes it, the size button toggles small/wide.
class HomeWidgetView extends StatelessWidget {
  const HomeWidgetView(
      {super.key, required this.placed, this.editing = false, this.index = 0});
  final PlacedWidget placed;
  final bool editing;

  /// Position among the visible widgets (the drop target index).
  final int index;

  @override
  Widget build(BuildContext context) {
    final spec = placed.spec;
    final dash = context.dashRead;
    final tile = CartTile(
      key: Key('home.${spec.id}'),
      semanticLabel: spec.title,
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
      onTap: editing ? null : () => dash.open(placed.app.id),
      child: IgnorePointer(
          ignoring: editing, child: spec.builder(context, placed.size)),
    );
    if (!editing) {
      return GestureDetector(onLongPress: dash.editHome, child: tile);
    }
    final layout = dash.homeLayout;
    final p = context.palette;
    final wide = placed.size == WidgetSize.wide;
    return LayoutBuilder(builder: (context, box) {
      return DragTarget<String>(
        onWillAcceptWithDetails: (d) => d.data != spec.id,
        onAcceptWithDetails: (d) => layout.move(d.data, index),
        builder: (context, over, _) => LongPressDraggable<String>(
          data: spec.id,
          feedback: Container(
            width: box.maxWidth,
            height: box.maxHeight,
            decoration: BoxDecoration(
              color: p.surfaceHigh.withValues(alpha: .9),
              borderRadius: BorderRadius.circular(CartMetrics.tileRadius),
              border: Border.all(color: p.accent, width: 2),
            ),
          ),
          childWhenDragging: Opacity(opacity: .3, child: tile),
          child: Container(
            foregroundDecoration: over.isEmpty
                ? null
                : BoxDecoration(
                    borderRadius: BorderRadius.circular(CartMetrics.tileRadius),
                    border: Border.all(color: p.accent, width: 3)),
            child: Stack(children: [
              Positioned.fill(child: tile),
              Positioned(
                top: 0,
                right: 0,
                child: _EditButton(
                  key: Key('home.edit.remove.${spec.id}'),
                  icon: Icons.close_rounded,
                  label: 'Remove ${spec.title}',
                  onTap: () => layout.remove(spec.id),
                ),
              ),
              if (spec.sizes.length > 1)
                Positioned(
                  bottom: 0,
                  right: 0,
                  child: _EditButton(
                    key: Key('home.edit.size.${spec.id}'),
                    icon: wide
                        ? Icons.close_fullscreen_rounded
                        : Icons.open_in_full_rounded,
                    label: wide ? 'Make small' : 'Make wide',
                    onTap: () => layout.resize(
                        spec.id, wide ? WidgetSize.small : WidgetSize.wide),
                  ),
                ),
            ]),
          ),
        ),
      );
    });
  }
}

/// A 64 px edit control: a dark disc with a light icon.
class _EditButton extends StatelessWidget {
  const _EditButton(
      {super.key,
      required this.icon,
      required this.label,
      required this.onTap});
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Semantics(
      button: true,
      label: label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: SizedBox(
          width: 64,
          height: 64,
          child: Center(
            child: Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(color: p.text, shape: BoxShape.circle),
              child: Icon(icon, size: 22, color: p.background),
            ),
          ),
        ),
      ),
    );
  }
}

/// Edit mode's top bar: title, Add widget, Done.
class _EditBar extends StatelessWidget {
  const _EditBar({required this.onAdd, required this.onDone});
  final VoidCallback onAdd;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    return SizedBox(
      height: 64,
      child: Row(children: [
        Text('Edit Home', style: t.title.copyWith(fontSize: 24)),
        const Spacer(),
        TextButton.icon(
          key: const Key('home.add'),
          style: TextButton.styleFrom(minimumSize: const Size(64, 64)),
          onPressed: onAdd,
          icon: Icon(Icons.add_rounded, color: p.text),
          label: Text('Add widget',
              style: t.body.copyWith(fontWeight: FontWeight.w600)),
        ),
        const SizedBox(width: 8),
        TextButton(
          key: const Key('home.done'),
          style: TextButton.styleFrom(minimumSize: const Size(96, 64)),
          onPressed: onDone,
          child: Text('Done',
              style: t.body
                  .copyWith(fontWeight: FontWeight.w700, color: p.accent)),
        ),
      ]),
    );
  }
}

class _AddCell extends StatelessWidget {
  const _AddCell({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    return CartTile(
      key: const Key('home.add'),
      semanticLabel: 'Add widget',
      onTap: onTap,
      child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
        Icon(Icons.add_rounded, size: 40, color: p.text),
        const SizedBox(height: 10),
        Text('Add widget', style: t.body.copyWith(fontWeight: FontWeight.w600)),
      ]),
    );
  }
}
