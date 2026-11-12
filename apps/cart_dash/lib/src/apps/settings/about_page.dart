// Settings › About.
part of '../settings_app.dart';

class _AboutSection extends StatelessWidget {
  const _AboutSection();

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final dash = context.dash;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Cart Dash 0.1.0',
          style: t.body.copyWith(fontWeight: FontWeight.w600)),
      Text(
          'Data: controller ${_sourceWord(dash.backend.config.excar)}, '
          'charger ${_sourceWord(dash.backend.config.charger)}',
          key: const Key('about.sources'),
          style: t.small),
      Text('Cart: ${dash.profile.name}', style: t.small),
      if (dash.headUnit case final unit?) ...[
        Text('Head unit: ${unit.displayName}', style: t.small),
        if (unit.identityLine case final line?) Text(line, style: t.small),
      ],
      const SizedBox(height: 14),
      Text(
          'Read-only: the dash never writes to the motor controller. Charger '
          'commands are Start and Stop only, each confirmed by a hold on the '
          'Charging page: with the live charger they are sent and checked, '
          'with the simulator they are only logged.',
          style: t.small),
      const SizedBox(height: 10),
      Text(
          'Art: cart-gfx renders (ComfyUI), stand-ins. Font: Montserrat, SIL '
          'Open Font License 1.1. Icons: Material Symbols.',
          style: t.small),
      const SizedBox(height: 10),
      Text(
          'Not affiliated with or endorsed by the makers of the cart, its '
          'controller or its charger.',
          style: t.small),
    ]);
  }
}
