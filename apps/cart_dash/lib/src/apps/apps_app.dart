import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../dash_controller.dart';
import '../head_unit/audio/sound_page.dart' show kSoundAppId;
import '../shell/pane.dart';

/// Apps: every enabled app as a tile (tap opens it); Edit switches to the
/// list with on/off, full width (the focus layout) and order (persisted).
/// Home, Apps and Settings are always on. Built-ins use the same registry mini apps will use.
class AppsPane extends StatefulWidget {
  const AppsPane({super.key});

  @override
  State<AppsPane> createState() => _AppsPaneState();
}

class _AppsPaneState extends State<AppsPane> {
  bool _edit = false;

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      PaneHeader(
        title: 'Apps',
        trailing: TextButton(
          key: const Key('apps.edit'),
          onPressed: () => setState(() => _edit = !_edit),
          child: Text(_edit ? 'Done' : 'Edit'),
        ),
      ),
      const SizedBox(height: 8),
      Expanded(child: _edit ? const _EditList() : const _Grid()),
    ]);
  }
}

class _Grid extends StatelessWidget {
  const _Grid();

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final dash = context.dash;
    final apps = [
      for (final a in dash.registry.enabled)
        if (a.id != 'builtin.apps' &&
            a.id != kHomeAppId &&
            (a.id != kSoundAppId || dash.sound != null))
          a
    ];
    // Tiles about 150 px across: 3 columns at 512 px, 4 beside the
    // narrower stage (~608 px).
    return LayoutBuilder(
        builder: (context, box) => GridView.count(
              crossAxisCount: (box.maxWidth / 150).floor().clamp(3, 6),
              mainAxisSpacing: 16,
              crossAxisSpacing: 16,
              childAspectRatio: 1.05,
              children: [
                for (final a in apps)
                  CartTile(
                    key: Key('apps.open.${a.id}'),
                    semanticLabel: a.label,
                    onTap: () => a.id == kSettingsAppId
                        ? context.dashRead.openSettings()
                        : context.dashRead.open(a.id),
                    child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(a.icon, size: 38, color: p.text),
                          const SizedBox(height: 12),
                          // Shrinks a long name ("Controller") to fit the
                          // tile rather than cutting it off.
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(a.label,
                                  maxLines: 1,
                                  style: t.body
                                      .copyWith(fontWeight: FontWeight.w600)),
                            ),
                          ),
                        ]),
                  ),
              ],
            ));
  }
}

class _EditList extends StatelessWidget {
  const _EditList();

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final dash = context.dash;
    final reg = dash.registry;
    // Sound only where the head unit has sound settings.
    final all = [
      for (final a in reg.all)
        if (a.id != kSoundAppId || dash.sound != null) a
    ];
    return ListView.separated(
      itemCount: all.length,
      separatorBuilder: (_, __) => Divider(height: 1, color: p.line),
      itemBuilder: (context, i) {
        final a = all[i];
        final on = reg.isEnabled(a.id);
        return SizedBox(
          key: Key('apps.${a.id}'),
          height: 68,
          child: Row(children: [
            Icon(a.icon, size: 28, color: on ? p.text : p.textFaint),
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
            // Full width (the focus layout) or beside the car stage.
            if (a.id == kHomeAppId)
              const SizedBox(width: 48)
            else
              IconButton(
                key: Key('apps.${a.id}.focus'),
                tooltip:
                    reg.wantsFocus(a.id) ? 'Full width' : 'Beside the cart',
                onPressed: () => reg.setFocus(a.id, !reg.wantsFocus(a.id)),
                icon: Icon(Icons.open_in_full_rounded,
                    size: 26,
                    color: reg.wantsFocus(a.id) ? p.accent : p.textFaint),
              ),
            IconButton(
              key: Key('apps.${a.id}.up'),
              tooltip: 'Move up',
              onPressed: i == 0 ? null : () => reg.swap(a.id, all[i - 1].id),
              icon: const Icon(Icons.keyboard_arrow_up_rounded, size: 30),
            ),
            IconButton(
              key: Key('apps.${a.id}.down'),
              tooltip: 'Move down',
              onPressed: i == all.length - 1
                  ? null
                  : () => reg.swap(a.id, all[i + 1].id),
              icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 30),
            ),
          ]),
        );
      },
    );
  }
}
