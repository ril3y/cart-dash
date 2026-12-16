import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cart_log/cart_log.dart';
import 'package:cart_setup/cart_setup.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../dash_controller.dart';
import '../system/export_dir.dart';
import '../time/wall_clock.dart';
import 'apply_result.dart';

/// A draft belongs to the revision the operator opened. Each distinct
/// request gets one id, including retries after an uncertain result.
class SetupEditor extends ChangeNotifier {
  SetupEditor(this.dash, {Future<Directory> Function()? directory})
      : _directory = directory ?? exportDirectory,
        _base = dash.activeSetup!,
        _revision = dash.setupRevision {
    _draft = _base;
    _checkActiveSetup();
  }

  final DashController dash;
  final Future<Directory> Function() _directory;
  CartSetup _base;
  late CartSetup _draft;
  int _revision;
  bool _explicitAcc = false;
  String? _opId;
  SetupCommitKind? _opKind;
  bool _busy = false, _disposed = false;
  bool _stale = false, _restart = false;
  String? _message;

  CartSetup get draft => _draft;
  bool get dirty =>
      _explicitAcc || classifySetupChange(_base, _draft).isNotEmpty;
  bool get busy => _busy;
  bool get stale => _stale;
  bool get restartRequired => _restart;
  String? get message => _message;
  bool get _parked => !_disposed && !dash.setupMoving;

  void update(CartSetup next, {bool accWiringExplicit = false}) {
    if (!_parked || busy || stale || restartRequired) return;
    _setDraft(next, accWiringExplicit);
    _message = null;
    notifyListeners();
  }

  void _setDraft(CartSetup next, bool explicit) {
    if (classifySetupChange(_draft, next).isNotEmpty ||
        (explicit && !_explicitAcc)) {
      _opId = null;
    }
    _draft = next;
    _explicitAcc |= explicit;
  }

  bool _checkActiveSetup() {
    try {
      final saved = dash.sessionLog.store.committedSetup();
      if (!dash.sourceRestartRequired &&
          (saved == null || saved.rev == dash.setupRevision)) {
        return true;
      }
      _message = 'Restart Cart Dash to load the saved setup before editing.';
    } on Object catch (e) {
      _message =
          'Could not verify the saved setup. Restart Cart Dash before editing. $e';
    }
    _restart = true;
    return false;
  }

  void reload() {
    if (!_parked || busy || restartRequired) return;
    if (_checkActiveSetup()) {
      _reset(dash.activeSetup!, dash.setupRevision);
      _message = 'Loaded the saved setup.';
    }
    notifyListeners();
  }

  void _reset(CartSetup setup, int revision) {
    _base = _draft = setup;
    _revision = revision;
    _opId = null;
    _explicitAcc = false;
    _stale = false;
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action,
      {bool readOnly = false}) async {
    if (!_parked || busy || (!readOnly && (stale || restartRequired))) return;
    _busy = true;
    _message = null;
    notifyListeners();
    try {
      await action();
    } on Object catch (e) {
      _message = e.toString();
    } finally {
      _busy = false;
      if (!_disposed) notifyListeners();
    }
  }

  static final _random = Random.secure();

  String _id() => List.generate(
          4, (_) => _random.nextInt(1 << 32).toRadixString(16).padLeft(8, '0'))
      .join();

  Future<void> exportSetup(BuildContext context) => _run(() async {
        final dir = await _directory();
        if (!_parked || !context.mounted) return;
        final name =
            'cart-setup-${DateTime.now().toUtc().toIso8601String().replaceAll(':', '-')}-${_id().substring(0, 8)}.json';
        final file = File('${dir.path}/$name');
        final saved = dash.sessionLog.store.committedSetup();
        final setup = saved == null ||
                (saved.rev == dash.setupRevision && !dash.sourceRestartRequired)
            ? dash.activeSetup!
            : CartSetup.fromJson(saved.setup);
        final text = const JsonEncoder.withIndent('  ').convert(setup.toJson());
        // A partially written file never appears in the import list.
        final pending = File('${file.path}.partial');
        try {
          await pending.writeAsString('$text\n', flush: true);
          if (!_parked || !context.mounted) return;
          await pending.rename(file.path);
        } finally {
          if (await pending.exists()) await pending.delete();
        }
        _message = 'Exported the saved setup to ${file.path}';
        if (restartRequired) {
          _message = '$_message. Restart Cart Dash before editing.';
        }
      }, readOnly: true);

