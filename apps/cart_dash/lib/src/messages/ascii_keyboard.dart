import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

/// The text the composer holds: printable ASCII only, at most [maxBytes]
/// (one byte a character), which is the mesh's whole alphabet (relay spec
/// §5). The keyboard below can type nothing else; [set] (a quick reply, a
/// draft) drops anything outside it.
class AsciiEditor extends ValueNotifier<String> {
  AsciiEditor({String text = '', this.maxBytes = 120}) : super('') {
    set(text);
  }

  final int maxBytes;

  bool get full => value.length >= maxBytes;
  bool get isEmpty => value.trim().isEmpty;

  static bool printable(int c) => c >= 0x20 && c <= 0x7E;

  /// Replaces the text (keeps printable ASCII, cut at [maxBytes]).
  void set(String text) {
    final kept = String.fromCharCodes(text.codeUnits.where(printable));
    value = kept.length > maxBytes ? kept.substring(0, maxBytes) : kept;
  }

  void insert(String s) => set(value + s);

  void backspace() {
    if (value.isNotEmpty) value = value.substring(0, value.length - 1);
  }

  void clear() => value = '';
}

enum _Layer { letters, numbers, symbols }

enum _Shift { off, once, caps }

/// Cart Dash's own keyboard (messages spec §2.3, owner decision 3): big
/// keys (64 px rows, at least 64 px targets at the thread column's width),
/// three layers (`abc`, `123`, `#+=`) that between them reach every
/// printable ASCII character, shift (tap) and caps (double tap). No
/// autocorrect, no emoji, no smart quotes: nothing it types can turn into
/// dots on the far end. Works parked or moving (owner decision 1).
class AsciiKeyboard extends StatefulWidget {
  const AsciiKeyboard({
    super.key,
    required this.editor,
    this.onSend,
    this.onHide,
    this.sendLabel = 'Send',
  });

  final AsciiEditor editor;

  /// Null: the send key is disabled (offline, or nothing to send).
  final VoidCallback? onSend;
  final VoidCallback? onHide;
  final String sendLabel;

  static const double rowHeight = 64;
  static const double gap = 8;
  static const double height = 4 * rowHeight + 5 * gap;

  @override
  State<AsciiKeyboard> createState() => _AsciiKeyboardState();
}

class _AsciiKeyboardState extends State<AsciiKeyboard> {
  _Layer _layer = _Layer.letters;
  _Shift _shift = _Shift.once;
  DateTime? _lastShift;

  AsciiEditor get _e => widget.editor;

  @override
  void initState() {
    super.initState();
    if (_e.value.isNotEmpty) _shift = _Shift.off;
    _e.addListener(_changed);
  }

  @override
  void didUpdateWidget(AsciiKeyboard old) {
    super.didUpdateWidget(old);
    if (!identical(old.editor, _e)) {
      old.editor.removeListener(_changed);
      _e.addListener(_changed);
    }
  }

  @override
  void dispose() {
    _e.removeListener(_changed);
    super.dispose();
  }

  void _changed() => setState(() {});

  void _type(String c) {
    if (_e.full) return;
    final up = _layer == _Layer.letters && _shift != _Shift.off;
    _e.insert(up ? c.toUpperCase() : c);
    if (_shift == _Shift.once) setState(() => _shift = _Shift.off);
  }

  void _shiftTap() {
    final now = DateTime.now();
    final last = _lastShift;
    _lastShift = now;
    setState(() {
      if (last != null &&
          now.difference(last) < const Duration(milliseconds: 400)) {
        _shift = _Shift.caps;
      } else {
        _shift = _shift == _Shift.off ? _Shift.once : _Shift.off;
      }
    });
  }

  Widget _char(String c, {double flex = 1}) {
    final up = _layer == _Layer.letters && _shift != _Shift.off;
    final shown = up ? c.toUpperCase() : c;
    return _Key(
        key: Key('kb.$c'),
        flex: flex,
        label: shown,
        enabled: !_e.full,
        onTap: () => _type(c));
  }

  Widget _spacer(double flex) =>
      Expanded(flex: (flex * 10).round(), child: const SizedBox());

