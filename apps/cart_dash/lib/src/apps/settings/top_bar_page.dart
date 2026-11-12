// Settings › Theme & display › Top bar.
part of '../settings_app.dart';

/// Settings › Top bar: which live figures sit beside the battery glyph, in
/// order (up to [kTopBarMax]). Pinned ones are listed first, in bar order.
class _TopBarSection extends StatelessWidget {
  const _TopBarSection();

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final dash = context.dash;
    final s = dash.settings;
    final offered = dash.registry.topBarStats;
    final on = [
      for (final id in s.topBar)
        if (dash.registry.topBarStat(id) case final o?) o.stat
    ];
    final full = on.length >= kTopBarMax;
    void set(List<TopBarStat> l) => s.topBar = [
          for (final st in l) st.id,
          // Ids no enabled app offers now (an app switched off, a figure
          // since removed) keep their place at the end.
          for (final id in s.topBar)
            if (dash.registry.topBarStat(id) == null) id
        ];

    Widget row(TopBarStat st, int? i) => Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: CartTile(
            key: Key('settings.topbar.${st.id}'),
            padding: const EdgeInsets.fromLTRB(20, 8, 12, 8),
            onTap: i == null && full
                ? null
                : () => set(i == null ? [...on, st] : ([...on]..remove(st))),
            child: SizedBox(
              height: 64,
              child: Row(children: [
                Icon(st.icon, size: 26, color: p.textDim),
                const SizedBox(width: 14),
                Expanded(
                  child: Text(st.label,
                      maxLines: 2,
                      style: context.type.body
                          .copyWith(fontWeight: FontWeight.w600)),
                ),
                // The live figure as the bar shows it ("—" while there is
                // nothing to show).
                ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 180),
                    child: FittedBox(
                        fit: BoxFit.scaleDown, child: TopBarFigure(st))),
                const SizedBox(width: 8),
                if (i != null && i > 0)
                  IconButton(
                    key: Key('settings.topbar.${st.id}.up'),
                    tooltip: 'Move left',
                    constraints:
                        const BoxConstraints(minWidth: 64, minHeight: 64),
                    icon: Icon(Icons.arrow_upward_rounded, color: p.text),
                    onPressed: () => set([...on]
                      ..removeAt(i)
                      ..insert(i - 1, st)),
                  )
                else
                  const SizedBox(width: 64),
                Switch(
                  key: Key('settings.topbar.${st.id}.switch'),
                  value: i != null,
                  onChanged: i == null && full
                      ? null
                      : (v) => set(v ? [...on, st] : ([...on]..remove(st))),
                ),
              ]),
            ),
          ),
        );

    Widget heading(String text, {IconData? icon, Key? key}) => Padding(
          key: key,
          padding: const EdgeInsets.fromLTRB(4, 8, 4, 10),
          child: Row(children: [
            if (icon != null) ...[
              Icon(icon, size: 22, color: p.textDim),
              const SizedBox(width: 10),
            ],
            Text(text,
                style: context.type.small
                    .copyWith(color: p.textDim, fontWeight: FontWeight.w700)),
          ]),
        );

    // The rest, grouped by the app that offers them, in app order.
    final groups = <AppEntry, List<TopBarStat>>{};
    for (final (:app, :stat) in offered) {
      if (!on.contains(stat)) (groups[app] ??= []).add(stat);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: Text(
            'Up to $kTopBarMax figures beside the battery, left to right in '
            'this order; a tap on one opens its app. A figure steps aside '
            'while its own page, widget or the stage shows it, and while it '
            'has nothing to show.',
            key: const Key('settings.topbar.note'),
            style: context.type.caption),
      ),
      if (on.isNotEmpty) heading('In the top bar'),
      for (final (i, st) in on.indexed) row(st, i),
      for (final MapEntry(key: app, value: stats) in groups.entries) ...[
        heading(app.label,
            icon: app.icon, key: Key('settings.topbar.app.${app.id}')),
        for (final st in stats) row(st, null),
      ],
    ]);
  }
}