  Future<void> importSetup(BuildContext context) => _run(() async {
        final dir = await _directory();
        if (!_parked || !context.mounted) return;
        final files = await dir
            .list(followLinks: false)
            .where((f) => f is File && f.path.toLowerCase().endsWith('.json'))
            .cast<File>()
            .toList();
        files.sort((a, b) => a.path.compareTo(b.path));
        if (!_parked || !context.mounted) return;
        if (files.isEmpty) {
          _message = 'Place a setup JSON file in ${dir.path} to import it.';
          return;
        }
        final file = await showDialog<File>(
            context: context,
            builder: (c) => SetupParkedDialog(
                editor: this,
                builder: () => AlertDialog(
                      title: const Text('Import cart setup'),
                      content: SizedBox(
                          width: 560,
                          height: 300,
                          child: ListView(children: [
                            for (final f in files)
                              ListTile(
                                  title: Text(f.uri.pathSegments.last),
                                  onTap: () {
                                    if (_parked) Navigator.pop(c, f);
                                  }),
                          ])),
                      actions: [
                        TextButton(
                            onPressed: () => Navigator.pop(c),
                            child: const Text('Cancel'))
                      ],
                    )));
        if (file == null || !_parked || !context.mounted) return;
        final CartSetup candidate;
        try {
          candidate = CartSetup.fromJson(jsonDecode(await file.readAsString()));
          final issues = validateSetup(candidate);
          if (issues.isNotEmpty) {
            _message = 'Could not import the setup. ${issues.join(', ')}';
            return;
          }
        } on Object catch (e) {
          _message = 'Could not import the setup. $e';
          return;
        }
        if (!_parked || !context.mounted) return;
        await _confirm(context, candidate, replace: false, importing: true);
      });

  Future<void> apply(BuildContext context, {bool replacePack = false}) => _run(
      () => _confirm(context, _draft, replace: replacePack, importing: false));

  Future<void> _confirm(BuildContext context, CartSetup candidate,
      {required bool replace, required bool importing}) async {
    final invalid = dash.setupCompatibility(_base, candidate);
    if (invalid != null) {
      _message = 'Check the setup. $invalid';
      return;
    }
    final kind = replace ? SetupCommitKind.replacePack : SetupCommitKind.edit;
    final yes = await showDialog<bool>(
        context: context,
        builder: (_) => _SetupConfirm(
            editor: this,
            before: _base,
            after: candidate,
            replace: replace,
            importing: importing));
    if (yes != true || !_parked || !context.mounted) return;
    _setDraft(candidate, importing);
    if (_opKind != kind) _opId = null;
    _opKind = kind;
    final op = _opId ??= _id();
    final result = await dash.applyCartSetup(kind, candidate,
        opId: op, baseRev: _revision, accWiringExplicit: _explicitAcc);
    if (_disposed) return;
    final reason = result.reason;
    final detail = reason == null || reason.isEmpty ? '' : ' $reason';
    switch (result.status) {
      case SetupApplyStatus.applied:
        _reset(candidate, result.receipt?.rev ?? dash.setupRevision);
        _message = replace ? 'Pack replacement saved.' : 'Setup applied.';
      case SetupApplyStatus.blocked:
        _message = 'Setup blocked.$detail';
      case SetupApplyStatus.stale:
        _stale = true;
        _message = 'The saved setup changed. Reload the draft before editing.';
      case SetupApplyStatus.failed:
        _message = 'Setup could not be applied.$detail';
      case SetupApplyStatus.restartRequired:
        _restart = true;
        _message = 'Setup saved. Restart Cart Dash to activate it.$detail';
    }
  }
}

