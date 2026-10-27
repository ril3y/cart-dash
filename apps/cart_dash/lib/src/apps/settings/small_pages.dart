// Settings › Trips, Media, Charger and Home.
part of '../settings_app.dart';

/// "500 yd", "½ mi", "1 mi" for a trip length in metres.
String tripKeepLabel(double m) {
  final mi = m / 1609.344;
  if ((mi - 1).abs() < 1e-6) return '1 mi';
  if ((mi - .5).abs() < 1e-6) return '½ mi';
  if (mi >= .5) return '${mi.toStringAsFixed(2)} mi';
  return '${(m / 0.9144).round()} yd';
}

/// Settings › Trips: how far a drive must go to be logged as a trip.
class _TripsSection extends StatelessWidget {
  const _TripsSection();

  @override
  Widget build(BuildContext context) {
    final s = context.dash.settings;
    return ListenableBuilder(
      listenable: s,
      builder: (context, _) => _Row(
        label: 'Keep trips longer than',
        sub: 'A key on that covers less (moving the cart in the garage, '
            'checking the dash) is not logged',
        child: SegmentedButton<double>(
          key: const Key('settings.tripKeep'),
          showSelectedIcon: false,
          segments: [
            for (final m in kTripKeepChoices)
              ButtonSegment(value: m, label: Text(tripKeepLabel(m))),
          ],
          selected: {
            kTripKeepChoices.reduce((a, b) =>
                (a - s.tripKeepMeters).abs() <= (b - s.tripKeepMeters).abs()
                    ? a
                    : b)
          },
          onSelectionChanged: (v) => s.tripKeepMeters = v.single,
        ),
      ),
    );
  }
}

/// Settings › Media: the opt-in album-art lookup.
class _MediaSection extends StatelessWidget {
  const _MediaSection();

  @override
  Widget build(BuildContext context) {
    final settings = context.dash.settings;
    final on = settings.albumArtOnline;
    return CartTile(
      padding: const EdgeInsets.fromLTRB(20, 16, 12, 16),
      onTap: () => settings.albumArtOnline = !on,
      child: _SwitchRow(
        label: 'Look up album art online',
        sub: "Sends the song title and artist to Apple's iTunes search to "
            "find the cover. Only on a network that isn't metered; covers are "
            'saved on the head unit.',
        toggle: Switch(
          key: const Key('settings.albumArtOnline'),
          value: on,
          onChanged: (v) => settings.albumArtOnline = v,
        ),
      ),
    );
  }
}

class _ChargerSection extends StatefulWidget {
  const _ChargerSection();

  @override
  State<_ChargerSection> createState() => _ChargerSectionState();
}

class _ChargerSectionState extends State<_ChargerSection> {
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    final bus = context.bus;
    final b = dash.backend;
    final released = bus.flag(Keys.chargerReleased) ?? b.chargerReleased;
    Future<void> set(bool v) async {
      setState(() => _busy = true);
      try {
        await b.setChargerReleased(v);
      } finally {
        if (mounted) setState(() => _busy = false);
      }
    }

    final settings = dash.settings;
    final acceptedAt = settings.chargerNoticeAcceptedAt;
    final accepted = settings.chargerNoticeAccepted;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      CartTile(
        padding: const EdgeInsets.fromLTRB(20, 16, 12, 16),
        onTap: _busy ? null : () => set(!released),
        child: _SwitchRow(
          label: 'Release charger',
          sub: 'Drops the charger link so the phone app can connect',
          toggle: Switch(
            key: const Key('settings.release'),
            value: released,
            onChanged: _busy ? null : set,
          ),
        ),
      ),
      const SizedBox(height: 12),
      CartTile(
        padding: const EdgeInsets.fromLTRB(20, 16, 12, 16),
        child: Row(children: [
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Charger command notice',
                  style:
                      context.type.body.copyWith(fontWeight: FontWeight.w600)),
              Text(
                  key: const Key('settings.chargerNotice.status'),
                  acceptedAt != null
                      ? 'Accepted ${shortDateText(acceptedAt, dash.now())}'
                          ' · not shown again'
                      : accepted
                          ? 'Accepted until the dash restarts'
                          : 'Shown before the first Start or Stop',
                  style: context.type.caption),
            ]),
          ),
          const SizedBox(width: 12),
          TextButton(
            key: const Key('settings.chargerNotice.reset'),
            onPressed: accepted ? settings.resetChargerNotice : null,
            child: const Text('Show the charger command notice again'),
          ),
        ]),
      ),
    ]);
  }
}

class _HomeSection extends StatelessWidget {
  const _HomeSection();

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    final n = dash.homeLayout.visible.length;
    return _Row(
      label: 'Widgets',
      sub: '$n on Home. You can also long-press Home to edit it.',
      child: TextButton(
        key: const Key('settings.home.edit'),
        style: TextButton.styleFrom(minimumSize: const Size(64, 64)),
        onPressed: dash.editHome,
        child: const Text('Edit widgets'),
      ),
    );
  }
}
