import 'package:flutter/material.dart';

import 'tokens.dart';

/// A rounded panel one step lighter than the background.
class CartPanel extends StatelessWidget {
  const CartPanel({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(20),
    this.color,
    this.borderColor,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color? color;
  final Color? borderColor;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: color ?? p.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: borderColor ?? p.line.withValues(alpha: .6)),
      ),
      child: child,
    );
  }
}

/// A value with its unit, tabular figures. [stale] greys it out (last
/// known value kept on screen); a null [value] shows an em dash.
class ValueText extends StatelessWidget {
  const ValueText(
    this.value, {
    super.key,
    this.unit,
    this.style,
    this.unitStyle,
    this.stale = false,
    this.color,
  });

  final String? value;
  final String? unit;
  final TextStyle? style;
  final TextStyle? unitStyle;
  final bool stale;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final base = style ?? context.type.numberM;
    final c = stale ? p.textFaint : (color ?? base.color);
    final u = (unitStyle ?? context.type.label)
        .copyWith(color: stale ? p.textFaint : null);
    return Text.rich(
      TextSpan(children: [
        TextSpan(text: value ?? '—', style: base.copyWith(color: c)),
        if (unit != null && value != null) ...[
          const TextSpan(text: ' '),
          TextSpan(text: unit, style: u),
        ],
      ]),
      maxLines: 1,
      softWrap: false,
    );
  }
}

/// A tile with a label and at most a few numbers (Drive: <= 3).
class StatTile extends StatelessWidget {
  const StatTile({
    super.key,
    required this.label,
    required this.value,
    this.unit,
    this.stale = false,
    this.icon,
    this.valueColor,
    this.footer,
  });

  final String label;
  final String? value;
  final String? unit;
  final bool stale;
  final IconData? icon;
  final Color? valueColor;
  final Widget? footer;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return CartPanel(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(children: [
            if (icon != null) ...[
              Icon(icon, size: 24, color: p.textDim),
              const SizedBox(width: 8),
            ],
            Flexible(
              child: Text(label,
                  style: context.type.label, overflow: TextOverflow.ellipsis),
            ),
          ]),
          const SizedBox(height: 6),
          ValueText(value,
              unit: unit,
              stale: stale,
              color: valueColor,
              style: context.type.numberL),
          if (footer != null) ...[const SizedBox(height: 6), footer!],
        ],
      ),
    );
  }
}

enum ChipTone { neutral, accent, charge, warn, fault }

Color toneColor(CartPalette p, ChipTone t) => switch (t) {
      ChipTone.neutral => p.textDim,
      ChipTone.accent => p.accent,
      ChipTone.charge => p.charge,
      ChipTone.warn => p.warn,
      ChipTone.fault => p.fault,
    };

/// A pill with an optional icon. [large] is the Drive-screen size (24 px
/// text); [dense] keeps the 24 px text but trims the padding so the chip
/// fits the 40 px status strip.
class StatusChip extends StatelessWidget {
  const StatusChip({
    super.key,
    required this.label,
    this.icon,
    this.tone = ChipTone.neutral,
    this.large = false,
    this.dense = false,
    this.filled = false,
  });

  final String label;
  final IconData? icon;
  final ChipTone tone;
  final bool large;
  final bool dense;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final c = toneColor(p, tone);
    final fg = filled ? CartPalette.stage : c;
    final big = large || dense;
    final style = (big ? context.type.label : context.type.caption).copyWith(
        color: fg, fontWeight: FontWeight.w600, height: dense ? 1.1 : null);
    return Container(
      padding: EdgeInsets.symmetric(
          horizontal: dense ? 12 : (large ? 18 : 12),
          vertical: dense ? 2 : (large ? 10 : 5)),
      decoration: BoxDecoration(
        color: filled ? c : c.withValues(alpha: .14),
        borderRadius: BorderRadius.circular(100),
        border: Border.all(color: c.withValues(alpha: filled ? 1 : .45)),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (icon != null) ...[
          Icon(icon, size: dense ? 24 : (large ? 26 : 18), color: fg),
          SizedBox(width: big ? 8 : 6),
        ],
        Text(label, style: style),
      ]),
    );
  }
}

/// The active-limit chip ("Speed cap 25", "Power limited", "Battery sag",
/// "Thermal"), like a car's "power reduced". Hidden when [reason] is null.
class LimitChip extends StatelessWidget {
  const LimitChip(
      {super.key,
      required this.reason,
      this.stale = false,
      this.dense = false});
  final String? reason;
  final bool stale;

  /// Status-strip size (24 px text, slim padding).
  final bool dense;

  static IconData iconFor(String reason) {
    final r = reason.toLowerCase();
    if (r.startsWith('speed')) return Icons.speed_rounded;
    if (r.startsWith('battery')) return Icons.battery_alert_rounded;
    if (r.startsWith('thermal')) return Icons.device_thermostat_rounded;
    return Icons.bolt_rounded;
  }

  @override
  Widget build(BuildContext context) {
    final r = reason;
    if (r == null) return const SizedBox.shrink();
    return Opacity(
      opacity: stale ? .45 : 1,
      child: StatusChip(
          label: r,
          icon: iconFor(r),
          tone: ChipTone.warn,
          large: !dense,
          dense: dense),
    );
  }
}

/// SIM / REPLAY / LIVE badge.
class SourceBadge extends StatelessWidget {
  const SourceBadge({super.key, required this.label, this.live = false});
  final String label;
  final bool live;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final c = live ? p.charge : p.warn;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 1),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: c, width: 1.5),
      ),
      // 24 px: the strip is on screen while driving (spec 7.1).
      child: Text(label,
          style: context.type.label.copyWith(
              color: c,
              fontWeight: FontWeight.w700,
              letterSpacing: 1.2,
              height: 1.1)),
    );
  }
}

/// One dock entry.
class DockButton extends StatelessWidget {
  const DockButton({
    super.key,
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
    this.badge,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  /// Small coloured dot (e.g. faults active).
  final Color? badge;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final c = selected ? p.accent : p.textDim;
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 18),
          decoration: BoxDecoration(
            color: selected ? p.accent.withValues(alpha: .12) : null,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Stack(clipBehavior: Clip.none, children: [
              Icon(icon, size: 30, color: c),
              if (badge != null)
                Positioned(
                  right: -3,
                  top: -2,
                  child: Container(
                    width: 11,
                    height: 11,
                    decoration: BoxDecoration(
                        color: badge,
                        shape: BoxShape.circle,
                        border: Border.all(color: p.surface, width: 2)),
                  ),
                ),
            ]),
            const SizedBox(width: 10),
            Text(label,
                style: context.type.label.copyWith(
                    color: c,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500)),
          ]),
        ),
      ),
    );
  }
}