class SetupParkedDialog extends StatelessWidget {
  const SetupParkedDialog(
      {super.key, required this.editor, required this.builder});
  final SetupEditor editor;
  final Widget Function() builder;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: editor.dash,
      builder: (context, _) => ListenableBuilder(
          // A source switch can replace both objects while the dialog is open.
          listenable:
              Listenable.merge([editor.dash.bus, editor.dash.sessionLog]),
          builder: (context, _) => editor._parked
              ? builder()
              : AlertDialog(
                  title: const Text('Park to use Cart setup'),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('Close'))
                  ],
                )));
}

class _SetupConfirm extends StatefulWidget {
  const _SetupConfirm(
      {required this.editor,
      required this.before,
      required this.after,
      required this.replace,
      required this.importing});
  final SetupEditor editor;
  final CartSetup before, after;
  final bool replace, importing;
  @override
  State<_SetupConfirm> createState() => _SetupConfirmState();
}

class _SetupConfirmState extends State<_SetupConfirm> {
  bool syncing = false;
  HistoryPullResult? syncResult;
  DateTime? syncTime;

  String get syncStatus {
    if (syncing) return 'Syncing charger history…';
    if (syncTime == null) return 'Not synced';
    final status = switch (syncResult!) {
      HistoryPullResult.synced => 'Sync complete',
      HistoryPullResult.syncedWithGap => 'Sync complete with a gap',
      HistoryPullResult.timedOut => 'Sync timed out',
      HistoryPullResult.failed || HistoryPullResult.retired => 'Sync failed',
    };
    return '$status · ${displayClock.time(syncTime!)}';
  }

  String? get replaceNote {
    if (syncing) return null;
    return switch (syncResult) {
      null => 'Replacing now skips sync.',
      HistoryPullResult.failed ||
      HistoryPullResult.retired =>
        'Sync failed. Replace anyway?',
      HistoryPullResult.timedOut => 'Sync timed out. Replace anyway?',
      HistoryPullResult.syncedWithGap => 'History has a gap. Replace anyway?',
      HistoryPullResult.synced => null,
    };
  }

  bool get openCharge =>
      widget.editor.dash.sessionLog.store
          .openSession(SessionTypes.charge, sim: false) !=
      null;

