// Rules between fields, after the JSON shape is known to be right.
import 'setup.dart';

/// One broken rule. [path] uses the JSON field names.
class SetupIssue {
  const SetupIssue(this.path, this.message);
  final String path;
  final String message;
  @override
  String toString() => '$path: $message';
  @override
  bool operator ==(Object other) =>
      other is SetupIssue && other.path == path && other.message == message;
  @override
  int get hashCode => Object.hash(path, message);
}

/// The Espressif USB vendor: the relay box and its ROM loader. Never a
/// controller cable, whether or not a relay box is set up, so a pinned
/// cable can never point the controller link at the box.
const int kReservedUsbVendor = 0x303A;

/// The one pack id v1 allows.
const String kMainPackId = 'main';

/// Every rule [setup] breaks; empty means valid.
List<SetupIssue> validateSetup(CartSetup setup) {
  final issues = <SetupIssue>[];
  void range(String path, num v, num lo, num hi, String unit) {
    if (!v.isFinite || v < lo || v > hi) {
      issues.add(SetupIssue(path, 'must be $lo to $hi$unit'));
    }
  }

  final p = setup.pack;
  // v1 has one traction pack, and it is always "main": later versions with
  // more packs migrate from that key.
  if (p.id != kMainPackId) {
    issues.add(const SetupIssue(r'$.pack.id', 'v1 has one pack: "main"'));
  }
  if (p.label.trim().isEmpty) {
    issues.add(const SetupIssue(r'$.pack.label', 'must not be empty'));
  }
  range(r'$.pack.nominalV', p.nominalV, 6, 150, ' V');
  range(r'$.pack.ratedAh', p.ratedAh, 1, 2000, ' Ah');
  range(r'$.pack.usableFraction', p.usableFraction, .05, 1, '');
  range(r'$.pack.defaultWhPerMile', p.defaultWhPerMile, 10, 2000, ' Wh/mi');
  if (p.seriesCells case final n?) range(r'$.pack.seriesCells', n, 1, 200, '');

  void bound(String path, String? pack) {
    if (pack != null && pack != p.id) {
      issues.add(SetupIssue(path, 'no pack "$pack" on this cart'));
    }
  }

  bound(r'$.controller.pack', setup.controller.pack);
  bound(r'$.charger.pack', setup.charger.pack);
  bound(r'$.monitor.pack', setup.monitor.pack);

  if (setup.controller.cable case UsbCable(:final vid, :final pid)) {
    if (vid < 0 || vid > 0xFFFF || pid < 0 || pid > 0xFFFF) {
      issues.add(
          const SetupIssue(r'$.controller.cable', 'USB ids are 0000 to FFFF'));
    } else if (vid == kReservedUsbVendor) {
      issues.add(const SetupIssue(r'$.controller.cable',
          'the relay box (and its loader) is never a controller cable'));
    }
  }

  // Optional text is absent or non-blank: the parser refuses "" (and a
  // blank would show as an empty row), so the model must too.
  void text(String path, String? v) {
    if (v != null && v.trim().isEmpty) {
      issues.add(SetupIssue(path, 'must not be blank'));
    }
  }

  if (setup.controller.cable case UsbCable(:final product, :final serial)) {
    text(r'$.controller.cable.product', product);
    text(r'$.controller.cable.serial', serial);
  }
  text(r'$.charger.ble.id', setup.charger.bleId);
  text(r'$.charger.ble.name', setup.charger.bleName);
  text(r'$.monitor.driver', setup.monitor.driver);
  text(r'$.monitor.device', setup.monitor.device);

  // "None" carries nothing, and every fitted device names its pack. The
  // constructors cannot enforce this in a release build, so this is the
  // one gate, in debug and release alike.
  final c = setup.charger;
  if (c.kind == ChargerKind.none &&
      (c.pack != null || c.bleId != null || c.bleName != null)) {
    issues.add(const SetupIssue(r'$.charger', '"none" carries no fields'));
  }
  if (c.kind != ChargerKind.none && c.pack == null) {
    issues.add(const SetupIssue(r'$.charger.pack', 'must name the pack'));
  }
  final m = setup.monitor;
  if (m.kind == MonitorKind.none &&
      (m.pack != null || m.driver != null || m.device != null)) {
    issues.add(const SetupIssue(r'$.monitor', '"none" carries no fields'));
  }
  if (m.kind != MonitorKind.none && m.pack == null) {
    issues.add(const SetupIssue(r'$.monitor.pack', 'must name the pack'));
  }

  if (setup.charger.kind != ChargerKind.lester &&
      (setup.charger.bleId != null || setup.charger.bleName != null)) {
    issues.add(const SetupIssue(
        r'$.charger.ble', 'only a Lester charger has a Bluetooth device'));
  }
  if (setup.charger.bleId == null && setup.charger.bleName != null) {
    issues.add(const SetupIssue(r'$.charger.ble', 'a name needs a device id'));
  }

  if (setup.charger.kind == ChargerKind.bmsManaged &&
      (setup.monitor.kind != MonitorKind.bms ||
          setup.monitor.pack != setup.charger.pack)) {
    issues.add(const SetupIssue(r'$.charger.kind',
        'a BMS-managed charger needs a BMS monitor on the same pack'));
  }
  return issues;
}
