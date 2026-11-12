import 'dart:async';

import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../dash_controller.dart';
import '../widgets/home_layout.dart';
import '../widgets/widget_picker.dart';
import '../widgets/widget_spec.dart';

/// Home: the owner's widgets ([HomeLayout]) on pages of a 2 x 3 grid, each
/// covering the cells of its span. Swipe sideways between pages; dots show
/// which one is on screen. Tapping a widget opens its app in this pane; the
/// car stage stays.
///
/// Long-press a widget (or Settings › Home) for edit mode:
/// - × removes a widget;
/// - the corner handle resizes it: drag it and an outline snaps to the
///   spans the widget offers, across and down; it lands on release;
/// - press and hold, then drag, moves it: the outline shows the cells it
///   will take, and holding it at the pane's left or right edge turns the
///   page;
/// - an empty page after the last one takes a widget dragged or added to
///   it, which is how a page is added; a page left empty goes away;
/// - Add widget (edit bar) opens the picker and adds to the page on screen.
///
/// An empty Home shows an Add widget tile.
class HomePane extends StatefulWidget {
  const HomePane({super.key});

  /// Between widgets: the theme's scene shows in the gaps.
  static const double gap = 20;
  static const double dotsHeight = 24;

  /// How close to the pane's side the finger must hold a dragged widget to
  /// turn the page, and for how long.
  static const double turnEdge = 48;
  static const Duration turnDelay = Duration(milliseconds: 600);

  /// The span in [spans] nearest [cols] x [rows] (in cells, fractional
  /// while a resize handle is dragged); a tie goes to the smaller one.
  static GridSpan snap(List<GridSpan> spans, double cols, double rows) {
    final by = [...spans]..sort((a, b) {
        final area = a.cols * a.rows - b.cols * b.rows;
        return area != 0 ? area : a.cols - b.cols;
      });
    GridSpan? best;
    var bestD = double.infinity;
    for (final s in by) {
      final dc = s.cols - cols, dr = s.rows - rows;
      final d = dc * dc + dr * dr;
      if (d < bestD - 1e-9) {
        best = s;
        bestD = d;
      }
    }
    return best!;
  }

  @override
  State<HomePane> createState() => _HomePaneState();
}

/// Cell geometry of one page: [size] is the pager's area. Rows are each
/// followed by a gap (the last one too, above the dots).
@immutable
class HomeGrid {
  HomeGrid(this.size)
      : cellW = (size.width - HomePane.gap * (kHomeCols - 1)) / kHomeCols,
        cellH = (size.height - HomePane.gap * kHomeRows) / kHomeRows;
  final Size size;
  final double cellW;
  final double cellH;

  static const gap = HomePane.gap;

  Rect rect(int col, int row, GridSpan s) => Rect.fromLTWH(
      col * (cellW + gap),
      row * (cellH + gap),
      s.cols * cellW + (s.cols - 1) * gap,
      s.rows * cellH + (s.rows - 1) * gap);

  Rect rectOf(Placement p) => rect(p.col, p.row, p.span);

  /// The top-left cell nearest [topLeft] for a widget of [span], inside
  /// the grid.
  (int, int) cellAt(Offset topLeft, GridSpan span) => (
        (topLeft.dx / (cellW + gap)).round().clamp(0, kHomeCols - span.cols),
        (topLeft.dy / (cellH + gap)).round().clamp(0, kHomeRows - span.rows),
      );

  /// A width or height in cells (fractional).
  double colsFor(double w) => (w + gap) / (cellW + gap);
  double rowsFor(double h) => (h + gap) / (cellH + gap);
}

class _HomePaneState extends State<HomePane> {
  PageController _pager = PageController(keepPage: false);
  int _page = 0;
  bool _picking = false;
  bool _wasEditing = false;

  /// The stored page the picker adds to.
  int? _pickPage;

  /// Show the page holding this widget at the next build (after a move).
  String? _follow;

  /// Pages drawn at the last build.
  int _count = 0;

  /// Where a dragged or resized widget will land, in page coordinates.
  Rect? _ghost;
  final _area = GlobalKey();
  Timer? _turn;
  int _turnDir = 0;

  /// Where the finger holds the dragged widget, from its top left.
  Offset _grab = Offset.zero;

