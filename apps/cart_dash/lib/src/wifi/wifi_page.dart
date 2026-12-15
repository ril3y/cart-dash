import 'dart:async';

import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../shell/pane.dart';
import 'wifi_source.dart';

/// Settings › Wi-Fi: Cart Dash's own Wi-Fi pane. On/off, the connected
/// network, nearby networks (strongest first, rescanned while open), tap to
/// join (password for a new secured network), forget a saved one.
class WifiPage extends StatefulWidget {
  const WifiPage({super.key, required this.wifi, required this.onBack});
  final WifiSource wifi;
  final VoidCallback onBack;

  /// Android allows about four scans per two minutes.
  static const rescanEvery = Duration(seconds: 30);

  @override
  State<WifiPage> createState() => _WifiPageState();
}

class _WifiPageState extends State<WifiPage> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    unawaited(widget.wifi.scan());
    _timer = Timer.periodic(
        WifiPage.rescanEvery, (_) => unawaited(widget.wifi.scan()));
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _join(WifiNetwork n) async {
    final w = widget.wifi;
    if (!n.joinable) return;
    if (!n.secured || n.saved) {
      await w.connect(n.ssid, security: n.security);
      return;
    }
    final pw = await showDialog<String>(
        context: context, builder: (_) => _PasswordDialog(n.ssid));
    if (pw == null) return;
    await w.connect(n.ssid, password: pw, security: n.security);
  }

  Future<void> _forget(WifiNetwork n) => widget.wifi.forget(n.ssid);

  @override
  Widget build(BuildContext context) {
    final w = widget.wifi;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      PaneHeader(title: 'Wi-Fi', back: true, onBack: widget.onBack),
      Expanded(
        child: ValueListenableBuilder<WifiState>(
          valueListenable: w.state,
          builder: (context, s, _) => ValueListenableBuilder<List<WifiNetwork>>(
            valueListenable: w.networks,
            builder: (context, nets, _) => _body(context, s, nets),
          ),
        ),
      ),
    ]);
  }

  Widget _body(BuildContext context, WifiState s, List<WifiNetwork> nets) {
    final p = context.palette;
    final t = context.type;
    final security = widget.wifi.securityFor(s);
    final others = [
      for (final n in nets)
        if (n.ssid != s.ssid) n
    ];
    return ListView(children: [
      Row(children: [
        Expanded(
            child: Text('Wi-Fi',
                style: t.body
                    .copyWith(color: p.text, fontWeight: FontWeight.w700))),
        Switch(
          key: const Key('wifi.enabled'),
          value: s.enabled,
          onChanged: s.available ? (v) => widget.wifi.setEnabled(v) : null,
        ),
      ]),
      if (s.error != null)
        Padding(
          padding: const EdgeInsets.only(top: 4, bottom: 4),
          child: Text(s.error!,
              key: const Key('wifi.error'),
              style: t.small.copyWith(color: p.warn)),
        ),
      if (s.enabled && s.connected) ...[
        const SizedBox(height: 10),
        const SectionLabel('Connected'),
        _NetworkRow(
          key: const Key('wifi.current'),
          ssid: s.ssid!,
          bars: s.rssi == null ? 0 : wifiBars(s.rssi!),
          // The padlock only when the scan says how it is secured.
          secured: security != null && security != WifiSecurity.open,
          detail: [
            if (s.internet != null) s.internet! ? 'Internet' : 'No internet',
            if (s.ip != null) s.ip!,
            if (s.linkMbps != null) '${s.linkMbps} Mbps',
          ].join(' · '),
          onTap: () => showDialog<void>(
              context: context,
              builder: (_) => WifiDetailsDialog(widget.wifi.state, s.ssid!)),
          trailing: TextButton(
            key: const Key('wifi.current.forget'),
            onPressed: () => widget.wifi.forget(s.ssid!),
            child: const Text('Forget'),
          ),
        ),
      ],
      if (s.enabled) ...[
        const SizedBox(height: 10),
        Row(children: [
          const Expanded(child: SectionLabel('Networks')),
          TextButton(
            key: const Key('wifi.scan'),
            onPressed: () => widget.wifi.scan(),
            child: const Text('Scan'),
          ),
        ]),
        if (widget.wifi.scanError case final error?)
          Text(error,
              key: const Key('wifi.scanError'),
              style: t.small.copyWith(color: p.warn)),
        for (final n in others)
          _NetworkRow(
            key: Key('wifi.net.${n.ssid}'),
            ssid: n.ssid,
            bars: n.bars,
            secured: n.secured,
            detail: [
              if (s.connecting == n.ssid)
                'Connecting…'
              else if (n.saved)
                'Saved',
              if (!n.secured) 'Open',
              if (!n.joinable) 'Not supported here',
            ].where((x) => x.isNotEmpty).join(' · '),
            onTap: () => _join(n),
            trailing: n.saved
                ? TextButton(
                    key: Key('wifi.net.${n.ssid}.forget'),
                    onPressed: () => _forget(n),
                    child: const Text('Forget'),
                  )
                : null,
          ),
      ],
    ]);
  }
}

