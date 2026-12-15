// Settings › Theme & display: colour, theme, info side, brightness, idle dim.
part of '../settings_app.dart';

/// Body colours offered by the picker (white = the render as-is).
const kCartColors = <String, Color>{
  'White': Color(0xFFFFFFFF),
  'Black': Color(0xFF2B2D30),
  'Silver': Color(0xFFB9BEC5),
  'Champagne': Color(0xFFD9C6A3),
  'Red': Color(0xFFC6262E),
  'Blue': Color(0xFF2C5DB8),
  'Green': Color(0xFF2E7D4F),
  'Yellow': Color(0xFFE8C02E),
};

/// The Display page's title and Settings row: the theme is what owners
/// come for, so it is named first.
const kDisplayTitle = 'Theme & display';

/// The Settings row's value: the theme, then day / night ("Island · Auto").
String displayEntryValue(DashSettings s) =>
    '${s.themePack.name} · ${switch (s.theme) {
      ThemeChoice.auto => 'Auto',
      ThemeChoice.day => 'Day',
      ThemeChoice.night => 'Night',
    }}';

class _DisplaySection extends StatelessWidget {
  const _DisplaySection();

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final s = context.dash.settings;
    bool sel(Color c) => s.cartColor.toARGB32() == c.toARGB32();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      // Theme first, its day / night control right under the cards: each
      // theme has both looks.
      const _Row(
        label: 'Theme',
        sub: 'Each theme has a day and a night look',
        child: _ThemePicker(),
      ),
      // Theme files that did not load, and why (docs/themes.md).
      for (final MapEntry(key: file, value: why) in s.themes.refused.entries)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Text(
              key: Key('settings.themeRefused.$file'),
              'Theme file $file not loaded: ${why.join('; ')}',
              style: context.type.small.copyWith(color: p.warn)),
        ),
      _Row(
        label: 'Day and night',
        sub: 'Auto: night with the headlights on, or from dusk to dawn '
            '(7 PM to 7 AM until the dash has a GPS position)',
        child: SegmentedButton<ThemeChoice>(
          key: const Key('settings.theme'),
          showSelectedIcon: false,
          segments: const [
            ButtonSegment(value: ThemeChoice.auto, label: Text('Auto')),
            ButtonSegment(value: ThemeChoice.day, label: Text('Day')),
            ButtonSegment(value: ThemeChoice.night, label: Text('Night')),
          ],
          selected: {s.theme},
          onSelectionChanged: (v) => s.theme = v.single,
        ),
      ),
      _Row(
        label: 'Driver info side',
        sub: 'The cart, speed and gear on this side of the screen',
        child: Row(children: [
          SegmentedButton<InfoSide>(
            key: const Key('settings.infoSide'),
            showSelectedIcon: false,
            segments: [
              for (final side in InfoSide.values)
                ButtonSegment(value: side, label: Text(side.label)),
            ],
            selected: {s.infoSide},
            onSelectionChanged: (v) => s.infoSide = v.single,
          ),
          const SizedBox(width: 24),
          InfoSidePreview(side: s.infoSide),
        ]),
      ),
      _Row(
        label: 'Cart name',
        sub: 'Shown at the top of the screen',
        child: TextFormField(
          key: const Key('settings.cartName'),
          initialValue: s.cartName ?? context.dash.profile.wordmark,
          textCapitalization: TextCapitalization.words,
          maxLength: 24,
          onFieldSubmitted: (v) => s.cartName = v,
          onChanged: (v) => s.cartName = v,
        ),
      ),
      _Row(
        label: 'Top bar',
        sub: 'Live figures beside the battery, always in view',
        child: Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            key: const Key('settings.topbar.open'),
            style: TextButton.styleFrom(minimumSize: const Size(64, 64)),
            onPressed: () => context.dashRead.openSettings('topbar'),
            child: Text(switch ([
              for (final id in s.topBar)
                if (context.dash.registry.topBarStat(id) case final o?)
                  o.stat.label
            ]) {
              [] => 'Choose figures',
              final l => l.join(' · '),
            }),
          ),
        ),
      ),
      _Row(
        label: 'Cart colour',
        sub: 'Tints the body paint on the stage (never the seats or roof)',
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Wrap(children: [
            for (final e in kCartColors.entries)
              Semantics(
                label: e.key,
                selected: sel(e.value),
                button: true,
                child: GestureDetector(
                  key: Key('settings.color.${e.key}'),
                  behavior: HitTestBehavior.opaque,
                  onTap: () => s.cartColor = e.value,
                  child: SizedBox(
                    width: 64,
                    height: 64,
                    child: Center(
                      child: Container(
                        width: 54,
                        height: 54,
                        padding: const EdgeInsets.all(4),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(
                              color:
                                  sel(e.value) ? p.accent : Colors.transparent,
                              width: 3),
                        ),
                        child: Container(
                          decoration: BoxDecoration(
                            color: e.value,
                            shape: BoxShape.circle,
                            border: Border.all(color: p.line, width: 1.5),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ]),
          const SizedBox(height: 10),
          Row(children: [
            Text('Custom', style: context.type.caption),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Slider(
                  key: const Key('settings.hue'),
                  value: HSVColor.fromColor(s.cartColor).hue,
                  max: 359,
                  onChanged: (h) =>
                      s.cartColor = HSVColor.fromAHSV(1, h, .75, .80).toColor(),
                ),
              ),
            ),
            Text(hexColor(s.cartColor), style: context.type.caption),
          ]),
        ]),
      ),
      const _SunBrightnessSwitch(),
      const _DimSection(),
      const SystemStatusBarSwitch(), // Control Center: hide the system bar.
    ]);
  }
}

