// The Sound app (docs/specs/head-unit-audio-eq.md): the hardware-neutral
// profile, the QF generic-path translation (curve → 16 MCU nibbles, the
// 0x80 / 0x81 frames, checked against frames seen on the K706), the
// whitelist, the QF branch from the identity, persistence, SoundSync and
// the app (no-scroll layout, hit-tested handles, entry points). Nothing
// here talks to a head unit.

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:cart_dash/src/apps/settings_app.dart';
import 'package:cart_dash/src/bus_model.dart';
import 'package:cart_dash/src/dash_controller.dart';
import 'package:cart_dash/src/head_unit/audio/head_unit_audio.dart';
import 'package:cart_dash/src/head_unit/audio/qf_audio.dart';
import 'package:cart_dash/src/head_unit/audio/sim_audio.dart';
import 'package:cart_dash/src/head_unit/audio/sound_page.dart';
import 'package:cart_dash/src/head_unit/audio/sound_profile.dart';
import 'package:cart_dash/src/head_unit/audio/sound_sync.dart';
import 'package:cart_dash/src/head_unit/head_unit.dart';
import 'package:cart_dash/src/head_unit/units/generic_android.dart';
import 'package:cart_dash/src/head_unit/units/mac_dev.dart';
import 'package:cart_dash/src/head_unit/units/qf.dart';
import 'package:cart_dash/src/media/volume_limit.dart';
import 'package:cart_dash/src/settings.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'helpers.dart';
import 'volume_limit_test.dart' show FakeVolume;

/// Hex, as mcu_services logs it ("80 98 56 …").
String hex(List<int> f) =>
    f.map((b) => b.toRadixString(16).padLeft(2, '0')).join(' ');

Uint8List bytes(String h) =>
    Uint8List.fromList([for (final b in h.split(' ')) int.parse(b, radix: 16)]);

/// The vendor app's own nibble rule (k706.md): nibble n =
/// ⌊(bar[2n] + bar[2n+1]) / 4⌋ over the first 32 of a preset's 48 bars.
List<int> vendorNibbles(List<int> bars) =>
    [for (var n = 0; n < 16; n++) (bars[2 * n] + bars[2 * n + 1]) ~/ 4];

HeadUnitIdentity qfIdentity(
        {String? mcu = 'QF05.V02.13.20251124.004121',
        String product = 'jitu2',
        bool mcuService = true}) =>
    HeadUnitIdentity(host: HostPlatform.android, props: {
      'ro.product.model': 'K706',
      'ro.qf.platform': '7862',
      'persist.sys.qf.product.name': product,
      if (mcu != null) 'persist.sys.qf.mcu.version': mcu,
    }, services: {
      if (mcuService) 'mcu_service'
    });

