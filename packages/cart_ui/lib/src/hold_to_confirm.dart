import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import 'basics.dart';
import 'tokens.dart';

/// A button that must be held for [hold] before letting go confirms it.
///
/// [onHoldStart] fires when the finger goes down, [onConfirmed] when it lifts
/// after the fill completed (with the hold time on the frame clock, for
/// display only: a command gate must time the hold itself, from
/// [onHoldStart]), and [onHoldCancel] when it lifts early or the gesture is
/// cancelled. When [disabledReason] is set the button is greyed and shows
/// the reason; a tap on it then calls [onDisabledTap] (e.g. to open what
/// would unblock it), never [onHoldStart].
class HoldToConfirmButton extends StatefulWidget {
  const HoldToConfirmButton({
    super.key,
    required this.label,
    required this.icon,
    required this.onConfirmed,
    this.onHoldStart,
    this.onHoldCancel,
    this.hold = const Duration(milliseconds: 1500),
    this.disabledReason,
    this.onDisabledTap,
    this.tone = ChipTone.accent,
  });

  final String label;
  final IconData icon;
  final void Function(Duration heldFor) onConfirmed;
  final VoidCallback? onHoldStart;
  final VoidCallback? onHoldCancel;
  final Duration hold;
  final String? disabledReason;
  final VoidCallback? onDisabledTap;
  final ChipTone tone;

  @override
  State<HoldToConfirmButton> createState() => _HoldToConfirmButtonState();
}

class _HoldToConfirmButtonState extends State<HoldToConfirmButton>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  Duration _held = Duration.zero;
  bool _down = false;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_tick);
  }

  double get _progress => widget.hold.inMicroseconds == 0
      ? 1
      : (_held.inMicroseconds / widget.hold.inMicroseconds).clamp(0.0, 1.0);

  void _tick(Duration elapsed) => setState(() => _held = elapsed);

  void _start() {
    if (widget.disabledReason != null) return;
    setState(() {
      _down = true;
      _held = Duration.zero;
    });
    _ticker.start();
    widget.onHoldStart?.call();
  }

  void _end({required bool cancelled}) {
    if (!_down) return;
    _ticker.stop();
    final held = _held;
    setState(() {
      _down = false;
      _held = Duration.zero;
    });
    if (!cancelled && held >= widget.hold) {
      widget.onConfirmed(held);
    } else {
      widget.onHoldCancel?.call();
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final disabled = widget.disabledReason != null;
    final c = disabled ? p.textFaint : toneColor(p, widget.tone);
    final ready = _down && _progress >= 1;
    final sub = disabled
        ? widget.disabledReason!
        : ready
            ? 'Release to confirm'
            : _down
                ? 'Keep holding…'
                : 'Hold to confirm';
    return Semantics(
      button: true,
      enabled: !disabled,
      label: '${widget.label}: hold to confirm',
      child: GestureDetector(
        onTapDown: (_) => _start(),
        onTapUp: (_) => _end(cancelled: false),
        onTapCancel: () => _end(cancelled: true),
        onTap: disabled ? widget.onDisabledTap : null,
        child: Container(
          height: 64,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: _down ? p.surfaceHigh : p.surface,
            borderRadius: BorderRadius.circular(CartMetrics.tileRadius),
          ),
          child: Stack(children: [
            Positioned.fill(
              child: FractionallySizedBox(
                alignment: Alignment.centerLeft,
                widthFactor: _progress,
                child: ColoredBox(color: c.withValues(alpha: .26)),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Row(children: [
                Icon(widget.icon, size: 28, color: c),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(widget.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: context.type.label.copyWith(
                              color: disabled ? p.textFaint : p.text,
                              fontSize: 21,
                              height: 1.15,
                              fontWeight: FontWeight.w700)),
                      Text(sub,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: context.type.caption.copyWith(
                              color: disabled
                                  ? p.textFaint
                                  : (ready ? c : p.textDim),
                              fontSize: 16)),
                    ],
                  ),
                ),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}
