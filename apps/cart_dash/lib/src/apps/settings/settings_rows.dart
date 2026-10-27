// Settings rows and page frame shared by every page.
part of '../settings_app.dart';

class _Entry extends StatelessWidget {
  const _Entry(this.page, this.icon, this.label,
      {this.value, this.valueColor, this.onOpen});
  final String page;

  /// Instead of opening the Settings page [page] (an app of its own).
  final VoidCallback? onOpen;
  final IconData icon;
  final String label;
  final String? value;
  final Color? valueColor;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: CartTile(
        key: Key('settings.page.$page'),
        semanticLabel: label,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        onTap: onOpen ?? () => context.dashRead.openSettings(page),
        child: SizedBox(
          height: 68,
          child: Row(children: [
            Icon(icon, size: 28, color: p.text),
            const SizedBox(width: 16),
            Expanded(
              child: Text(label,
                  style: t.body.copyWith(fontWeight: FontWeight.w600)),
            ),
            if (value != null)
              Text(value!,
                  key: Key('settings.page.$page.value'),
                  style: t.small.copyWith(
                      color: valueColor ?? p.textDim,
                      fontWeight: valueColor == null
                          ? FontWeight.w500
                          : FontWeight.w700)),
            const SizedBox(width: 6),
            Icon(Icons.chevron_right_rounded, size: 30, color: p.textFaint),
          ]),
        ),
      ),
    );
  }
}

class _Page extends StatelessWidget {
  const _Page({required this.title, required this.onBack, required this.child});
  final String title;
  final VoidCallback onBack;
  final Widget child;

  @override
  Widget build(BuildContext context) =>
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        PaneHeader(title: title, back: true, onBack: onBack),
        const SizedBox(height: 8),
        Expanded(child: ListView(children: [child])),
      ]);
}

/// A setting: label (and note) above, its control below, full width.
class _Row extends StatelessWidget {
  const _Row({required this.label, this.sub, required this.child});
  final String label;
  final String? sub;
  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 22),
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(label,
              style: context.type.body.copyWith(fontWeight: FontWeight.w600)),
          if (sub != null) Text(sub!, style: context.type.caption),
          const SizedBox(height: 10),
          child,
        ]),
      );
}

/// A setting with a switch on the right.
class _SwitchRow extends StatelessWidget {
  const _SwitchRow({required this.label, this.sub, required this.toggle});
  final String label;
  final String? sub;
  final Widget toggle;

  @override
  Widget build(BuildContext context) => Padding(
        padding: EdgeInsets.zero,
        child: Row(children: [
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(label,
                  style:
                      context.type.body.copyWith(fontWeight: FontWeight.w600)),
              if (sub != null) Text(sub!, style: context.type.caption),
            ]),
          ),
          const SizedBox(width: 12),
          toggle,
        ]),
      );
}