  List<Widget> _row3Tail(List<String> chars, {required String other}) => [
        _Key(
            key: const Key('kb.layer2'),
            flex: 1.5,
            label: other,
            onTap: () => setState(() => _layer =
                _layer == _Layer.numbers ? _Layer.symbols : _Layer.numbers)),
        for (final c in chars) _char(c, flex: 1.4),
        _Key(
            key: const Key('kb.back'),
            flex: 1.5,
            icon: Icons.backspace_outlined,
            semantic: 'Delete',
            onTap: _e.backspace),
      ];

  @override
  Widget build(BuildContext context) {
    final rows = switch (_layer) {
      _Layer.letters => [
          [for (final c in 'qwertyuiop'.split('')) _char(c)],
          [
            _spacer(.5),
            for (final c in 'asdfghjkl'.split('')) _char(c),
            _spacer(.5)
          ],
          [
            _Key(
                key: const Key('kb.shift'),
                flex: 1.5,
                icon: _shift == _Shift.caps
                    ? Icons.keyboard_capslock_rounded
                    : Icons.arrow_upward_rounded,
                semantic: 'Shift',
                lit: _shift != _Shift.off,
                onTap: _shiftTap),
            for (final c in 'zxcvbnm'.split('')) _char(c),
            _Key(
                key: const Key('kb.back'),
                flex: 1.5,
                icon: Icons.backspace_outlined,
                semantic: 'Delete',
                onTap: _e.backspace),
          ],
        ],
      _Layer.numbers => [
          [for (final c in '1234567890'.split('')) _char(c)],
          [for (final c in r'-/:;()$&@"'.split('')) _char(c)],
          _row3Tail(['.', ',', '?', '!', "'"], other: '#+='),
        ],
      _Layer.symbols => [
          [for (final c in '[]{}#%^*+='.split('')) _char(c)],
          [
            _spacer(1.5),
            for (final c in r'_\|~<>`'.split('')) _char(c),
            _spacer(1.5)
          ],
          _row3Tail(['.', ',', '?', '!', "'"], other: '123'),
        ],
    };
    final bottom = [
      _Key(
          key: const Key('kb.layer'),
          flex: 1.5,
          label: _layer == _Layer.letters ? '123' : 'abc',
          onTap: () => setState(() => _layer =
              _layer == _Layer.letters ? _Layer.numbers : _Layer.letters)),
      _char(','),
      _Key(
          key: const Key('kb.space'),
          flex: 4,
          label: 'space',
          enabled: !_e.full,
          onTap: () => _type(' ')),
      _char('.'),
      _Key(
          key: const Key('kb.hide'),
          flex: 1,
          icon: Icons.keyboard_hide_outlined,
          semantic: 'Hide keyboard',
          onTap: widget.onHide),
      _Key(
          key: const Key('kb.send'),
          flex: 1.5,
          label: widget.sendLabel,
          accent: true,
          onTap: widget.onSend),
    ];
    return SizedBox(
      height: AsciiKeyboard.height,
      child: Padding(
        padding: const EdgeInsets.all(AsciiKeyboard.gap / 2),
        child: Column(children: [
          for (final r in [...rows, bottom]) Expanded(child: Row(children: r)),
        ]),
      ),
    );
  }
}

class _Key extends StatelessWidget {
  const _Key({
    super.key,
    this.flex = 1,
    this.label,
    this.icon,
    this.semantic,
    this.onTap,
    this.enabled = true,
    this.lit = false,
    this.accent = false,
  });

  final double flex;
  final String? label;
  final IconData? icon;
  final String? semantic;
  final VoidCallback? onTap;
  final bool enabled;
  final bool lit;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final live = enabled && onTap != null;
    final fg = !live
        ? p.textFaint
        : accent
            ? Colors.white
            : lit
                ? p.accent
                : p.text;
    final bg = accent && live ? p.accent : p.surface;
    return Expanded(
      flex: (flex * 10).round(),
      child: Padding(
        padding: const EdgeInsets.all(AsciiKeyboard.gap / 2),
        child: Semantics(
          button: true,
          enabled: live,
          label: semantic ?? label,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: live ? onTap : null,
            child: Container(
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: p.line),
              ),
              child: icon != null
                  ? Icon(icon, size: 28, color: fg)
                  : Text(label ?? '',
                      maxLines: 1,
                      style: t.label.copyWith(
                          color: fg,
                          fontSize: (label?.length ?? 0) > 1 ? 20 : 26,
                          fontWeight: FontWeight.w600)),
            ),
          ),
        ),
      ),
    );
  }
}