/// Display › Theme: one card per [ThemePack] showing both its looks side
/// by side, day | night, each in that palette and scene (the one showing
/// now lit by the sun as it is now, and its label bold). Tap to choose.
class _ThemePicker extends StatelessWidget {
  const _ThemePicker();

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final dash = context.dash;
    final s = dash.settings;
    return ListenableBuilder(
      listenable: dash.sky,
      builder: (context, _) {
        final light = sceneLightFor(dash.sky.sky, dash.sky.moon);
        final night = p.isNight;
        final themes = s.themes.all;
        // A grid: two across beside the stage, three in the wide pane, as
        // many rows as there are themes.
        return LayoutBuilder(builder: (context, box) {
          const gap = 16.0;
          final cols = (box.maxWidth / 340).floor().clamp(2, 4);
          final w = (box.maxWidth - gap * (cols - 1)) / cols;
          return Wrap(spacing: gap, runSpacing: gap, children: [
            for (final pack in themes)
              SizedBox(
                width: w,
                child: Semantics(
                  label: '${pack.name} theme',
                  selected: s.themePack == pack,
                  button: true,
                  child: GestureDetector(
                    key: Key('settings.themePack.${pack.id}'),
                    behavior: HitTestBehavior.opaque,
                    onTap: () => s.themePack = pack,
                    child: Container(
                      padding: const EdgeInsets.all(3),
                      decoration: BoxDecoration(
                        borderRadius:
                            BorderRadius.circular(CartMetrics.tileRadius),
                        border: Border.all(
                            color: s.themePack == pack
                                ? p.accent
                                : Colors.transparent,
                            width: 3),
                      ),
                      child: ClipRRect(
                        borderRadius:
                            BorderRadius.circular(CartMetrics.tileRadius - 5),
                        child: CartTheme(
                          palette: pack.palette(night: night),
                          pack: pack,
                          child: _Swatch(
                              pack: pack,
                              night: night,
                              light: light,
                              cartColor: s.cartColor),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ]);
        });
      },
    );
  }
}

/// One theme's preview card: its day and night scenes side by side, then
/// its name and colours in the look showing now.
class _Swatch extends StatelessWidget {
  const _Swatch(
      {required this.pack,
      required this.night,
      required this.light,
      required this.cartColor});
  final ThemePack pack;

  /// Which look is showing now.
  final bool night;

  /// The sun as it is now (null without sun data).
  final SceneLight? light;
  final Color cartColor;

  /// The night half's sky when it is not night now: a waxing gibbous moon
  /// over the sea, high in the south-east above the stage, so the preview
  /// shows what night looks like.
  static const _nightLight = SceneLight(
      sunElevationDeg: -24,
      sunAzimuthDeg: 250,
      moonPhase: .38,
      moonIllumination: .85,
      moonAltitudeDeg: 34,
      moonAzimuthDeg: 118);

  Widget _half(BuildContext context, {required bool dark}) {
    final palette = pack.palette(night: dark);
    final now = dark == night;
    // The real sky only where it matches the half (night with the lights
    // on at noon is still a night palette, but not a night sky).
    final real = light;
    final lit = dark
        ? (real != null && real.sunElevationDeg < -6 ? real : _nightLight)
        : (real != null && real.sunElevationDeg > 0
            ? real
            : SceneLight.fallback(night: false));
    final t = context.type;
    return CartTheme(
      palette: palette,
      pack: pack,
      child: Stack(children: [
        Positioned.fill(child: ThemePreview(light: lit, cartColor: cartColor)),
        Positioned(
          right: 8,
          bottom: 6,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
            decoration: BoxDecoration(
                color: palette.background.withValues(alpha: .82),
                borderRadius: BorderRadius.circular(8)),
            child: Text(dark ? 'Night' : 'Day',
                key: Key('settings.themePack.${pack.id}.'
                    '${dark ? 'night' : 'day'}'),
                style: t.caption.copyWith(
                    fontSize: 13,
                    color: now ? palette.text : palette.textDim,
                    fontWeight: now ? FontWeight.w800 : FontWeight.w600)),
          ),
        ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    Widget chip(Color c) => Container(
        width: 14,
        height: 14,
        margin: const EdgeInsets.only(left: 6),
        decoration: BoxDecoration(
            color: c,
            shape: BoxShape.circle,
            border: Border.all(color: p.line)));
    return ColoredBox(
      color: p.surface,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SizedBox(
          height: 118,
          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Expanded(child: _half(context, dark: false)),
            const SizedBox(width: 2),
            Expanded(child: _half(context, dark: true)),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 12, 12),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(
                child: Text(pack.name,
                    style: t.body
                        .copyWith(fontWeight: FontWeight.w700, color: p.text)),
              ),
              chip(p.background),
              chip(p.accent),
              chip(p.charge),
            ]),
            Text(pack.blurb,
                maxLines: 2, style: t.caption.copyWith(color: p.textDim)),
          ]),
        ),
      ]),
    );
  }
}

/// Display › Driver info side: the screen in miniature, the info (an arch
/// on the stage) on the chosen side, the pane beside it and the rail at the
/// far right, as the shell lays them out.
class InfoSidePreview extends StatelessWidget {
  const InfoSidePreview({super.key, required this.side});
  final InfoSide side;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    Widget box(Widget? child, {required int flex, Color? color}) => Expanded(
          flex: flex,
          child: Container(
            margin: const EdgeInsets.all(2),
            decoration: BoxDecoration(
                color: color ?? p.surfaceHigh,
                borderRadius: BorderRadius.circular(4)),
            child: child,
          ),
        );
    final info = box(
        flex: 544,
        color: p.surface,
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 6, 14, 4),
          child: StageArch(color: p.accent, radius: 8, stroke: 2),
        ));
    final pane = box(null, flex: 640);
    final rail = box(null, flex: 96, color: p.line);
    return Semantics(
      label: 'Driver info on the ${side.label.toLowerCase()}',
      excludeSemantics: true,
      child: Container(
        key: const Key('settings.infoSide.preview'),
        width: 136,
        height: 56,
        padding: const EdgeInsets.all(2),
        decoration: BoxDecoration(
            color: p.background,
            border: Border.all(color: p.line, width: 1.5),
            borderRadius: BorderRadius.circular(8)),
        child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: switch (side) {
              InfoSide.left => [info, pane, rail],
              InfoSide.right => [pane, info, rail],
            }),
      ),
    );
  }
}