void main() {
  group('neutral curve', () {
    test('interpolates in log frequency and holds at the ends', () {
      final c = <double>[0, 6, 0, 0, 0, 0, 0, 0, 0, -6];
      expect(curveDbAt(c, 31.5), 0);
      expect(curveDbAt(c, 20), 0);
      expect(curveDbAt(c, 63), 6);
      // Half an octave above 31.5 Hz is half-way.
      expect(curveDbAt(c, 31.5 * 1.41421356), closeTo(3, 1e-6));
      expect(curveDbAt(c, 20000), -6);
    });

    test('clamps to ±12, pads short curves, names presets', () {
      final p = SoundProfile(curveDb: const [20, -20], balance: 3, fader: -2);
      expect(p.curveDb.first, 12);
      expect(p.curveDb[1], -12);
      expect(p.curveDb.length, kIsoOctaveHz.length);
      expect((p.balance, p.fader), (1.0, -1.0));
      final bass = kSoundPresets.firstWhere((x) => x.name == 'Bass+');
      final q = SoundProfile.flat.withPreset(bass);
      expect(q.preset, 'Bass+');
      expect(q.withBand(9, 3).preset, kCustomPreset);
      expect(q.withBand(9, 3).withBand(9, 0).preset, 'Bass+');
    });
  });

  group('QF generic path: curve → nibbles', () {
    test('flat is 6 everywhere, ±12 is 12 / 0', () {
      expect(qfEqNibbles(SoundProfile.flat.curveDb), List.filled(16, 6));
      expect(qfEqNibbles(List.filled(10, 12)), List.filled(16, 12));
      expect(qfEqNibbles(List.filled(10, -12)), List.filled(16, 0));
      expect(qfNibbleForDb(1), 7); // half a step rounds away from zero
      expect(qfNibbleForDb(-0.9), 6);
      expect(qfNibbleForDb(30), 12);
    });

    test('Bass+ resampled onto the 16 bands', () {
      final bass = kSoundPresets.firstWhere((x) => x.name == 'Bass+').curveDb;
      expect(
          qfEqNibbles(bass), [9, 9, 9, 8, 8, 7, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6]);
      expect(hex(qfEqFrame(qfEqNibbles(bass))),
          '80 99 89 78 66 66 66 66 66 00 00 00');
      expect(qfEqFit(bass).take(4), [6.0, 6.0, 6.0, 4.0]);
    });
  });

  group('QF frames match the K706 (2026-10-27 logcat)', () {
    test('Standard and Rock EQ frames', () {
      // Standard: every bar 13 → nibble 6; preset byte 1.
      expect(hex(qfEqFrame(List.filled(16, 6), preset: 1)),
          '80 66 66 66 66 66 66 66 66 00 00 01');
      // Rock: the vendor preset's first 32 bars through the vendor rule.
      const rockBars = [
        17, 18, 19, 19, 15, 12, 10, 10, 11, 13, 15, 16, 19, 19, 18, 17, //
        15, 12, 10, 10, 17, 18, 19, 19, 19, 19, 18, 17, 11, 13, 15, 16,
      ];
      expect(hex(qfEqFrame(vendorNibbles(rockBars), preset: 2)),
          '80 98 56 76 89 56 98 89 76 00 00 02');
    });

    test('balance frames', () {
      expect(hex(qfBalanceFrame(balance: 0, fader: 0, loudness: false)),
          '81 0c 0c 00');
      // Logged while the owner dragged the dot: 81 18 b 0, 81 0 9 0.
      expect(hex(qfBalanceFrame(balance: 1, fader: -1 / 12, loudness: false)),
          '81 18 0b 00');
      expect(hex(qfBalanceFrame(balance: -1, fader: -3 / 12, loudness: false)),
          '81 00 09 00');
      expect(hex(qfBalanceFrame(balance: 0, fader: 1, loudness: true)),
          '81 0c 18 01');
    });
  });

  group('whitelist', () {
    test('only our two frames, exact lengths and ranges', () {
      expect(qfAudioFrameProblem(bytes('80 66 66 66 66 66 66 66 66 00 00 00')),
          isNull);
      expect(qfAudioFrameProblem(bytes('81 0c 0c 00')), isNull);
      for (final bad in [
        '88 8c 80 00', // bass: vendor-owned
        '89 08 02 01 02 00', // surround
        '8b a0', // subwoofer
        '8c 00 00 00 00 00', // delay
        '31 00', // raw MCU
        '80 66 66 66 66 66 66 66 66 00 00', // 11 bytes
        '80 66 66 66 66 66 66 66 66 00 00 00 00', // 13 bytes
        '80 d6 66 66 66 66 66 66 66 00 00 00', // nibble 13
        '80 66 66 66 66 66 66 66 66 01 00 00', // Q bit
        '80 66 66 66 66 66 66 66 66 00 00 02', // vendor preset byte
        '81 0c 0c', // short
        '81 19 0c 00', // balance 25
        '81 0c 0c 02', // loudness 2
      ]) {
        expect(qfAudioFrameProblem(bytes(bad)), isNotNull, reason: bad);
      }
      expect(qfAudioFrameProblem(const []), isNotNull);
    });

    test('apply sends EQ then balance, skips repeats unless forced', () async {
      final sent = <String>[];
      final a = QfHeadUnitAudio(
          dspType: 0,
          send: (f) async {
            sent.add(hex(f));
            return true;
          });
      final p = SoundProfile.flat;
      expect((await a.apply(p)).sent, 2);
      expect(sent, [
        '80 66 66 66 66 66 66 66 66 00 00 00',
        '81 0c 0c 00',
      ]);
      expect((await a.apply(p)).sent, 0);
      expect((await a.apply(p.copyWith(loudness: true))).sent, 1);
      expect(sent.last, '81 0c 0c 01');
      expect((await a.apply(p.copyWith(loudness: true), force: true)).sent, 2);
      for (final f in sent) {
        expect(qfAudioFrameProblem(bytes(f)), isNull);
      }
    });

    test('type 1 has no loudness: the bit stays 0', () async {
      final sent = <String>[];
      final a = QfHeadUnitAudio(
          dspType: 1,
          send: (f) async {
            sent.add(hex(f));
            return true;
          });
      expect(a.hasLoudness, isFalse);
      await a.apply(SoundProfile(loudness: true));
      expect(sent.last, '81 0c 0c 00');
    });

    test('errors are reported, not thrown', () async {
      final down = QfHeadUnitAudio(dspType: 0, send: (_) async => false);
      expect((await down.apply(SoundProfile.flat)).error, contains('MCU'));
      final refused = QfHeadUnitAudio(
          dspType: 0,
          send: (_) async =>
              throw PlatformException(code: 'qfaudio', message: 'nope'));
      expect((await refused.apply(SoundProfile.flat)).error, 'nope');
    });
  });

  group('which QF branch', () {
    test('the K706 is DSP type 0, the generic MCU path', () {
      final id = qfIdentity();
      expect(qfDspType(id), 0);
      expect(qfAudioBranch(id), QfAudioBranch.mcuGeneric);
      final audio = QfHeadUnit(id).audio();
      expect(audio, isA<QfHeadUnitAudio>());
      expect(audio!.eq!.count, 16);
      expect(audio.scope, AudioScope.allSources);
    });

    test('AKM, M18, unknown and other units', () {
      expect(qfAudioBranch(qfIdentity(mcu: 'QF05.V02.13.20251124.024121')),
          QfAudioBranch.akm7738);
      expect(qfAudioBranch(qfIdentity(mcu: 'QF05.V02.13.20251124.034121')),
          QfAudioBranch.akm7604);
      expect(qfDspType(qfIdentity(mcu: 'QF05.X.1a4121')), 10);
      expect(qfDspType(qfIdentity(mcu: 'QF05.X.0141')), 0);
      expect(qfAudioBranch(qfIdentity(mcu: 'QF05.X.014121')),
          QfAudioBranch.mcuGeneric);
      expect(qfAudioBranch(qfIdentity(product: 'zhuotaida_1440x720_x')),
          QfAudioBranch.legacyEq);
      expect(qfAudioBranch(qfIdentity(mcu: null)), QfAudioBranch.unknown);
      expect(
          qfAudioBranch(qfIdentity(mcuService: false)), QfAudioBranch.unknown);
      for (final id in [
        qfIdentity(mcu: 'QF05.V02.13.20251124.024121'),
        qfIdentity(product: 'zhuotaida_1440x720'),
        qfIdentity(mcu: null),
      ]) {
        expect(QfHeadUnit(id).audio(), isNull);
      }
      const android = HeadUnitIdentity(host: HostPlatform.android);
      expect(const GenericAndroidHeadUnit(android).audio(), isNull);
      expect(
          const MacDevHeadUnit(HeadUnitIdentity(host: HostPlatform.macOS))
              .audio(),
          isA<SimHeadUnitAudio>());
    });
  });

  group('settings', () {
    setUp(() => SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty());

    test('flat by default; the profile persists', () async {
      final prefs = SharedPreferencesAsync();
      final s =
          await DashSettings.load(prefs, defaultColor: const Color(0xFFFFFFFF));
      expect(s.soundProfile, SoundProfile.flat);
      final p = SoundProfile.flat
          .withPreset(kSoundPresets[3])
          .copyWith(balance: -.25, fader: .5, loudness: true);
      s.soundProfile = p;
      await Future<void>.delayed(Duration.zero);
      final again =
          await DashSettings.load(prefs, defaultColor: const Color(0xFFFFFFFF));
      expect(again.soundProfile, p);
    });

    test('a first-slice profile saved with control off still loads', () async {
      final prefs = SharedPreferencesAsync();
      await prefs.setString(
          DashSettings.key,
          jsonEncode({
            'sound': {
              'control': false,
              'curveDb': [6, 6, 4, 2, 0, 0, 0, 0, 0, 0],
              'preset': 'Bass+',
              'balance': 0.5,
              'fader': 0,
              'loudness': true,
            }
          }));
      final s =
          await DashSettings.load(prefs, defaultColor: const Color(0xFFFFFFFF));
      expect(s.soundProfile.preset, 'Bass+');
      expect(s.soundProfile.balance, .5);
      expect(s.soundProfile.loudness, isTrue);
      // Saving again drops the old flag.
      s.soundProfile = s.soundProfile.copyWith(fader: .25);
      await Future<void>.delayed(Duration.zero);
      final saved = jsonDecode((await prefs.getString(DashSettings.key))!)
          as Map<String, dynamic>;
      expect((saved['sound'] as Map).containsKey('control'), isFalse);
    });

    test('an unreadable profile falls back to flat', () {
      expect(SoundProfile.fromJson('x'), SoundProfile.flat);
      expect(SoundProfile.fromJson({'curveDb': 'no', 'balance': 'x'}),
          SoundProfile.flat);
    });
  });

  group('SoundSync', () {
    testWidgets('sends at start, at 20 s and 60 s, and on Re-apply',
        (tester) async {
      final s = DashSettings.memory();
      final audio = SimHeadUnitAudio();
      final sync = SoundSync(audio, s)..start();
      await tester.pump();
      expect(audio.applied.length, 1);
      await tester.pump(const Duration(seconds: 20));
      expect(audio.applied.length, 2);
      await tester.pump(const Duration(seconds: 40));
      expect(audio.applied.length, 3);
      expect(audio.applied.every((a) => a.$2), isTrue, reason: 'all forced');
      await sync.reapply();
      expect(audio.applied.length, 4);
      audio.failWith = 'unreachable';
      await sync.reapply();
      expect(sync.lastError, 'unreachable');
      sync.dispose();
    });

    testWidgets(
        'review 2026-12-14 (Codex probe) delayed EQ yields to newest profile',
        (tester) async {
      final s = DashSettings.memory();
      final release = Completer<void>();
      final eq = <String>[];
      final a = QfHeadUnitAudio(
          dspType: 0,
          send: (frame) async {
            if (frame.first == 0x80) {
              eq.add(hex(frame));
              if (eq.length == 2) await release.future;
            }
            return true;
          });
      final sync =
          SoundSync(a, s, reapplyAfter: const [], throttle: Duration.zero)
            ..start();
      await tester.pump(const Duration(milliseconds: 1));
      s.soundProfile = SoundProfile.flat.withPreset(kSoundPresets[1]);
      await tester.pump(const Duration(milliseconds: 1));
      s.soundProfile = SoundProfile.flat;
      await tester.pump(const Duration(milliseconds: 1));
      release.complete();
      await tester.pump(const Duration(milliseconds: 1));
      expect(eq, hasLength(3));
      expect(eq.last, eq.first);
      sync.dispose();
    });
    testWidgets('every edit goes out, throttled, the last one always',
        (tester) async {
      final s = DashSettings.memory();
      final audio = SimHeadUnitAudio();
      final sync = SoundSync(audio, s, reapplyAfter: const [])..start();
      await tester.pump();
      for (var i = 1; i <= 5; i++) {
        s.soundProfile = s.soundProfile.copyWith(fader: i / 12);
        await tester.pump(const Duration(milliseconds: 20));
      }
      await tester.pump(const Duration(milliseconds: 300));
      expect(audio.applied.length, inInclusiveRange(2, 3),
          reason: 'throttled, not one send per edit');
      expect(audio.applied.last.$1.fader, 5 / 12);
      expect(audio.applied.last.$2, isFalse, reason: 'edits are not forced');
      expect(sync.lastError, isNull);
      expect(sync.lastSentAt, isNotNull);
      sync.dispose();
    });
  });

  testWidgets('review 2026-12-14 (Codex probe) reorder across hidden Sound',
      (tester) async {
    final c = controllerFor(FakeBackend(values: parked()), app: 'builtin.apps');
    final reg = c.registry;
    reg.move(kSoundAppId, -99);
    reg.move(kHomeAppId, -99);
    final ids = reg.all.map((a) => a.id).toList();
    final target = ids[2];
    await pumpDash(tester, c);
    await tester.tap(find.byKey(const Key('apps.edit')));
    await tester.pump();
    await tester.tap(find.byKey(Key('apps.$target.up')));
    await tester.pump();
    expect(reg.all.take(3).map((a) => a.id), [target, kSoundAppId, kHomeAppId]);
    c.dispose();
  });
  group('Sound app', () {
    /// The Sound pane alone, at the content pane's size today (512 wide)
    /// or the focus layout's (~1000 wide).
    Future<DashController> mount(WidgetTester tester,
        {SoundSync? sound,
        DashSettings? settings,
        bool night = false,
        LimitedVolume? volumeLimit,
        Size pane = const Size(512, 636)}) async {
      final c = controllerFor(FakeBackend(values: parked()),
          settings: settings, sound: sound, volumeLimit: volumeLimit);
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(DashScope(
        controller: c,
        child: BusScope(
          model: c.bus,
          child: CartTheme(
            palette: night ? CartPalette.night : CartPalette.day,
            child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: cartMaterialTheme(
                    night ? CartPalette.night : CartPalette.day),
                home: Scaffold(
                    backgroundColor:
                        (night ? CartPalette.night : CartPalette.day)
                            .background,
                    body: Padding(
                      // Where the focus layout's pane would start.
                      padding: const EdgeInsets.fromLTRB(24, 64, 0, 0),
                      child: Align(
                          alignment: Alignment.topLeft,
                          child: SizedBox.fromSize(
                              size: pane, child: const SoundPane())),
                    ))),
          ),
        ),
      ));
      await tester.pump();
      return c;
    }

    String status(WidgetTester t) =>
        t.widget<Text>(find.byKey(const Key('sound.status'))).data!;

    /// The graph's screen position of handle [i] at [db].
    Offset handle(WidgetTester t, int i, double db) {
      final r = t.getRect(find.byKey(const Key('sound.eq.graph')));
      const left = 40.0, right = 22.0, top = 14.0, bottom = 14.0;
      final x = left +
          (math.log(kIsoOctaveHz[i]) - math.log(20)) /
              (math.log(20000) - math.log(20)) *
              (r.width - left - right);
      final y = top + (12 - db) / 24 * (r.height - top - bottom);
      return r.topLeft + Offset(x, y);
    }

    for (final pane in const [Size(512, 636), Size(1000, 636)]) {
      testWidgets('fits ${pane.width.round()} px with nothing to scroll',
          (tester) async {
        final s = DashSettings.memory();
        final c = await mount(tester,
            settings: s,
            sound: SoundSync(SimHeadUnitAudio(), s),
            pane: pane,
            volumeLimit: LimitedVolume(FakeVolume(volume: 20),
                settings: s, key: 'qf:K706'));
        expect(find.byType(Scrollable), findsNothing);
        final box = tester.getRect(find.byType(SoundPane));
        expect(box.size, pane);
        expect(tester.takeException(), isNull, reason: 'no overflow');
        for (final k in [
          'sound.presets',
          'sound.eq.graph',
          'sound.pad',
          'sound.loudness',
          'sound.reapply',
          'sound.info',
          'sound.limit',
          'sound.limit.current',
        ]) {
          final r = tester.getRect(find.byKey(Key(k)));
          expect(
              box.contains(r.topLeft) && r.bottom <= box.bottom + .01, isTrue,
              reason: '$k at $r, pane $box');
          expect(r.right, lessThanOrEqualTo(box.right + .01), reason: k);
        }
        c.dispose();
      });
    }

    testWidgets('no switch: the profile goes out as it is edited',
        (tester) async {
      final s = DashSettings.memory();
      final audio = SimHeadUnitAudio();
      final sync = SoundSync(audio, s, reapplyAfter: const [])..start();
      final c = await mount(tester, settings: s, sound: sync, night: true);
      expect(find.byType(Switch), findsOneWidget, reason: 'loudness only');
      expect(find.textContaining("won't show these settings"), findsOneWidget);
      expect(status(tester), startsWith('Sent at'));

      await tester.tap(find.text('Voice'));
      await tester.pump(const Duration(milliseconds: 200));
      expect(s.soundProfile.preset, 'Voice');
      expect(audio.applied.last.$1.preset, 'Voice');

      await tester.tap(find.byKey(const Key('sound.loudness')));
      await tester.pump(const Duration(milliseconds: 200));
      expect(audio.applied.last.$1.loudness, isTrue);

      final n = audio.applied.length;
      await tester.tap(find.byKey(const Key('sound.reapply')));
      await tester.pump();
      expect(audio.applied.length, n + 1);
      expect(audio.applied.last.$2, isTrue);
      c.dispose();
    });

    testWidgets('a handle moves only from a drag that starts on it',
        (tester) async {
      final s = DashSettings.memory();
      final c = await mount(tester,
          settings: s, sound: SoundSync(SimHeadUnitAudio(), s));
      final graph = tester.getRect(find.byKey(const Key('sound.eq.graph')));

      // Off every handle (well below the 0 dB line), dragging up: nothing.
      final h1k = handle(tester, 5, 0);
      await tester.dragFrom(
          Offset(h1k.dx, graph.bottom - 10), const Offset(0, -150));
      await tester.pump();
      expect(s.soundProfile, SoundProfile.flat);

      // Between two handles on the 0 dB line, but outside both hit areas.
      final mid = Offset(
          (handle(tester, 5, 0).dx + handle(tester, 6, 0).dx) / 2, h1k.dy - 40);
      await tester.dragFrom(mid, const Offset(0, -80));
      await tester.pump();
      expect(s.soundProfile, SoundProfile.flat);

      // From the 125 Hz handle itself: it follows (to +12 at the top).
      final h125 = handle(tester, 2, 0);
      await tester.dragFrom(h125, Offset(0, graph.top - h125.dy));
      await tester.pump();
      expect(s.soundProfile.curveDb[2], 12);
      expect(s.soundProfile.preset, kCustomPreset);
      expect(s.soundProfile.curveDb.where((v) => v != 0).length, 1,
          reason: 'no other band moved');

      // A horizontal drag from a handle is not a band change either.
      final before = s.soundProfile;
      await tester.dragFrom(handle(tester, 7, 0), const Offset(120, 0));
      await tester.pump();
      expect(s.soundProfile, before);
      c.dispose();
    });

    testWidgets('a tap selects the nearest band; − and + step it',
        (tester) async {
      final s = DashSettings.memory();
      final c = await mount(tester,
          settings: s, sound: SoundSync(SimHeadUnitAudio(), s));
      final graph = tester.getRect(find.byKey(const Key('sound.eq.graph')));
      await tester.tapAt(Offset(handle(tester, 8, 0).dx, graph.bottom - 8));
      await tester.pump();
      expect(s.soundProfile, SoundProfile.flat,
          reason: 'a tap changes nothing');
      expect(
          tester.widget<Text>(find.byKey(const Key('sound.eq.readout'))).data,
          startsWith('8k Hz'));
      for (final k in ['plus', 'plus', 'minus']) {
        await tester.tap(find.byKey(Key('sound.eq.$k')));
        await tester.pump();
      }
      expect(s.soundProfile.curveDb[8], 1);
      c.dispose();
    });

    testWidgets('the puck moves by a drag from it or a tap, nothing else',
        (tester) async {
      final s = DashSettings.memory();
      final c = await mount(tester,
          settings: s, sound: SoundSync(SimHeadUnitAudio(), s));
      final pad = tester.getRect(find.byKey(const Key('sound.pad')));
      // A drag that starts away from the puck: nothing.
      await tester.dragFrom(
          pad.topLeft + const Offset(30, 30), const Offset(80, 60));
      await tester.pump();
      expect((s.soundProfile.balance, s.soundProfile.fader), (0.0, 0.0));
      // From the puck (pad centre) to the top-right corner.
      await tester.dragFrom(
          pad.center, pad.topRight + const Offset(-18, 18) - pad.center);
      await tester.pump();
      expect((s.soundProfile.balance, s.soundProfile.fader), (1.0, 1.0));
      // A deliberate tap places it.
      await tester.tapAt(pad.bottomLeft + const Offset(18, -18));
      await tester.pump();
      expect((s.soundProfile.balance, s.soundProfile.fader), (-1.0, -1.0));
      await tester.tap(find.byKey(const Key('sound.centre')));
      await tester.pump();
      expect((s.soundProfile.balance, s.soundProfile.fader), (0.0, 0.0));
      c.dispose();
    });

    testWidgets(
        'Max volume: set by ear from the current level, stepped, cleared',
        (tester) async {
      final s = DashSettings.memory();
      final vol = FakeVolume(volume: 21);
      final limiter = LimitedVolume(vol, settings: s, key: 'qf:K706');
      final c = await mount(tester,
          settings: s,
          sound: SoundSync(SimHeadUnitAudio(), s),
          volumeLimit: limiter);
      String shown() =>
          tester.widget<Text>(find.byKey(const Key('sound.limit'))).data!;
      expect(shown(), 'No limit');
      expect(find.text('Use current (21)'), findsOneWidget);
      await tester.tap(find.byKey(const Key('sound.limit.current')));
      await tester.pump();
      expect(s.volumeLimitFor('qf:K706'), 21);
      expect(shown(), '21 / 32');
      await tester.tap(find.byKey(const Key('sound.limit.minus')));
      await tester.pump();
      expect(s.volumeLimitFor('qf:K706'), 20);
      expect(vol.volume, 20, reason: 'the level above the new limit drops');
      await tester.tap(find.byKey(const Key('sound.limit.plus')));
      await tester.pump();
      expect(s.volumeLimitFor('qf:K706'), 21);
      await tester.tap(find.byKey(const Key('sound.limit.none')));
      await tester.pump();
      expect(s.volumeLimitFor('qf:K706'), isNull);
      expect(shown(), 'No limit');
      c.dispose();
    });

    testWidgets('a unit without sound settings', (tester) async {
      final c = await mount(tester);
      expect(find.byKey(const Key('sound.none')), findsOneWidget);
      c.dispose();
    });

    group('entry points', () {
      Future<DashController> dash(WidgetTester tester, String app,
          {bool withSound = true}) async {
        final s = DashSettings.memory();
        return pumpDash(
            tester,
            controllerFor(FakeBackend(values: parked()),
                app: app,
                settings: s,
                sound: withSound
                    ? SoundSync(SimHeadUnitAudio(), s, reapplyAfter: const [])
                    : null));
      }

      testWidgets('Media › Sound', (tester) async {
        final c = await dash(tester, 'builtin.media');
        await tester.tap(find.byKey(const Key('media.sound')));
        await tester.pump();
        expect(c.currentApp, kSoundAppId);
        expect(find.byType(SoundPane), findsOneWidget);
        c.dispose();
      });

      testWidgets('Apps › Sound', (tester) async {
        final c = await dash(tester, 'builtin.apps');
        // Sound is the last built-in, below the fold of the Apps grid.
        await tester
            .ensureVisible(find.byKey(const Key('apps.open.$kSoundAppId')));
        await tester.pump();
        await tester.tap(find.byKey(const Key('apps.open.$kSoundAppId')));
        await tester.pump();
        expect(c.currentApp, kSoundAppId);
        c.dispose();
      });

      testWidgets('Settings › Sound opens the app', (tester) async {
        final c = await dash(tester, 'builtin.settings');
        final entry = find.byKey(const Key('settings.page.sound'));
        await tester.ensureVisible(entry);
        await tester.pump();
        expect(
            tester
                .widget<Text>(
                    find.byKey(const Key('settings.page.sound.value')))
                .data,
            'Flat');
        await tester.tap(entry);
        await tester.pump();
        expect(c.currentApp, kSoundAppId);
        expect(find.byType(SettingsPane), findsNothing);
        c.dispose();
      });

      testWidgets('hidden everywhere without audio()', (tester) async {
        final c = await dash(tester, 'builtin.media', withSound: false);
        expect(find.byKey(const Key('media.sound')), findsNothing);
        // Opened anyway (nothing links to it): it says there is nothing.
        c.open(kSoundAppId);
        await tester.pump();
        expect(find.byKey(const Key('sound.none')), findsOneWidget);
        c.open('builtin.apps');
        await tester.pump();
        expect(find.byKey(const Key('apps.open.$kSoundAppId')), findsNothing);
        c.openSettings();
        await tester.pump();
        expect(find.byKey(const Key('settings.page.sound')), findsNothing);
        c.dispose();
      });
    });

    for (final night in [false, true]) {
      final mode = night ? 'night' : 'day';
      testWidgets('golden sound app ($mode)', (tester) async {
        final s = DashSettings.memory(
            theme: night ? ThemeChoice.auto : ThemeChoice.day,
            sound: SoundProfile.flat
                .withPreset(kSoundPresets[1])
                .copyWith(balance: -2 / 12, fader: 3 / 12));
        final c = await pumpDash(
            tester,
            controllerFor(FakeBackend(values: parked(lights: night)),
                app: kSoundAppId,
                settings: s,
                sound: SoundSync(SimHeadUnitAudio(), s,
                    reapplyAfter: const [], clock: () => kNow)
                  ..start()));
        await tester.pump();
        // The whole app at 1280x720: the Sound pane has nothing to scroll.
        expect(
            find.descendant(
                of: find.byType(SoundPane), matching: find.byType(Scrollable)),
            findsNothing);
        expect(tester.takeException(), isNull);
        await expectLater(find.byType(MaterialApp),
            matchesGoldenFile('goldens/sound_app_$mode.png'));
        c.dispose();
      });

      testWidgets('golden sound app wide ($mode)', (tester) async {
        final s = DashSettings.memory(
            sound: SoundProfile.flat.withPreset(kSoundPresets[4]));
        final c = await mount(tester,
            settings: s,
            night: night,
            pane: const Size(1000, 636),
            sound: SoundSync(SimHeadUnitAudio(), s,
                reapplyAfter: const [], clock: () => kNow)
              ..start());
        await tester.pump();
        await expectLater(find.byType(MaterialApp),
            matchesGoldenFile('goldens/sound_app_wide_$mode.png'));
        c.dispose();
      });
    }
  });
}
