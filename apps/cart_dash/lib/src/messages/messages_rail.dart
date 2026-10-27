import 'package:cart_core/cart_core.dart' show Keys;
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../bus_model.dart';
import '../dash_controller.dart';
import 'messages_app.dart' show UnreadBadge;

/// Messages joins the rail once a relay box is bound, or the simulated box
/// is running (owner decision 10).
bool messagesOnRail(BuildContext context) {
  final s = context.dash.relayStatus;
  return s.binding != null || s.mode == 'sim';
}

/// The rail icon's badge: unread DMs (`mesh.unread`), or a dot when only
/// broadcasts are unread (`mesh.unread_broadcast`). Counts only: no text
/// reaches the bus.
Widget? messagesBadge(BuildContext context) {
  final bus = context.bus;
  final dms = bus.number(Keys.meshUnread)?.round() ?? 0;
  if (dms > 0) {
    return UnreadBadge(
        key: const Key('rail.messages.badge'), count: dms, size: 26);
  }
  final bc = bus.number(Keys.meshUnreadBroadcast)?.round() ?? 0;
  if (bc <= 0) return null;
  return Container(
      key: const Key('rail.messages.dot'),
      width: 14,
      height: 14,
      decoration:
          BoxDecoration(color: context.palette.accent, shape: BoxShape.circle));
}
