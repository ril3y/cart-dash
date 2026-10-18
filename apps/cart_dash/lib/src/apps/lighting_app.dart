import 'package:cart_core/cart_core.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../bus_model.dart';
import '../dash_controller.dart';
import '../shell/pane.dart';

/// Lighting: the headlight state (`body.lights`) and, on the Mac, the
/// simulator toggle that stands in for the head unit's ILL input. One big
/// tile; its switch is the state (the stage shows a lamp icon while on).
class LightingPane extends StatelessWidget {
  const LightingPane({super.key});

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final bus = context.bus;
    final b = context.dash.backend;
    final sim = b.simLights != null;
    final known = bus[Keys.bodyLights] != null;
    final on = bus.flag(Keys.bodyLights) ?? false;
    void toggle() => b.setSimLights(!on);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const PaneHeader(title: 'Lighting'),
      const SizedBox(height: 8),
      CartTile(
        key: const Key('lighting.tile'),
        padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 18),
        onTap: sim ? toggle : null,
        semanticLabel: 'Headlights',
        child: Row(children: [
          HeadlampIcon(size: 36, color: on ? p.text : p.textFaint),
          const SizedBox(width: 18),
          Expanded(
            child: Text('Headlights',
                style: t.label
                    .copyWith(color: p.text, fontWeight: FontWeight.w700)),
          ),
          if (known || sim)
            Switch(
              key: const Key('lighting.headlights'),
              value: on,
              onChanged: sim ? (_) => toggle() : null,
            )
          else
            Text('—', key: const Key('lighting.unknown'), style: t.label),
        ]),
      ),
      const SizedBox(height: 14),
      if (sim || known)
        Text(
            sim
                ? 'Simulated: stands in for the head unit\'s ILL input.'
                : 'Follows the head unit\'s ILL input.',
            style: t.small),
      const SizedBox(height: 6),
      Text(
          'With Theme on Auto the dash turns to night while the '
          'headlights are on.',
          style: t.small),
    ]);
  }
}
