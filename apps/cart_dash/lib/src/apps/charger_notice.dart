import 'package:flutter/material.dart';

import '../settings.dart';

/// The charger command notice: shown before the first live Start / Stop
/// (in the wording style of Charger Link's first-run notice). Until it is
/// accepted, `ChargerCommandGate` keeps live commands blocked with
/// `ChargerCommandGate.noticeReason`.
const chargerNoticeTitle = 'Before you control the charger';

const chargerNoticeBody =
    'Start and Stop act on a real, high-current battery charger: Start '
    'begins a charge cycle on the cart\'s pack and Stop ends it. Follow the '
    'charger and battery manufacturer\'s instructions, and never leave a '
    'charge unattended if they advise against it.\n\n'
    'You are responsible for operating your charger and batteries safely. '
    'Cart Dash is provided as is, without warranty, and is not made by or '
    'affiliated with the charger\'s maker.\n\n'
    'If anything looks wrong, unplug the charger from the wall: with no AC '
    'power, no charge can run.';

/// Shows the notice; on Accept records it in [settings] (saved with the
/// date when "Don't show this again" is ticked, else for this run only).
/// Returns true when accepted.
Future<bool> showChargerNotice(
    BuildContext context, DashSettings settings) async {
  var remember = false;
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => StatefulBuilder(
      builder: (c, setState) => AlertDialog(
        key: const Key('chargerNotice'),
        title: const Text(chargerNoticeTitle),
        content: SizedBox(
          width: 560,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(chargerNoticeBody),
                const SizedBox(height: 12),
                CheckboxListTile(
                  key: const Key('chargerNotice.remember'),
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  value: remember,
                  onChanged: (v) => setState(() => remember = v ?? false),
                  title: const Text("Don't show this again"),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
              key: const Key('chargerNotice.cancel'),
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Cancel')),
          FilledButton(
              key: const Key('chargerNotice.accept'),
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Accept')),
        ],
      ),
    ),
  );
  if (ok != true) return false;
  settings.acceptChargerNotice(remember: remember);
  return true;
}
