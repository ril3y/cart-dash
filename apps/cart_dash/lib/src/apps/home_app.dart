import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../dash_controller.dart';
import '../registry.dart';
import 'media_app.dart';

/// Home: the enabled apps' tiles in registry order, two columns, three rows
/// a page (a wide tile takes a whole row), paged sideways with dots when
/// there is more than one page. Tapping a tile opens that app in this pane;
/// the car stage stays.
class HomePane extends StatefulWidget {
  const HomePane({super.key});

  static const double gap = 16;
  static const int rowsPerPage = 3;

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

  /// Rows of tiles: a wide tile alone, small tiles in pairs.
  static List<List<AppEntry>> rows(List<AppEntry> apps) {
    final out = <List<AppEntry>>[];
    List<AppEntry>? half;
    for (final a in apps) {
      if (a.homeTile!.wide) {
        out.add([a]);
      } else if (half != null) {
        half.add(a);
        half = null;
      } else {
        half = [a];
        out.add(half);
      }
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    final apps = [
      for (final a in dash.registry.enabled)
        if (a.homeTile != null) a
    ];
    final all = rows(apps);
    final pages = <List<List<AppEntry>>>[
      for (var i = 0; i < all.length; i += HomePane.rowsPerPage)
        all.sublist(i, (i + HomePane.rowsPerPage).clamp(0, all.length)),
    ];
    return LayoutBuilder(builder: (context, box) {
      // Rows fill the pane: three a page above the dots.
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
                            for (final (i, a) in row.indexed) ...[
                              if (i > 0) const SizedBox(width: HomePane.gap),
                              Expanded(child: HomeTileView(app: a)),
                            ],
                            if (row.length == 1 && !row.single.homeTile!.wide)
                              const Expanded(child: SizedBox()),
                          ]),
                    ),
                    const SizedBox(height: HomePane.gap),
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
  }
}

/// One app's tile: its own builder, or icon + label (+ subtitle).
class HomeTileView extends StatelessWidget {
  const HomeTileView({super.key, required this.app});
  final AppEntry app;

  @override
  Widget build(BuildContext context) {
    final tile = app.homeTile!;
    final p = context.palette;
    final t = context.type;
    final custom = tile.builder;
    final sub = tile.subtitle?.call(context);
    return CartTile(
      key: Key('home.${app.id}'),
      semanticLabel: app.label,
      padding: custom == null
          ? const EdgeInsets.all(16)
          : const EdgeInsets.fromLTRB(20, 20, 20, 18),
      onTap: () => context.dashRead.open(app.id),
      child: custom != null
          ? custom(context)
          : Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              Icon(app.icon, size: 40, color: p.text),
              const SizedBox(height: 14),
              Text(app.label,
                  style: t.body
                      .copyWith(fontSize: 22, fontWeight: FontWeight.w600)),
              SizedBox(
                height: 24,
                child: sub == null
                    ? null
                    : Text(sub,
                        key: Key('home.${app.id}.sub'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: t.small.copyWith(fontSize: 16)),
              ),
            ]),
    );
  }
}

/// Home while moving: the now-playing glance when Media is on, else
/// nothing (the stage carries the drive).
class HomeGlance extends StatelessWidget {
  const HomeGlance({super.key});

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    if (!dash.registry.isEnabled(kMediaAppId)) {
      return const SizedBox.expand(key: Key('home.glance'));
    }
    return const MediaGlance(key: Key('home.glance'));
  }
}