  /// The pages drawn: the owner's, then (editing) an empty one to drag or
  /// add a widget to. Never empty.
  static List<HomePage> _shown(HomeLayout layout, bool editing) {
    final pages = layout.pages;
    if (editing) return [...pages, HomePage(layout.newPage, const [])];
    return pages.isEmpty ? [const HomePage(0, [])] : pages;
  }

  static int _pageOf(List<HomePage> shown, String id) =>
      shown.indexWhere((p) => p.widgets.any((w) => w.spec.id == id));

  void _restart(int page) {
    _page = page;
    _pager.dispose();
    _pager = PageController(initialPage: page, keepPage: false);
  }

  /// The picker ended. A fresh PageView starts on its controller's initial
  /// page, so show the page holding [added], or the one the picker was
  /// opened from for a plain back, and keep the dots in step.
  void _closePicker(HomeLayout layout, String? added) {
    final shown = _shown(layout, context.dashRead.editingHome);
    var page = _page.clamp(0, shown.length - 1);
    if (added != null) {
      final i = _pageOf(shown, added);
      if (i >= 0) page = i;
    }
    setState(() {
      _picking = false;
      _restart(page);
    });
  }

  void _goTo(int page) {
    if (!_pager.hasClients || page == _page) return;
    setState(() => _page = page);
    if (MediaQuery.disableAnimationsOf(context)) {
      _pager.jumpToPage(page);
    } else {
      _pager.animateToPage(page,
          duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
    }
  }

  Offset _local(Offset global) =>
      (_area.currentContext!.findRenderObject()! as RenderBox)
          .globalToLocal(global);

  void _endDrag() {
    _turn?.cancel();
    _turnDir = 0;
    if (_ghost != null) setState(() => _ghost = null);
  }

  /// A widget is dragged over the pages: outline its landing cells, and
  /// turn the page while the finger holds it at a side.
  void _dragMove(
      DragTargetDetails<String> d, HomeLayout layout, HomeGrid g, int count) {
    final w = layout.visible.where((w) => w.spec.id == d.data).firstOrNull;
    if (w == null) return;
    final at = _local(d.offset);
    final (c, r) = g.cellAt(at, w.span);
    final ghost = g.rect(c, r, w.span);
    if (ghost != _ghost) setState(() => _ghost = ghost);
    final x = at.dx + _grab.dx;
    final dir = x < HomePane.turnEdge && _page > 0
        ? -1
        : x > g.size.width - HomePane.turnEdge && _page < count - 1
            ? 1
            : 0;
    if (dir == _turnDir) return;
    _turn?.cancel();
    _turnDir = dir;
    if (dir != 0) {
      _turn = Timer(HomePane.turnDelay, () {
        if (!mounted) return;
        _turnDir = 0; // the next move past the side turns again
        _goTo((_page + dir).clamp(0, count - 1));
      });
    }
  }

  void _drop(DragTargetDetails<String> d, HomeLayout layout, HomeGrid g,
      List<HomePage> shown) {
    final w = layout.visible.where((w) => w.spec.id == d.data).firstOrNull;
    _endDrag();
    if (w == null) return;
    final (c, r) = g.cellAt(_local(d.offset), w.span);
    _follow = d.data;
    layout.move(d.data, page: shown[_page].index, col: c, row: r);
  }

  @override
  void dispose() {
    _turn?.cancel();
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
          _restart(0);
        }
        _wasEditing = editing;
        if (_picking) {
          return WidgetPicker(
              layout: layout,
              page: _pickPage,
              onClose: (id) => _closePicker(layout, id));
        }
        final shown = _shown(layout, editing);
        void pick() => setState(() {
              _pickPage = shown[_page.clamp(0, shown.length - 1)].index;
              _picking = true;
            });
        final last = shown.length - 1;
        var jump = false;
        if (_follow case final id?) {
          _follow = null;
          final i = _pageOf(shown, id);
          if (i >= 0 && i != _page) {
            _page = i;
            jump = true;
          }
        } else if (editing && shown.length < _count && _page >= last) {
          // The page on screen went away (its last widget removed): show
          // the last of the owner's pages, not the empty one after it.
          _page = (last - 1).clamp(0, last);
          jump = true;
        }
        _count = shown.length;
        if (_page > last) {
          _page = last;
          jump = true;
        }
        if (jump) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _pager.hasClients) _pager.jumpToPage(_page);
          });
        }
        return Column(children: [
          if (editing) _EditBar(onAdd: pick, onDone: dash.doneEditingHome),
          Expanded(
            child: LayoutBuilder(builder: (context, box) {
              final g = HomeGrid(
                  Size(box.maxWidth, box.maxHeight - HomePane.dotsHeight));
              void ghost(Rect? r) => setState(() => _ghost = r);
              final pager = PageView(
                controller: _pager,
                onPageChanged: (i) => setState(() => _page = i),
                children: [
                  for (final page in shown)
                    Stack(children: [
                      for (final w in page.widgets)
                        Positioned.fromRect(
                          rect: g.rectOf(w.placement),
                          child: HomeWidgetView(
                              placed: w,
                              editing: editing,
                              grid: g,
                              onGhost: ghost,
                              onGrab: (o) => _grab = o),
                        ),
                      if (page.widgets.isEmpty)
                        Positioned.fromRect(
                          rect: g.rect(0, 0, GridSpan.small),
                          child: _AddCell(
                              key: Key(editing ? 'home.page.add' : 'home.add'),
                              onTap: pick),
                        ),
                    ]),
                ],
              );
              return Column(children: [
                SizedBox(
                  height: g.size.height,
                  child: Stack(key: _area, children: [
                    Positioned.fill(
                      child: !editing
                          ? pager
                          : DragTarget<String>(
                              onWillAcceptWithDetails: (_) => true,
                              onMove: (d) =>
                                  _dragMove(d, layout, g, shown.length),
                              onLeave: (_) => _endDrag(),
                              onAcceptWithDetails: (d) =>
                                  _drop(d, layout, g, shown),
                              builder: (context, _, __) => pager,
                            ),
                    ),
                    if (_ghost case final r?)
                      Positioned.fromRect(
                          rect: r,
                          child: const IgnorePointer(
                              child: _Outline(key: Key('home.ghost')))),
                  ]),
                ),
                SizedBox(
                  height: HomePane.dotsHeight,
                  child: shown.length > 1
                      ? PageDots(count: shown.length, index: _page)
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

/// One widget on Home, drawn at its span. Normal: tap opens its app,
/// long-press enters edit mode. Editing: press and hold to drag it (Home
/// drops it), × removes it, and the corner handle resizes it. The handle
/// sits on the corner facing the most room (bottom right unless the widget
/// already touches the right or bottom edge), × on the opposite corner.
class HomeWidgetView extends StatelessWidget {
  const HomeWidgetView(
      {super.key,
      required this.placed,
      this.editing = false,
      this.grid,
      this.onGhost,
      this.onGrab});
  final PlacedWidget placed;
  final bool editing;

  /// The page's geometry, for resizing (editing only).
  final HomeGrid? grid;

  /// Shows (or, with null, clears) the outline of where a resize lands.
  final ValueChanged<Rect?>? onGhost;

  /// A drag started, held this far from the widget's top left.
  final ValueChanged<Offset>? onGrab;

  @override
  Widget build(BuildContext context) {
    final spec = placed.spec;
    final dash = context.dashRead;
    final tile = CartTile(
      key: Key('home.${spec.id}'),
      semanticLabel: spec.title,
      // See-through over the theme's scene.
      color: context.palette.glassTile,
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
      onTap: editing ? null : () => dash.open(placed.app.id),
      child: IgnorePointer(
          ignoring: editing, child: spec.builder(context, placed.span)),
    );
    if (!editing) {
      return GestureDetector(onLongPress: dash.editHome, child: tile);
    }
    final layout = dash.homeLayout;
    final p = context.palette;
    final at = placed.placement;
    final left = at.col > 0 && at.col + at.span.cols == kHomeCols;
    final top = at.row > 0 && at.row + at.span.rows == kHomeRows;
    return LayoutBuilder(builder: (context, box) {
      return LongPressDraggable<String>(
        data: spec.id,
        dragAnchorStrategy: (d, context, position) {
          final o = childDragAnchorStrategy(d, context, position);
          onGrab?.call(o);
          return o;
        },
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
        child: Stack(children: [
          Positioned.fill(child: tile),
          Positioned(
            top: top ? null : 0,
            bottom: top ? 0 : null,
            left: left ? null : 0,
            right: left ? 0 : null,
            child: _EditButton(
              key: Key('home.edit.remove.${spec.id}'),
              icon: Icons.close_rounded,
              label: 'Remove ${spec.title}',
              onTap: () => layout.remove(spec.id),
            ),
          ),
          if (spec.spans.length > 1 && grid != null)
            Positioned(
              top: top ? 0 : null,
              bottom: top ? null : 0,
              left: left ? 0 : null,
              right: left ? null : 0,
              child: _ResizeHandle(
                key: Key('home.edit.resize.${spec.id}'),
                placed: placed,
                grid: grid!,
                left: left,
                top: top,
                onGhost: onGhost ?? (_) {},
                onResize: (span, col, row) =>
                    layout.resize(spec.id, span, col: col, row: row),
              ),
            ),
        ]),
      );
    });
  }
}

/// A pan that claims the pointer as soon as it is down, so a drag that
/// starts on the resize handle never turns the page or starts a move.
class _EagerPan extends PanGestureRecognizer {
  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    resolve(GestureDisposition.accepted);
  }
}

/// The resize handle: a 64 px corner control. Dragging it grows or shrinks
/// the widget away from the opposite corner; the outline snaps to the
/// nearest span the widget offers and the widget takes it on release.
class _ResizeHandle extends StatefulWidget {
  const _ResizeHandle(
      {super.key,
      required this.placed,
      required this.grid,
      required this.left,
      required this.top,
      required this.onGhost,
      required this.onResize});
  final PlacedWidget placed;
  final HomeGrid grid;

  /// The handle is on the left (top) edge: dragging left (up) grows.
  final bool left;
  final bool top;
  final ValueChanged<Rect?> onGhost;
  final void Function(GridSpan span, int col, int row) onResize;

  @override
  State<_ResizeHandle> createState() => _ResizeHandleState();
}

class _ResizeHandleState extends State<_ResizeHandle> {
  Offset _drag = Offset.zero;

  /// The span and top-left cell the drag so far snaps to.
  (GridSpan, int, int) _target() {
    final g = widget.grid;
    final at = widget.placed.placement;
    final r = g.rectOf(at);
    final w = r.width + (widget.left ? -_drag.dx : _drag.dx);
    final h = r.height + (widget.top ? -_drag.dy : _drag.dy);
    final span =
        HomePane.snap(widget.placed.spec.spans, g.colsFor(w), g.rowsFor(h));
    final col = widget.left ? at.col + at.span.cols - span.cols : at.col;
    final row = widget.top ? at.row + at.span.rows - span.rows : at.row;
    return (
      span,
      col.clamp(0, kHomeCols - span.cols),
      row.clamp(0, kHomeRows - span.rows),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Semantics(
      label: 'Resize ${widget.placed.spec.title}',
      child: RawGestureDetector(
        behavior: HitTestBehavior.opaque,
        gestures: {
          _EagerPan: GestureRecognizerFactoryWithHandlers<_EagerPan>(
            _EagerPan.new,
            (r) => r
              ..onStart = ((_) => _drag = Offset.zero)
              ..onUpdate = (d) {
                _drag += d.delta;
                final (s, c, row) = _target();
                widget.onGhost(widget.grid.rect(c, row, s));
              }
              ..onEnd = (_) {
                final (s, c, row) = _target();
                widget.onGhost(null);
                widget.onResize(s, c, row);
              }
              ..onCancel = () => widget.onGhost(null),
          ),
        },
        child: SizedBox(
          width: 64,
          height: 64,
          child: Center(
            child: Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(color: p.text, shape: BoxShape.circle),
              // The arrows point along the drag: ↖↘ on the bottom-right
              // and top-left corners, ↗↙ on the others.
              child: RotatedBox(
                quarterTurns: widget.left == widget.top ? 1 : 0,
                child: Icon(Icons.open_in_full_rounded,
                    size: 20, color: p.background),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Where a dragged or resized widget will land: an accent outline.
class _Outline extends StatelessWidget {
  const _Outline({super.key});

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: p.accent.withValues(alpha: .12),
        borderRadius: BorderRadius.circular(CartMetrics.tileRadius),
        border: Border.all(color: p.accent, width: 3),
      ),
    );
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
  const _AddCell({super.key, required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    return CartTile(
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
