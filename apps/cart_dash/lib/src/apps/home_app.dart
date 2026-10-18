import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../dash_controller.dart';
import '../widgets/home_layout.dart';
import '../widgets/widget_spec.dart';

/// Home: the owner's widgets ([HomeLayout]) in order, two columns, three
/// rows a page (a wide widget takes a whole row), paged sideways with dots
/// when there is more than one page. Tapping a widget opens its app in this
/// pane; the car stage stays.
class HomePane extends StatefulWidget {
  const HomePane({super.key});

  static const double gap = 16;
  static const int rowsPerPage = 3;

  /// Rows: a wide widget alone, small ones in pairs, in list order (a wide
  /// widget closes a half-filled row). A null cell is small.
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
  final _pager = PageController();
  int _page = 0;

  @override
  void dispose() {
    _pager.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final layout = context.dash.homeLayout;
    return ListenableBuilder(
      listenable: layout,
      builder: (context, _) {
        final all = HomePane.rows(layout.visible);
        final pages = <List<List<PlacedWidget?>>>[
          for (var i = 0; i < all.length; i += HomePane.rowsPerPage)
            all.sublist(i, (i + HomePane.rowsPerPage).clamp(0, all.length)),
        ];
        return LayoutBuilder(builder: (context, box) {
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
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                for (final (i, c) in row.indexed) ...[
                                  if (i > 0) const SizedBox(width: gap),
                                  Expanded(child: HomeWidgetView(placed: c!)),
                                ],
                                if (row.length == 1 &&
                                    row.single!.size == WidgetSize.small)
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
        });
      },
    );
  }
}

/// One widget on Home: its live content in a tile; tapping opens its app.
class HomeWidgetView extends StatelessWidget {
  const HomeWidgetView({super.key, required this.placed});
  final PlacedWidget placed;

  @override
  Widget build(BuildContext context) {
    final spec = placed.spec;
    return CartTile(
      key: Key('home.${spec.id}'),
      semanticLabel: spec.title,
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
      onTap: () => context.dashRead.open(placed.app.id),
      child: spec.builder(context, placed.size),
    );
  }
}
