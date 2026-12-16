import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cart_dash/src/bus_model.dart';
import 'package:cart_dash/src/dash_controller.dart';
import 'package:cart_dash/src/log/session_log.dart';
import 'package:cart_dash/src/setup/apply_result.dart';
import 'package:cart_dash/src/setup/setup_compatibility.dart';
import 'package:cart_dash/src/setup/setup_editor_actions.dart';
import 'package:cart_log/cart_log.dart';
import 'package:cart_setup/cart_setup.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Bus extends ChangeNotifier implements BusModel {
  @override
  bool moving = false;
  void move() {
    moving = true;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SetupStore extends MemoryLogStore {
  CommittedSetup? saved;
  @override
  CommittedSetup? committedSetup() => saved;
}

class _Log extends SessionLog {
  _Log() : super(_SetupStore());
  _SetupStore get setupStore => store as _SetupStore;
  HistoryPullResult syncResult = HistoryPullResult.synced;
  Completer<HistoryPullResult>? pending;
  int reads = 0;
  @override
  Future<HistoryPullResult> syncChargerHistoryNow(
      {Duration timeout = const Duration(seconds: 10)}) async {
    reads++;
    return pending == null ? syncResult : await pending!.future;
  }
}

class _Dash extends ChangeNotifier implements DashController {
  @override
  final _Bus bus = _Bus();
  bool gpsMoving = false;
  @override
  bool get setupMoving => bus.moving || gpsMoving;
  @override
  final _Log sessionLog = _Log();
  @override
  CartSetup activeSetup = setupFromLegacy({}).setup;
  @override
  int setupRevision = 3;
  @override
  bool sourceRestartRequired = false;
  @override
  DateTime Function() now = () => DateTime(2026, 12, 15, 10, 34);
  @override
  String? Function(CartSetup, CartSetup) setupCompatibility =
      packSetupCompatibility;
  final requests = <({
    String id,
    int rev,
    CartSetup setup,
    SetupCommitKind kind,
    bool acc
  })>[];
  SetupApplyStatus result = SetupApplyStatus.applied;
  @override
  Future<SetupApplyResult> applyCartSetup(SetupCommitKind kind, CartSetup setup,
      {required String opId,
      required int baseRev,
      bool accWiringExplicit = false}) async {
    requests.add((
      id: opId,
      rev: baseRev,
      setup: setup,
      kind: kind,
      acc: accWiringExplicit
    ));
    if (result == SetupApplyStatus.applied) {
      activeSetup = setup;
      setupRevision++;
    }
    return SetupApplyResult(result,
        reason: result == SetupApplyStatus.applied ? null : 'fixture reason');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late Directory dir;
  late _Dash dash;
  late SetupEditor editor;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('cart-setup-editor');
    dash = _Dash();
    editor = SetupEditor(dash, directory: () async => dir);
  });
  tearDown(() {
    editor.dispose();
    dash.sessionLog.dispose();
    dash.dispose();
    dir.deleteSync(recursive: true);
  });

  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
        builder: (_, child) =>
            CartTheme(palette: CartPalette.day, child: child!),
        home: Scaffold(
            body: Builder(
                builder: (c) => ListenableBuilder(
                    listenable: editor,
                    builder: (_, __) => Column(children: [
                          TextButton(
                              onPressed: () => editor.apply(c),
                              child: const Text('Review changes')),
                          TextButton(
                              onPressed: () =>
                                  editor.apply(c, replacePack: true),
                              child: const Text('Review replacement')),
                          TextButton(
                              onPressed: () => editor.importSetup(c),
                              child: const Text('Import file')),
                          TextButton(
                              onPressed: () => editor.exportSetup(c),
                              child: const Text('Export file')),
                          if (editor.stale)
                            TextButton(
                                onPressed: editor.reload,
                                child: const Text('Reload draft')),
                          if (editor.message != null) Text(editor.message!),
                        ]))))));
  }

  void changeReserve() => editor.update(editor.draft
      .copyWith(pack: editor.draft.pack.copyWith(usableFraction: .61)));

  Future<void> tap(WidgetTester t, String label) async {
    await t.tap(find.text(label));
    await t.pumpAndSettle();
  }

  // Flush OS directory and file reads initiated by a widget callback.
  Future<void> waitFor(WidgetTester t, bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)));
      await t.pumpAndSettle();
    }
    expect(done(), isTrue);
  }

  Future<void> assertExport(WidgetTester t, CartSetup expected) async {
    await tap(t, 'Export file');
    await waitFor(
        t,
        () => dir
            .listSync()
            .whereType<File>()
            .any((f) => f.path.endsWith('.json')));
    await waitFor(t, () => !editor.busy);
    final file = dir.listSync().whereType<File>().single;
    expect(jsonDecode(file.readAsStringSync()), expected.toJson());
  }

  for (final status in SetupApplyStatus.values) {
    testWidgets(
        'an Apply result of ${status.name} preserves the expected draft and receipt',
        (t) async {
      await open(t);
      changeReserve();
      dash.result = status;
      await tap(t, 'Review changes');
      expect(find.textContaining('Usable share'), findsOneWidget);
      expect(find.textContaining('data sources will restart'), findsOneWidget);
      await tap(t, 'Apply');
      expect(dash.requests.single.rev, 3);
      final text = switch (status) {
        SetupApplyStatus.applied => 'Setup applied.',
        SetupApplyStatus.blocked => 'Setup blocked. fixture reason',
        SetupApplyStatus.failed => 'Setup could not be applied. fixture reason',
        SetupApplyStatus.stale => 'Reload the draft',
        SetupApplyStatus.restartRequired => 'Restart Cart Dash',
      };
      expect(find.textContaining(text), findsOneWidget);
      expect(editor.dirty, status != SetupApplyStatus.applied);
      if (status == SetupApplyStatus.failed ||
          status == SetupApplyStatus.blocked) {
        dash.result = SetupApplyStatus.applied;
        await tap(t, 'Review changes');
        await tap(t, 'Apply');
        expect(dash.requests.last.id, dash.requests.first.id);
      }
      if (status == SetupApplyStatus.stale) {
        await assertExport(t, dash.activeSetup);
        dash.activeSetup = dash.activeSetup
            .copyWith(pack: dash.activeSetup.pack.copyWith(ratedAh: 300));
        dash.setupRevision++;
        await tap(t, 'Reload draft');
        expect(editor.stale, isFalse);
        expect(editor.draft.pack.ratedAh, 300);
        changeReserve();
        await tap(t, 'Review changes');
        await tap(t, 'Apply');
        expect(dash.requests.last.rev, 4);
        expect(dash.requests.last.id, isNot(dash.requests.first.id));
      }
      if (status == SetupApplyStatus.restartRequired) {
        expect(editor.restartRequired, isTrue);
        await tap(t, 'Review changes');
        expect(find.text('Apply cart setup?'), findsNothing);
      }
    });
  }

  testWidgets('asset upgrade exports effective setup before the first edit',
      (t) async {
    final seed = dash.activeSetup;
    dash.sessionLog.setupStore.saved = CommittedSetup(3, seed.toJson(), 'g', 1,
        kind: SetupCommitKind.initialize);
    dash.activeSetup = seed.copyWith(
        pack: seed.pack
            .copyWith(label: 'Updated main pack', defaultWhPerMile: 98));
    editor.dispose();
    editor = SetupEditor(dash, directory: () async => dir);
    await open(t);
    changeReserve();
    await assertExport(t, dash.activeSetup);
  });

  for (final mismatch in [true, false]) {
    testWidgets(
        'saved setup exports while restart is required (rev mismatch $mismatch)',
        (t) async {
      final saved = dash.activeSetup
          .copyWith(pack: dash.activeSetup.pack.copyWith(ratedAh: 311));
      dash.sessionLog.setupStore.saved =
          CommittedSetup(mismatch ? 4 : 3, saved.toJson(), 'g', 1);
      dash.sourceRestartRequired = !mismatch;
      editor.dispose();
      editor = SetupEditor(dash, directory: () async => dir);
      await open(t);
      expect(editor.restartRequired, isTrue);
      editor.reload();
      expect(editor.restartRequired, isTrue);
      changeReserve();
      await tap(t, 'Review replacement');
      expect(find.text('Replace the battery pack?'), findsNothing);
      expect(dash.requests, isEmpty);
      await assertExport(t, saved);
    });
  }

  testWidgets('range basis alone applies without restarting links', (t) async {
    await open(t);
    editor.update(editor.draft.copyWith(
        pack: editor.draft.pack.copyWith(
            defaultWhPerMile: editor.draft.pack.defaultWhPerMile + 1)));
    await tap(t, 'Review changes');
    expect(find.textContaining('Range basis'), findsOneWidget);
    expect(find.textContaining('data sources will restart'), findsNothing);
    await tap(t, 'Apply');
    expect(dash.requests, hasLength(1));
  });

  testWidgets('navigation stays parked-only when GPS reports motion',
      (t) async {
    await open(t);
    dash.gpsMoving = true;
    expect(dash.bus.moving, isFalse);
    await tap(t, 'Review replacement');
    expect(find.text('Replace the battery pack?'), findsNothing);
    expect(dash.requests, isEmpty);
  });

  testWidgets(
      'import previews changed types and added or removed empty objects',
      (t) async {
    CartSetup withDriver(Map<String, Object?> driver) =>
        dash.activeSetup.copyWith(
            controller: ControllerSetup.excar(pack: 'main', driver: driver));
    // Accept the fixture driver's open JSON schema at the backend seam.
    dash.setupCompatibility = (_, __) => null;
    dash.activeSetup = withDriver({'a': 17, 'b': {}, 'd': {}});
    editor.reload();
    final candidate = withDriver({'a': {}, 'b': 18, 'c': {}});
    File('${dir.path}/types.json')
        .writeAsStringSync(jsonEncode(candidate.toJson()));
    await open(t);
    await tap(t, 'Import file');
    await waitFor(t, () => find.text('types.json').evaluate().isNotEmpty);
    await tap(t, 'types.json');
    await waitFor(
        t, () => find.text('Review imported setup').evaluate().isNotEmpty);
    expect(find.textContaining('A  17 → {}'), findsOneWidget);
    expect(find.textContaining('B  {} → 18'), findsOneWidget);
    expect(find.textContaining('C  Not set → {}'), findsOneWidget);
    expect(find.textContaining('D  {} → Not set'), findsOneWidget);
    expect(find.text('This file matches the saved setup.'), findsNothing);
  });

  testWidgets(
      'an explicit ACC choice is submitted even when it matches the saved value',
      (t) async {
    await open(t);
    editor.update(editor.draft, accWiringExplicit: true);
    expect(editor.dirty, isTrue);
    await tap(t, 'Review changes');
    await tap(t, 'Apply');
    expect(dash.requests.single.acc, isTrue);
  });

  testWidgets('a changed request drops the failed operation id', (t) async {
    await open(t);
    changeReserve();
    dash.result = SetupApplyStatus.failed;
    await tap(t, 'Review changes');
    await tap(t, 'Apply');
    editor.update(editor.draft.copyWith(accWiring: AccWiring.constant),
        accWiringExplicit: true);
    await tap(t, 'Review changes');
    await tap(t, 'Apply');
    expect(dash.requests.last.id, isNot(dash.requests.first.id));
  });

  for (final result in HistoryPullResult.values) {
    testWidgets('replace waits for an explicit choice after ${result.name}',
        (t) async {
      await open(t);
      dash.sessionLog.syncResult = result;
      await tap(t, 'Review replacement');
      expect(find.textContaining('before you tap Replace'), findsOneWidget);
      expect(find.text('Saved charge level is discarded.'), findsOneWidget);
      expect(find.text('Not synced'), findsOneWidget);
      expect(find.text('Replacing now skips sync.'), findsOneWidget);
      final dialog = t.widget<AlertDialog>(find.byType(AlertDialog));
      expect(dialog.contentTextStyle?.fontSize,
          const CartType(CartPalette.day).body.fontSize);
      expect(find.text('Learned Wh/mi, odometer and trips are kept.'),
          findsOneWidget);
      await tap(t, 'Sync the charger first');
      final text = switch (result) {
        HistoryPullResult.synced => 'Sync complete',
        HistoryPullResult.syncedWithGap => 'Sync complete with a gap',
        HistoryPullResult.timedOut => 'Sync timed out',
        HistoryPullResult.failed || HistoryPullResult.retired => 'Sync failed',
      };
      expect(find.text('$text · 10:34'), findsOneWidget);
      final note = switch (result) {
        HistoryPullResult.synced => null,
        HistoryPullResult.syncedWithGap => 'History has a gap. Replace anyway?',
        HistoryPullResult.timedOut => 'Sync timed out. Replace anyway?',
        _ => 'Sync failed. Replace anyway?',
      };
      if (note != null) {
        expect(
            t
                .widget<AlertDialog>(find.byType(AlertDialog))
                .actions!
                .whereType<Text>()
                .single
                .data,
            note);
      }
      expect(dash.requests, isEmpty);
      await tap(t, 'Replace pack');
      expect(dash.requests.single.kind, SetupCommitKind.replacePack);
    });
  }

  testWidgets(
      'an open charge blocks replacement and a sign change explains the energy reset',
      (t) async {
    await open(t);
    final old = editor.draft.controller;
    editor.update(editor.draft.copyWith(
        controller: ControllerSetup.excar(
            pack: old.pack!,
            driver: old.driver,
            currentSign: CurrentSign.chargePositive)));
    dash.sessionLog.store.insertSession(SessionRecord(
        type: SessionTypes.charge,
        sim: false,
        startedAt: DateTime(2026),
        lastSeenAt: DateTime(2026)));
    await tap(t, 'Review replacement');
    expect(
        find.text('Learned Wh/mi is reset because the current sign changed.'),
        findsOneWidget);
    expect(find.text('Odometer and trips are kept.'), findsOneWidget);
    expect(find.text('Data sources restart.'), findsOneWidget);
    expect(find.textContaining('Finish the open charge'), findsOneWidget);
    expect(
        t
            .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'Replace pack'))
            .onPressed,
        isNull);
    expect(dash.requests, isEmpty);
  });

  testWidgets('sync progress disables Replace and stamps completion time',
      (t) async {
    await open(t);
    dash.sessionLog.pending = Completer<HistoryPullResult>();
    await tap(t, 'Review replacement');
    await t.tap(find.widgetWithText(OutlinedButton, 'Sync the charger first'));
    await t.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('Syncing charger history…'), findsOneWidget);
    expect(
        t
            .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'Replace pack'))
            .onPressed,
        isNull);
    dash.now = () => DateTime(2026, 12, 15, 10, 35);
    dash.sessionLog.pending!.complete(HistoryPullResult.synced);
    await t.pumpAndSettle();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('Sync complete · 10:35'), findsOneWidget);
    expect(dash.requests, isEmpty);
  });

  testWidgets('moving with confirmation open blocks Apply and history sync',
      (t) async {
    await open(t);
    await tap(t, 'Review replacement');
    final sync = t
        .widget<OutlinedButton>(
            find.widgetWithText(OutlinedButton, 'Sync the charger first'))
        .onPressed!;
    final apply = t
        .widget<FilledButton>(find.widgetWithText(FilledButton, 'Replace pack'))
        .onPressed!;
    dash.bus.move();
    sync();
    apply();
    await t.pumpAndSettle();
    expect(find.text('Park to use Cart setup'), findsOneWidget);
    expect(find.text('Replace pack'), findsNothing);
    expect(dash.requests, isEmpty);
    expect(dash.sessionLog.reads, 0);
  });

  testWidgets(
      'export writes the saved portable setup; import previews then applies',
      (t) async {
    await open(t);
    changeReserve();
    await tap(t, 'Export file');
    await waitFor(t, () => editor.message?.startsWith('Exported') ?? false);
    final file = dir.listSync().whereType<File>().single;
    expect(jsonDecode(file.readAsStringSync()), dash.activeSetup.toJson());
    final candidate = dash.activeSetup
        .copyWith(pack: dash.activeSetup.pack.copyWith(ratedAh: 325));
    file.writeAsStringSync(jsonEncode(candidate.toJson()));
    Future<void> preview() async {
      await tap(t, 'Import file');
      await waitFor(
          t, () => find.text(file.uri.pathSegments.last).evaluate().isNotEmpty);
      await tap(t, file.uri.pathSegments.last);
      await waitFor(
          t, () => find.text('Review imported setup').evaluate().isNotEmpty);
    }

    await preview();
    expect(find.textContaining('Capacity (Ah)'), findsOneWidget);
    expect(find.textContaining('325'), findsOneWidget);
    expect(dash.requests, isEmpty);
    await tap(t, 'Cancel');
    expect(editor.draft.pack.usableFraction, .61);
    await preview();
    await tap(t, 'Apply');
    expect(dash.requests.single.setup.pack.ratedAh, 325);
    expect(dash.requests.single.acc, isTrue);
  });

  testWidgets('the import picker cannot select a JSON file while moving',
      (t) async {
    await open(t);
    File('${dir.path}/owner.json')
        .writeAsStringSync(jsonEncode(dash.activeSetup.toJson()));
    await tap(t, 'Import file');
    await waitFor(t, () => find.text('owner.json').evaluate().isNotEmpty);
    final pick =
        t.widget<ListTile>(find.widgetWithText(ListTile, 'owner.json')).onTap!;
    dash.bus.move();
    pick();
    await t.pumpAndSettle();
    expect(find.text('Park to use Cart setup'), findsOneWidget);
    expect(find.text('Review imported setup'), findsNothing);
    expect(dash.requests, isEmpty);
  });

  testWidgets(
      'malformed newer and out-of-range files give reasons and preserve the draft',
      (t) async {
    await open(t);
    changeReserve();
    // A different backend may accept every hardware combination. Portable
    // file validation still has to refuse the input before its preview.
    dash.setupCompatibility = (current, candidate) => null;
    final file = File('${dir.path}/input.json');
    final newer = {...dash.activeSetup.toJson(), 'version': 999};
    final invalid = dash.activeSetup
        .copyWith(pack: dash.activeSetup.pack.copyWith(usableFraction: -1));
    for (final pair in [
      ('not json', 'FormatException'),
      (jsonEncode(newer), '999'),
      (jsonEncode(invalid.toJson()), 'usableFraction')
    ]) {
      file.writeAsStringSync(pair.$1);
      await tap(t, 'Import file');
      await waitFor(t, () => find.text('input.json').evaluate().isNotEmpty);
      await tap(t, 'input.json');
      await waitFor(
          t,
          () =>
              editor.message != null ||
              find.text('Review imported setup').evaluate().isNotEmpty);
      expect(find.text('Review imported setup'), findsNothing);
      expect(editor.message, contains(pair.$2));
      expect(dash.requests, isEmpty);
      expect(editor.draft.pack.usableFraction, .61);
    }
  });
}