/// Display › Full brightness by day (BrightnessDimmer); only where the head
/// unit's backlight can be set.
class _SunBrightnessSwitch extends StatelessWidget {
  const _SunBrightnessSwitch();

  @override
  Widget build(BuildContext context) {
    if (ControlCenterScope.maybeOf(context)?.brightness == null) {
      return const SizedBox.shrink();
    }
    final s = context.dash.settings;
    return Padding(
      padding: const EdgeInsets.only(bottom: 22),
      child: CartTile(
        padding: const EdgeInsets.fromLTRB(20, 16, 12, 16),
        onTap: () => s.brightnessBySun = !s.brightnessBySun,
        child: _SwitchRow(
          label: 'Full brightness by day',
          sub: 'Full brightness from dawn to dusk (the sun at your GPS '
              'position); after dark, the level you set with the slider. '
              'Dim in the Control Center overrides it until you turn Dim off '
              'or the light changes',
          toggle: Switch(
            key: const Key('settings.brightnessBySun'),
            value: s.brightnessBySun,
            onChanged: (v) => s.brightnessBySun = v,
          ),
        ),
      ),
    );
  }
}

/// Display › Dim when idle (burn-in protection; see DimLayer).
class _DimSection extends StatelessWidget {
  const _DimSection();

  @override
  Widget build(BuildContext context) {
    final s = context.dash.settings;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.only(bottom: 22),
        child: CartTile(
          padding: const EdgeInsets.fromLTRB(20, 16, 12, 16),
          onTap: () => s.dimWhenIdle = !s.dimWhenIdle,
          child: _SwitchRow(
            label: 'Dim when idle',
            sub: 'Parked and untouched, the screen dims to protect it, and '
                'later shows only the charge and time. Never while driving; '
                'a touch wakes it',
            toggle: Switch(
              key: const Key('settings.dim'),
              value: s.dimWhenIdle,
              onChanged: (v) => s.dimWhenIdle = v,
            ),
          ),
        ),
      ),
      if (s.dimWhenIdle) ...[
        _Row(
          label: 'Dim after',
          child: SegmentedButton<int>(
            key: const Key('settings.dimDelay'),
            showSelectedIcon: false,
            segments: [
              for (final m in kDimDelays)
                ButtonSegment(value: m, label: Text('$m min')),
            ],
            selected: {s.dimDelayMinutes},
            onSelectionChanged: (v) => s.dimDelayMinutes = v.single,
          ),
        ),
        _Row(
          label: 'Dim level',
          sub: 'How much light is left while dimmed',
          child: SegmentedButton<double>(
            key: const Key('settings.dimLevel'),
            showSelectedIcon: false,
            segments: [
              for (final l in kDimLevels)
                ButtonSegment(value: l, label: Text('${(l * 100).round()}%')),
            ],
            selected: {
              kDimLevels.reduce((a, b) =>
                  (a - s.dimLevel).abs() <= (b - s.dimLevel).abs() ? a : b)
            },
            onSelectionChanged: (v) => s.dimLevel = v.single,
          ),
        ),
      ],
    ]);
  }
}