  Future<void> sync() async {
    if (!widget.editor._parked || syncing) return;
    setState(() => syncing = true);
    HistoryPullResult result;
    try {
      result = await widget.editor.dash.sessionLog.syncChargerHistoryNow();
    } on Object {
      result = HistoryPullResult.failed;
    }
    if (mounted) {
      setState(() {
        syncing = false;
        syncResult = result;
        syncTime = widget.editor.dash.now();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final editor = widget.editor, before = widget.before, after = widget.after;
    final changes = classifySetupChange(before, after);
    final restart = widget.replace ||
        changes.any((c) =>
            c.restartsLinks ||
            c == SetupChange.accWiring ||
            c == SetupChange.packReserve);
    final diff = _diff(before.toJson(), after.toJson());
    return SetupParkedDialog(
        editor: editor,
        builder: () => AlertDialog(
              title: Text(widget.replace
                  ? 'Replace the battery pack?'
                  : widget.importing
                      ? 'Review imported setup'
                      : 'Apply cart setup?'),
              scrollable: true,
              contentTextStyle: widget.replace ? context.type.body : null,
              content: SizedBox(
                  width: 620,
                  child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (final line in diff)
                          Padding(
                              padding: const EdgeInsets.only(bottom: 6),
                              child: Text(line)),
                        if (diff.isEmpty && widget.importing)
                          const Text('This file matches the saved setup.'),
                        if (widget.replace) ...[
                          const Text('A new pack history starts now.'),
                          const Text(
                              'Charges after the physical swap but before you tap Replace stay with the old pack.'),
                          const SizedBox(height: 8),
                          const Text('Saved charge level is discarded.'),
                          if (changes.contains(SetupChange.currentSign)) ...[
                            const Text(
                                'Learned Wh/mi is reset because the current sign changed.'),
                            const Text('Odometer and trips are kept.'),
                          ] else
                            const Text(
                                'Learned Wh/mi, odometer and trips are kept.'),
                        ],
                        if (restart)
                          Padding(
                              padding: const EdgeInsets.only(top: 8),
                              child: Text(widget.replace
                                  ? 'Data sources restart.'
                                  : _restarts(before, after))),
                        if (widget.replace) ...[
                          const SizedBox(height: 12),
                          OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                  minimumSize: const Size(0, 56),
                                  foregroundColor: context.palette.text,
                                  side: BorderSide(
                                      color: context.palette.textDim),
                                  textStyle: context.type.body),
                              onPressed: syncing ? null : sync,
                              icon: const Icon(Icons.sync),
                              label: const Text('Sync the charger first')),
                          const SizedBox(height: 4),
                          Row(children: [
                            if (syncing) ...[
                              const SizedBox.square(
                                  dimension: 20,
                                  child: CircularProgressIndicator(
                                      strokeWidth: 2)),
                              const SizedBox(width: 8),
                            ],
                            Flexible(child: Text(syncStatus)),
                          ]),
                          if (openCharge)
                            const Text(
                                'Finish the open charge session before replacing the pack.'),
                        ],
                      ])),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Cancel')),
                if (widget.replace && replaceNote != null)
                  Text(replaceNote!, style: context.type.small),
                FilledButton(
                    onPressed: syncing || (widget.replace && openCharge)
                        ? null
                        : () {
                            if (editor._parked &&
                                (!widget.replace || !openCharge)) {
                              Navigator.pop(context, true);
                            }
                          },
                    child: Text(widget.replace ? 'Replace pack' : 'Apply')),
              ],
            ));
  }
}

String _restarts(CartSetup a, CartSetup b) {
  final links = [
    if (a.controller.kind != ControllerKind.none ||
        b.controller.kind != ControllerKind.none)
      'controller',
    if (a.charger.kind == ChargerKind.lester ||
        b.charger.kind == ChargerKind.lester)
      'charger',
    if (a.relayBox != RelayBoxKind.none || b.relayBox != RelayBoxKind.none)
      'relay box',
  ];
  return links.isEmpty
      ? 'Dash data sources will restart.'
      : 'Dash data sources will restart, including the ${links.join(', ')}.';
}

/// Recursively compare portable fields so an imported driver setting or a
/// removal is visible even when the role's kind stays the same.
List<String> _diff(Map<String, Object?> before, Map<String, Object?> after) {
  final lines = <String>[];
  final missing = Object();
  String display(Object? v) =>
      identical(v, missing) ? 'Not set' : (v?.toString() ?? 'None');
  const names = {
    'nominalV': 'Voltage (V)',
    'ratedAh': 'Capacity (Ah)',
    'usableFraction': 'Usable share',
    'defaultWhPerMile': 'Range basis (Wh/mi)',
    'seriesCells': 'Series cells',
    'ble': 'Bluetooth',
    'id': 'ID',
    'relayBox': 'Relay box',
    'headUnit': 'Head unit',
    'acc': 'ACC wiring',
    'currentSign': 'Current sign',
    'vid': 'Vendor ID',
    'pid': 'Product ID',
  };
  void walk(String label, Object? a, Object? b) {
    if (a is Map<String, Object?> && b is Map<String, Object?>) {
      for (final key in {...a.keys, ...b.keys}) {
        final field = names[key] ??
            (key.isEmpty ? '""' : '${key[0].toUpperCase()}${key.substring(1)}');
        walk(
            label.isEmpty ? field : '$label / $field',
            a.containsKey(key) ? a[key] : missing,
            b.containsKey(key) ? b[key] : missing);
      }
      return;
    }
    if (identical(a, missing) ||
        identical(b, missing) ||
        jsonEncode(a) != jsonEncode(b)) {
      lines.add('$label  ${display(a)} → ${display(b)}');
    }
  }

  walk('', before, after);
  return lines;
}
