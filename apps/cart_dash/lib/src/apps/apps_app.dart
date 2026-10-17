import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../dash_controller.dart';

/// Apps: every registered app with enable/disable and order (persisted).
/// Built-ins use the same registry mini apps will use (M6).
class AppsScreen extends StatelessWidget {
  const AppsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final reg = context.dash.registry;
    final all = reg.all;
    return CartPanel(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Apps', style: t.title),
        Text('On, off and order for the dock', style: t.small),
        const SizedBox(height: 10),
        Expanded(
          child: ListView.separated(
            itemCount: all.length,
            separatorBuilder: (_, __) => Divider(height: 1, color: p.line),
            itemBuilder: (context, i) {
              final a = all[i];
              final on = reg.isEnabled(a.id);
              return SizedBox(
                key: Key('apps.${a.id}'),
                height: 64,
                child: Row(children: [
                  Icon(a.icon, size: 30, color: on ? p.accent : p.textFaint),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Text(a.label,
                        style: t.body.copyWith(color: on ? p.text : p.textDim)),
                  ),
                  if (a.locked)
                    Text('always on', style: t.caption)
                  else
                    Switch(
                      key: Key('apps.${a.id}.enabled'),
                      value: on,
                      onChanged: (v) => reg.setEnabled(a.id, v),
                    ),
                  const SizedBox(width: 8),
                  IconButton(
                    key: Key('apps.${a.id}.up'),
                    tooltip: 'Move up',
                    onPressed: i == 0 ? null : () => reg.move(a.id, -1),
                    icon: const Icon(Icons.keyboard_arrow_up_rounded, size: 30),
                  ),
                  IconButton(
                    key: Key('apps.${a.id}.down'),
                    tooltip: 'Move down',
                    onPressed:
                        i == all.length - 1 ? null : () => reg.move(a.id, 1),
                    icon:
                        const Icon(Icons.keyboard_arrow_down_rounded, size: 30),
                  ),
                ]),
              );
            },
          ),
        ),
        Text('Mini apps (drop-in folders) arrive in M6.',
            style: t.caption.copyWith(color: p.textFaint)),
      ]),
    );
  }
}
