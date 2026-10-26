// Settings › Sound (docs/specs/head-unit-audio-eq.md): the hardware-neutral
// profile, the QF generic-path translation (curve → 16 MCU nibbles, the
// 0x80 / 0x81 frames, checked against frames seen on the K706), the
// whitelist, the QF branch from the identity, persistence, SoundSync and
// the page. Nothing here talks to a head unit.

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
import 'package:cart_dash/src/settings.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'helpers.dart';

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
      final p = SoundProfile(curveDb: [20, -20], balance: 3, fader: -2);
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

    test('off and flat by default; profile and switch persist', () async {
      final prefs = SharedPreferencesAsync();
      final s =
          await DashSettings.load(prefs, defaultColor: const Color(0xFFFFFFFF));
      expect(s.soundControl, isFalse);
      expect(s.soundProfile, SoundProfile.flat);
      final p = SoundProfile.flat
          .withPreset(kSoundPresets[3])
          .copyWith(balance: -.25, fader: .5, loudness: true);
      s.soundProfile = p;
      s.soundControl = true;
      await Future<void>.delayed(Duration.zero);
      final again =
          await DashSettings.load(prefs, defaultColor: const Color(0xFFFFFFFF));
      expect(again.soundControl, isTrue);
      expect(again.soundProfile, p);
    });

    test('an unreadable profile falls back to flat', () {
      expect(SoundProfile.fromJson('x'), SoundProfile.flat);
      expect(SoundProfile.fromJson({'curveDb': 'no', 'balance': 'x'}),
          SoundProfile.flat);
    });
  });

  group('SoundSync', () {
    testWidgets('sends nothing while off; on, edits, re-apply', (tester) async {
      final s = DashSettings.memory();
      final audio = SimHeadUnitAudio();
      final sync = SoundSync(audio, s)..start();
      s.soundProfile = s.soundProfile.copyWith(balance: .5);
      await tester.pump(const Duration(seconds: 61));
      expect(audio.applied, isEmpty, reason: 'off: never sent');

      s.soundControl = true;
      await tester.pump();
      expect(audio.applied.single.$2, isTrue, reason: 'turning on forces');

      for (var i = 1; i <= 5; i++) {
        s.soundProfile = s.soundProfile.copyWith(fader: i / 12);
        await tester.pump(const Duration(milliseconds: 20));
      }
      await tester.pump(const Duration(milliseconds: 300));
      expect(audio.applied.length, inInclusiveRange(2, 3),
          reason: 'throttled, not one send per edit');
      expect(audio.applied.last.$1.fader, 5 / 12, reason: 'last edit goes out');
      expect(sync.lastError, isNull);
      expect(sync.lastSentAt, isNotNull);

      final n = audio.applied.length;
      s.soundControl = false;
      s.soundProfile = s.soundProfile.copyWith(fader: 0);
      await sync.reapply();
      await tester.pump(const Duration(seconds: 1));
      expect(audio.applied.length, n, reason: 'off again: nothing');
      s.soundControl = true;
      await tester.pump();
      await sync.reapply();
      expect(audio.applied.last.$2, isTrue);
      sync.dispose();
    });

    testWidgets('start sends now and at 20 s and 60 s when on', (tester) async {
      final s = DashSettings.memory(soundControl: true);
      final audio = SimHeadUnitAudio();
      final sync = SoundSync(audio, s)..start();
      await tester.pump();
      expect(audio.applied.length, 1);
      await tester.pump(const Duration(seconds: 20));
      expect(audio.applied.length, 2);
      await tester.pump(const Duration(seconds: 40));
      expect(audio.applied.length, 3);
      expect(audio.applied.every((a) => a.$2), isTrue);
      audio.failWith = 'unreachable';
      await sync.reapply();
      expect(sync.lastError, 'unreachable');
      sync.dispose();
    });
  });

  group('Sound page', () {
    Future<DashController> mount(WidgetTester tester,
        {SoundSync? sound, DashSettings? settings, bool night = false}) async {
      final c = controllerFor(FakeBackend(values: parked()),
          settings: settings, sound: sound);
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
                home: Scaffold(
                    body: Align(
                        alignment: Alignment.topLeft,
                        child: SizedBox(
                            width: 512,
                            height: 700,
                            child: SoundPage(onBack: () {}))))),
          ),
        ),
      ));
      await tester.pump();
      return c;
    }

    /// The page's list to its end (or top); the EQ and the pad take drags
    /// themselves, so the test moves the list directly.
    Future<void> jump(WidgetTester t, {required bool top}) async {
      final pos =
          t.state<ScrollableState>(find.byType(Scrollable).last).position;
      pos.jumpTo(top ? 0 : pos.maxScrollExtent);
      await t.pump();
    }

    String status(WidgetTester t) =>
        t.widget<Text>(find.byKey(const Key('sound.status'))).data!;

    testWidgets('off: saved, not sent; Re-apply disabled', (tester) async {
      final s = DashSettings.memory();
      final audio = SimHeadUnitAudio();
      final c = await mount(tester, settings: s, sound: SoundSync(audio, s));
      expect(status(tester), startsWith('Off'));
      expect(find.textContaining('out-of-date'), findsOneWidget);
      expect(find.textContaining('16 bands in 2 dB steps', skipOffstage: false),
          findsOneWidget);
      expect(
          tester
              .widget<FilledButton>(find.byKey(const Key('sound.reapply')))
              .onPressed,
          isNull);
      await tester.tap(find.byKey(const Key('sound.preset.Bass+')));
      await tester.pump();
      expect(s.soundProfile.preset, 'Bass+');
      expect(audio.applied, isEmpty);
      expect(tester.takeException(), isNull);
      c.dispose();
    });

    testWidgets('on: sends, presets, EQ drag, pad, loudness, re-apply',
        (tester) async {
      final s = DashSettings.memory();
      final audio = SimHeadUnitAudio();
      final sync = SoundSync(audio, s)..start();
      final c = await mount(tester, settings: s, sound: sync, night: true);
      await tester.tap(find.byKey(const Key('sound.control')));
      await tester.pump();
      expect(s.soundControl, isTrue);
      expect(audio.applied.length, 1);
      expect(status(tester), startsWith('Sent at'));

      await tester.tap(find.byKey(const Key('sound.preset.Voice')));
      await tester.pump(const Duration(milliseconds: 200));
      expect(audio.applied.last.$1.preset, 'Voice');

      // Drag the 31.5 Hz handle up to the top: Custom, +12 there.
      final eq = tester.getRect(find.byKey(const Key('sound.eq')));
      final g = await tester.startGesture(Offset(eq.left + 75, eq.top + 110));
      await g.moveTo(Offset(eq.left + 75, eq.top + 5));
      await g.up();
      await tester.pump(const Duration(milliseconds: 200));
      expect(s.soundProfile.curveDb.first, 12);
      expect(s.soundProfile.preset, kCustomPreset);
      expect(find.byKey(const Key('sound.preset.Custom')), findsOneWidget);

      await jump(tester, top: false);
      final pad = tester.getRect(find.byKey(const Key('sound.pad')));
      await tester.tapAt(pad.topRight + const Offset(-18, 18));
      await tester.pump(const Duration(milliseconds: 200));
      expect((s.soundProfile.balance, s.soundProfile.fader), (1.0, 1.0));
      await tester.tap(find.byKey(const Key('sound.centre')));
      await tester.pump(const Duration(milliseconds: 200));
      expect((s.soundProfile.balance, s.soundProfile.fader), (0.0, 0.0));

      await jump(tester, top: false);
      await tester.tap(find.byKey(const Key('sound.loudness')));
      await tester.pump(const Duration(milliseconds: 200));
      expect(audio.applied.last.$1.loudness, isTrue);

      final n = audio.applied.length;
      await jump(tester, top: true);
      await tester.tap(find.byKey(const Key('sound.reapply')));
      await tester.pump();
      expect(audio.applied.length, n + 1);
      expect(audio.applied.last.$2, isTrue);
      expect(tester.takeException(), isNull);
      c.dispose(); // disposes the SoundSync too
    });

    testWidgets('a unit without sound settings', (tester) async {
      final c = await mount(tester);
      expect(find.byKey(const Key('sound.none')), findsOneWidget);
      c.dispose();
    });

    testWidgets('Settings lists Sound only when the unit has it',
        (tester) async {
      final s = DashSettings.memory();
      final c = await pumpDash(
          tester,
          controllerFor(FakeBackend(values: parked()),
              app: 'builtin.settings', settings: s));
      expect(find.byKey(const Key('settings.page.sound')), findsNothing);
      c.dispose();
    });

    testWidgets('Settings › Sound opens the page', (tester) async {
      final s = DashSettings.memory();
      final c = await pumpDash(
          tester,
          controllerFor(FakeBackend(values: parked()),
              app: 'builtin.settings',
              settings: s,
              sound: SoundSync(SimHeadUnitAudio(), s)));
      final entry = find.byKey(const Key('settings.page.sound'));
      await tester.ensureVisible(entry);
      expect(
          tester
              .widget<Text>(find.byKey(const Key('settings.page.sound.value')))
              .data,
          'Head unit\'s own');
      await tester.tap(entry);
      await tester.pump();
      expect(find.byType(SoundPage), findsOneWidget);
      expect(find.byType(SettingsPane), findsOneWidget);
      c.dispose();
    });
  });
}
