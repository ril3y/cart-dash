import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../dash_controller.dart';
import '../shell/status_bar.dart' show StatusBar;
import 'notice_center.dart';

/// The top bar's badge: a small dot while there are unseen notices, red
/// when one of them is a safety notice (a weather alert). Nothing at all
/// when everything has been seen.
class NoticeDot extends StatelessWidget {
  const NoticeDot({super.key});

  static const double size = 12;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final notices = context.dash.notices;
    return ListenableBuilder(
      listenable: notices,
      builder: (context, _) {
        final b = notices.badge;
        if (b == NoticeBadge.none) return const SizedBox.shrink();
        final safety = b == NoticeBadge.safety;
        // Takes no width: it is centred in the gap between the battery
        // and the clock (on either side of the screen), so nothing in the
        // bar moves when it comes and goes. (The whole bar opens the
        // Control Center with a pull.)
        return SizedBox(
          width: 0,
          height: StatusBar.height,
          child: OverflowBox(
            maxWidth: 20,
            alignment: Alignment.center,
            child: Semantics(
              label: safety ? 'New alert' : 'New notifications',
              child: SizedBox(
                key: Key('status.notices.${b.name}'),
                width: 20,
                height: StatusBar.height,
                child: Center(
                  child: Container(
                    width: size,
                    height: size,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: safety ? p.fault : p.accent,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