class _NetworkRow extends StatelessWidget {
  const _NetworkRow({
    super.key,
    required this.ssid,
    required this.bars,
    required this.secured,
    this.detail = '',
    this.onTap,
    this.trailing,
  });
  final String ssid;
  final int bars;
  final bool secured;
  final String detail;
  final VoidCallback? onTap;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final icon = switch (bars) {
      >= 4 => Icons.signal_wifi_4_bar_rounded,
      3 => Icons.network_wifi_3_bar_rounded,
      2 => Icons.network_wifi_2_bar_rounded,
      1 => Icons.network_wifi_1_bar_rounded,
      _ => Icons.signal_wifi_0_bar_rounded,
    };
    return InkWell(
      onTap: onTap,
      child: SizedBox(
        height: 64,
        child: Row(children: [
          Icon(icon, size: 26, color: p.text),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(ssid,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.body.copyWith(color: p.text)),
                  if (detail.isNotEmpty) Text(detail, style: t.caption),
                ]),
          ),
          if (secured) Icon(Icons.lock_rounded, size: 18, color: p.textDim),
          if (trailing != null) trailing!,
        ]),
      ),
    );
  }
}

class _PasswordDialog extends StatefulWidget {
  const _PasswordDialog(this.ssid);
  final String ssid;

  @override
  State<_PasswordDialog> createState() => _PasswordDialogState();
}

class _PasswordDialogState extends State<_PasswordDialog> {
  final _c = TextEditingController();
  bool _show = false;

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(widget.ssid),
        content: TextField(
          key: const Key('wifi.password'),
          controller: _c,
          autofocus: true,
          obscureText: !_show,
          decoration: InputDecoration(
            labelText: 'Password',
            suffixIcon: IconButton(
              icon: Icon(_show
                  ? Icons.visibility_off_rounded
                  : Icons.visibility_rounded),
              onPressed: () => setState(() => _show = !_show),
            ),
          ),
          onSubmitted: (v) => Navigator.of(context).pop(v),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Cancel')),
          FilledButton(
              key: const Key('wifi.join'),
              onPressed: () => Navigator.of(context).pop(_c.text),
              child: const Text('Join')),
        ],
      );
}

/// The connected network's details (tap the connected network).
class WifiDetailsDialog extends StatelessWidget {
  const WifiDetailsDialog(this.state, this.ssid, {super.key});

  /// Live: an address change updates the dialog, and a disconnect (or a
  /// switch to another network) clears it rather than leaving an old
  /// address on screen to copy.
  final ValueListenable<WifiState> state;

  /// The network the dialog was opened for.
  final String ssid;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<WifiState>(
      valueListenable: state, builder: (context, s, _) => _build(context, s));

  Widget _build(BuildContext context, WifiState s) {
    final t = Theme.of(context).textTheme;
    final here = s.enabled && s.ssid == ssid;
    final rows = <(String, String?)>[
      ('Network', ssid),
      if (here) ...[
        (
          'IP address',
          s.ip == null
              ? null
              : '${s.ip}${s.prefix == null ? '' : '/${s.prefix}'}'
        ),
        ('Router', s.gateway),
        ('DNS', s.dns.isEmpty ? null : s.dns.join(', ')),
        ('Signal', s.rssi == null ? null : '${s.rssi} dBm'),
        ('Link speed', s.linkMbps == null ? null : '${s.linkMbps} Mbps'),
        ('Band', s.band == null ? null : '${s.band} (${s.frequencyMhz} MHz)'),
        (
          'Internet',
          switch (s.internet) {
            true => 'Yes',
            false => 'No',
            null => null,
          }
        ),
        ('Access point', realMac(s.bssid)),
        ("This unit's MAC", realMac(s.mac)),
      ],
    ];
    return AlertDialog(
      key: const Key('wifi.details'),
      title: const Text('Connection details'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (!here)
              Padding(
                key: const Key('wifi.details.gone'),
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                    s.available
                        ? 'No longer connected to this network.'
                        : 'Connection details unavailable.',
                    style: t.bodyLarge),
              ),
            for (final (label, value) in rows)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                          width: 170, child: Text(label, style: t.bodyMedium)),
                      Expanded(
                        child: SelectableText(value ?? '—', style: t.bodyLarge),
                      ),
                    ]),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Close')),
      ],
    );
  }
}
