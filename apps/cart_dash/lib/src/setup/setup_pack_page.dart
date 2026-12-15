import 'package:cart_setup/cart_setup.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../shell/pane.dart';
import 'setup_editor_actions.dart';

String setupNumber(double n) =>
    n == n.roundToDouble() ? n.toInt().toString() : n.toString();
String setupChemistryName(Chemistry c) => switch (c) {
      Chemistry.agm => 'AGM',
      Chemistry.lithium => 'LiFePO₄',
      Chemistry.gel => 'Gel',
      Chemistry.unknown => 'Unknown',
      Chemistry.flooded => 'Flooded',
    };

class SetupPackPageBody extends StatelessWidget {
  const SetupPackPageBody({super.key, required this.editor});
  final SetupEditor editor;

  Future<void> _customVoltage(BuildContext context) async {
    final voltage = await showDialog<double>(
      context: context,
      builder: (_) => SetupParkedDialog(
        editor: editor,
        builder: () => _VoltageDialog(initial: editor.draft.pack.nominalV),
      ),
    );
    if (!context.mounted || voltage == null) return;
    final draft = editor.draft;
    editor.update(draft.copyWith(pack: draft.pack.copyWith(nominalV: voltage)));
  }

  @override
  Widget build(BuildContext context) {
    final draft = editor.draft;
    final pack = draft.pack;
    void update(PackSetup value) => editor.update(draft.copyWith(pack: value));
    const standardVolts = [36.0, 48.0, 72.0];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SectionLabel('Chemistry'),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final chemistry in Chemistry.values)
              ChoiceChip(
                key: Key('setup.chemistry.${chemistry.name}'),
                label: Text(setupChemistryName(chemistry)),
                selected: pack.chemistry == chemistry,
                onSelected: (_) => update(pack.copyWith(chemistry: chemistry)),
              ),
          ],
        ),
        const SizedBox(height: 16),
        const SectionLabel('Nominal voltage'),
        Wrap(
          spacing: 8,
          children: [
            for (final volts in standardVolts)
              ChoiceChip(
                label: Text('${volts.toInt()} V'),
                selected: pack.nominalV == volts,
                onSelected: (_) => update(pack.copyWith(nominalV: volts)),
              ),
            ChoiceChip(
              key: const Key('setup.voltage.custom'),
              label: Text(
                standardVolts.contains(pack.nominalV)
                    ? 'Custom'
                    : '${setupNumber(pack.nominalV)} V · Custom',
              ),
              selected: !standardVolts.contains(pack.nominalV),
              onSelected: (_) => _customVoltage(context),
            ),
          ],
        ),
        const SizedBox(height: 16),
        _Stepper(
          label: 'Rated capacity',
          unit: 'Ah',
          value: pack.ratedAh,
          min: 1,
          max: 2000,
          step: 5,
          onChanged: (v) => update(pack.copyWith(ratedAh: v)),
        ),
        const SizedBox(height: 16),
        SectionLabel('Usable share · ${(100 * pack.usableFraction).round()}%'),
        Slider(
          key: const Key('setup.usable'),
          min: .05,
          max: 1,
          divisions: 95,
          value: pack.usableFraction,
          onChanged: (v) =>
              update(pack.copyWith(usableFraction: (100 * v).round() / 100)),
        ),
        _Stepper(
          label: 'Default consumption',
          unit: 'Wh/mi',
          value: pack.defaultWhPerMile,
          min: 10,
          max: 2000,
          step: 5,
          onChanged: (v) => update(pack.copyWith(defaultWhPerMile: v)),
        ),
      ],
    );
  }
}

class _Stepper extends StatelessWidget {
  const _Stepper({
    required this.label,
    required this.unit,
    required this.value,
    required this.min,
    required this.max,
    required this.step,
    required this.onChanged,
  });
  final String label, unit;
  final double value, min, max, step;
  final ValueChanged<double> onChanged;
  @override
  Widget build(BuildContext context) => Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        children: [
          Text(label, style: context.type.body),
          IconButton(
            tooltip: 'Decrease $label',
            onPressed: value <= min
                ? null
                : () => onChanged((value - step).clamp(min, max)),
            icon: const Icon(Icons.remove),
          ),
          Text('${setupNumber(value)} $unit', style: context.type.body),
          IconButton(
            tooltip: 'Increase $label',
            onPressed: value >= max
                ? null
                : () => onChanged((value + step).clamp(min, max)),
            icon: const Icon(Icons.add),
          ),
        ],
      );
}

class _VoltageDialog extends StatefulWidget {
  const _VoltageDialog({required this.initial});
  final double initial;
  @override
  State<_VoltageDialog> createState() => _VoltageDialogState();
}

class _VoltageDialogState extends State<_VoltageDialog> {
  late final _text = TextEditingController(text: setupNumber(widget.initial));
  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final v = double.tryParse(_text.text.trim());
    final valid = v != null && v.isFinite && v >= 6 && v <= 150;
    return AlertDialog(
      title: const Text('Custom voltage'),
      content: TextField(
        controller: _text,
        autofocus: true,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        decoration: InputDecoration(
          labelText: 'Nominal voltage (V)',
          errorText: valid ? null : 'Enter 6 to 150 V',
        ),
        onChanged: (_) => setState(() {}),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: valid ? () => Navigator.pop(context, v) : null,
          child: const Text('Use voltage'),
        ),
      ],
    );
  }
}
