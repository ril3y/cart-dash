import 'dart:io';

import 'package:cart_core/cart_core.dart' show SourceConfig;
import 'package:cart_log/cart_log.dart';
import 'package:cart_log/sqlite.dart';
import 'package:cart_setup/cart_setup.dart';
import 'package:flutter/foundation.dart';

import '../cart_profile.dart';
import '../log/cart_setup_defaults.dart';
import '../log/session_log.dart';
import '../trip/trip_tracker.dart';
import 'setup_compatibility.dart';
import 'setup_profile.dart';

/// [storageIssue] is set when the dash is using the legacy profile and a
/// temporary log. The Apply operation requires durable storage.
typedef CartStartup = ({
  String? support,
  String? storageIssue,
  CartSetup setup,
  int? activeSetupRevision,
  CartProfile profile,
  SessionLog log,
  TripTracker trip,
});

Future<CartStartup> prepareCartStartup({
  required Future<Directory> Function() supportDirectory,
  required Map<String, Object?> bundled,
  required CartProfile bundledProfile,
  required SourceConfig sources,
  required LegacySettings settings,
  required Future<LegacyLogState> Function() readLegacy,
  AccWiring defaultAccWiring = AccWiring.unknown,
  Duration busyWait = defaultBusyWait,
  bool Function()? clockConfirmed,
  void Function(LeasedLogStore)? attachWatering,
}) async {
  String? support;
  SqliteLogStore? store;
  try {
    final dir = await supportDirectory();
    await dir.create(recursive: true);
    // Directory enumeration must succeed before an absent file can be
    // treated as a first launch and its preferences read for adoption.
    final published = '${dir.path}/$cartLogFile';
    final existing = dir.listSync(followLinks: false).any(
        (e) => e.uri.normalizePath() == File(published).uri.normalizePath());
    support = dir.path;
    final legacy = existing ? null : await readLegacy();
    store = openCartLog(support,
        busyWait: busyWait,
        requireReadableLegacy: true,
        readLegacy: () => legacy ?? const LegacyLogState()).store;
    final durable = store;
    return durable.duringStartup<CartStartup>(() {
      final setup = loadCartSetup(durable, bundled, settings,
          defaultAccWiring: defaultAccWiring);
      final activeSetupRevision = durable.committedSetup()!.rev;
      final reason = setupCompositionIssue(setup);
      if (reason != null) throw SetupBlocked(reason);
      final profile = cartProfileForSetup(bundledProfile, setup);
      final sign = durable.packEpochs().first.calibration?['currentSign'];
      if (sign != CurrentSign.chargePositive.name &&
          sign != CurrentSign.dischargePositive.name) {
        throw const SetupBlocked(
            'The original pack current calibration is missing or unreadable.');
      }
      final log = SessionLog(durable,
          invertPackCurrent: sign == CurrentSign.chargePositive.name,
          clockConfirmed: clockConfirmed);
      TripTracker? trip;
      try {
        trip = TripTracker.load(log.writer, tripConfigFor(profile));
        attachWatering?.call(log.writer);
        return (
          support: support,
          storageIssue: null,
          activeSetupRevision: activeSetupRevision,
          setup: setup,
          profile: profile,
          log: log,
          trip: trip,
        );
      } on Object {
        trip?.dispose();
        log.dispose(closeStore: false);
        rethrow;
      }
    });
  } on Object catch (e) {
    store?.close();
    var reason = e.toString();
    debugPrint(
        'cart_log: using the legacy profile and a temporary log ($reason)');
    final memory = MemoryLogStore();
    final log = SessionLog(memory,
        invertPackCurrent: bundledProfile.invertPackCurrent,
        clockConfirmed: clockConfirmed);
    final trip = TripTracker.load(log.writer, tripConfigFor(bundledProfile));
    try {
      attachWatering?.call(log.writer);
    } on Object catch (error) {
      reason = '$reason. Temporary watering history could not attach: $error';
    }
    CartSetup setup;
    try {
      // The durable owner choice could be Unknown or Constant. Only a
      // verified setup can enable key-following ACC.
      setup = loadCartSetup(memory, bundled, settings);
    } on Object {
      // A malformed legacy field may have been the initial failure. Keep
      // the already parsed cart profile for runtime and for its readouts.
      final pack = bundledProfile.battery;
      String? present(String? value) =>
          value == null || value.trim().isEmpty ? null : value;
      setup = setupFromLegacy(
              {
            'limits': {'invertPackCurrent': bundledProfile.invertPackCurrent},
            'battery': {
              'chemistry': pack.chemistry.name,
              'nominalV': pack.nominalV,
              'ratedAh': pack.ratedAh,
              'usableFraction': pack.usableFraction,
              'defaultWhPerMile': pack.defaultWhPerMile,
              'monitor': {
                'kind': pack.monitor.kind,
                'driver': pack.monitor.driver,
                'id': pack.monitor.id,
              },
            },
          },
              LegacySettings(
                  relayMode: settings.relayMode,
                  relayBound: settings.relayBound,
                  chargerId: present(settings.chargerId),
                  chargerName: present(settings.chargerName)))
          .setup;
    }
    return (
      support: support,
      storageIssue: reason,
      activeSetupRevision: null,
      setup: setup,
      profile: bundledProfile,
      log: log,
      trip: trip,
    );
  }
}
