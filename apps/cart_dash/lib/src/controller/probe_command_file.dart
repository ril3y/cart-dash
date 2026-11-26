import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cart_core/cart_core.dart';
import 'package:flutter/foundation.dart';

/// The parked-test probe's one-shot operator command (design section 13).
/// Built in only with `--dart-define=CARTDASH_CONTROLLER_WRITES=true` and
/// `--dart-define=CARTDASH_PROBE_TEST=true`; never reachable from the UI.
///
/// Files under app support:
/// - `probe_test.session` (written by the app): the current controller
///   connection's unpredictable token, for the operator to name.
/// - `probe_test.arm` (operator): `{"token": ..., "at": epochMs}`.
/// - `probe_cmd.json` (operator): `{"id": ..., "op": "probe"|"restore",
///   "token": ..., "at": epochMs}`.
/// - `probe_test.log` (app): one JSON line per outcome, by command id.
///
/// A command runs once, now, or never:
/// - Arm and command files present at startup are discarded.
/// - Both files are deleted BEFORE anything runs; if either can't be
///   deleted, nothing runs (and the fault blocks further commands).
/// - Refused unless: both parse; both name the current token; the arming
///   is at most [armFor] old and not newer than the command; the command is
///   at most [commandFor] old, not in the future, and newer than the app
///   start; its id has not been seen in this run.
/// - A refused command is never retried or kept waiting for the cart to
///   become eligible; every command needs a fresh arming (the previous one
///   was consumed); nothing survives a reconnect, restart or key cycle
///   (the token changes).
class ProbeCommandFile {
  ProbeCommandFile(
    this.dir,
    this._modes, {
    this.armFor = const Duration(minutes: 10),
    this.commandFor = const Duration(seconds: 30),
    this.startWithin = const Duration(seconds: 2),
    DateTime Function()? clock,
    Duration Function()? monotonic,
    void Function(File f)? delete,
  })  : _now = clock ?? DateTime.now,
        _mono = monotonic ?? _stopwatch(),
        _delete = delete ?? ((f) => f.deleteSync()),
        session = File('$dir/probe_test.session'),
        arm = File('$dir/probe_test.arm'),
        command = File('$dir/probe_cmd.json'),
        log = File('$dir/probe_test.log') {
    _startedAt = _now();
    for (final f in [arm, command]) {
      if (f.existsSync()) {
        try {
          _delete(f);
          _record(null, null, 'discarded', 'present at startup: ${f.path}');
        } on Object catch (e) {
          _fault = 'could not discard ${f.path} at startup ($e)';
          _record(null, null, 'fault', _fault!);
        }
      }
    }
  }

  final String dir;
  final DriveModeService Function() _modes;
  final Duration armFor, commandFor, startWithin;
  final DateTime Function() _now;
  final Duration Function() _mono;
  final void Function(File f) _delete;
  final File session, arm, command, log;
  late final DateTime _startedAt;
  final _seen = <String>{};
  String? _published;
  String? _fault;
  bool _running = false;
  Timer? _timer;

  static Duration Function() _stopwatch() {
    final sw = Stopwatch()..start();
    return () => sw.elapsed;
  }

  /// Polls once a second (production).
  static ProbeCommandFile attach(
      String dir, DriveModeService Function() modes) {
    final f = ProbeCommandFile(dir, modes);
    f._timer = Timer.periodic(const Duration(seconds: 1), (_) => f.poll());
    return f;
  }

  void dispose() => _timer?.cancel();

  /// When the last command's operation ended: anything made before then
  /// (arming or command) was made while it ran and is refused.
  DateTime? _lastOpEnd;

  /// Publishes the token and handles a command if one is there. A command
  /// that arrives while one runs (here or anywhere in the service) is
  /// consumed and refused at once: nothing is ever left pending.
  Future<void> poll() async {
    _publish();
    if (!command.existsSync()) return;
    if (_running || _modes().busy) {
      await _consumeAndRefuse('busy: another operation is running');
      return;
    }
    _running = true;
    try {
      await _handle();
    } finally {
      _running = false;
    }
  }

  Future<void> _consumeAndRefuse(String why) async {
    String? text;
    try {
      text = command.readAsStringSync();
    } on Object {
      text = null;
    }
    try {
      _delete(command);
      if (arm.existsSync()) _delete(arm);
    } on Object catch (e) {
      _fault = 'could not consume the command files ($e)';
      _record(null, null, 'fault', _fault!);
      return;
    }
    final id = _idOf(text);
    if (id != null) _seen.add(id);
    _record(id, null, 'refused', why);
  }

  static String? _idOf(String? text) {
    if (text == null) return null;
    try {
      final j = jsonDecode(text);
      final id = j is Map ? j['id'] : null;
      return id is String && id.isNotEmpty ? id : null;
    } on Object {
      return null;
    }
  }

  void _publish() {
    final t = _modes().sessionToken;
    if (t == _published) return;
    _published = t;
    try {
      session.writeAsStringSync(jsonEncode({
        'token': t,
        'at': _now().millisecondsSinceEpoch,
      }));
    } on Object catch (e) {
      debugPrint('probe test: could not publish the session ($e)');
    }
  }

  Future<void> _handle() async {
    // Read, then consume both files before anything else; fail closed.
    String? armText, cmdText;
    try {
      cmdText = command.readAsStringSync();
      if (arm.existsSync()) armText = arm.readAsStringSync();
    } on Object catch (e) {
      cmdText = null;
      _record(null, null, 'refused', 'unreadable ($e)');
    }
    try {
      _delete(command);
      if (arm.existsSync()) _delete(arm);
    } on Object catch (e) {
      _fault = 'could not consume the command files ($e)';
      _record(null, null, 'fault', _fault!);
      return;
    }
    if (cmdText == null) return;
    Map<String, Object?>? cmd, armed;
    try {
      cmd = (jsonDecode(cmdText) as Map).cast<String, Object?>();
      if (armText != null) {
        armed = (jsonDecode(armText) as Map).cast<String, Object?>();
      }
    } on Object {
      _record(null, null, 'refused', 'malformed');
      return;
    }
    final id = cmd['id'], op = cmd['op'];
    final idText = id is String && id.isNotEmpty ? id : null;
    final opText = op is String ? op : null;
    // An id is reserved the moment it is seen: a refused id never runs
    // later (a retry needs a new id and a new arming).
    if (idText != null && _seen.contains(idText)) {
      _record(idText, opText, 'refused', 'duplicate id');
      return;
    }
    if (idText != null) _seen.add(idText);
    final why = _refusal(cmd, armed, idText, opText);
    if (why != null) {
      _record(idText, opText, 'refused', why);
      return;
    }
    final token = cmd['token']! as String;
    final accepted = _mono();
    if (!_record(idText, opText, 'accepted', null, token: token)) {
      _fault = 'the evidence log cannot be written';
      return; // no write without retained evidence
    }
    final modes = _modes();
    if (_mono() - accepted > startWithin || modes.busy) {
      _record(idText, opText, 'refused', 'did not start (busy or late)',
          token: token);
      return;
    }
    final r = await modes.probeCommand(token, toProbe: opText == 'probe');
    _lastOpEnd = _now();
    if (!r.started) {
      _record(idText, opText, 'refused', 'service busy: not started',
          token: token);
      return;
    }
    var ok = true;
    for (final e in r.evidence) {
      ok &= _record(idText, opText, 'evidence', null, token: token, data: e);
    }
    ok &= _record(idText, opText, 'completed', _describe(r.state),
        token: token, data: {'frames': r.frames});
    if (!ok) _fault = 'the evidence log could not be written in full';
  }

  String? _refusal(Map<String, Object?> cmd, Map<String, Object?>? armed,
      String? id, String? op) {
    if (_fault != null) return 'blocked by a fault: $_fault';
    if (id == null || id.isEmpty) return 'no id';
    if (op != 'probe' && op != 'restore') return 'unknown op';
    if (armed == null) return 'not armed';
    final token = _modes().sessionToken;
    if (token == null) return 'no controller connection';
    if (cmd['token'] != token) return 'the command names another connection';
    if (armed['token'] != token) return 'the arming names another connection';
    final now = _now().millisecondsSinceEpoch;
    final at = cmd['at'], armAt = armed['at'];
    if (at is! int || armAt is! int) return 'no timestamp';
    if (at > now || armAt > now) return 'timestamp in the future';
    if (at < _startedAt.millisecondsSinceEpoch ||
        armAt < _startedAt.millisecondsSinceEpoch) {
      return 'made before this app started';
    }
    if (now - at > commandFor.inMilliseconds) return 'command expired';
    if (now - armAt > armFor.inMilliseconds) return 'arming expired';
    if (armAt > at) return 'armed after the command';
    final end = _lastOpEnd?.millisecondsSinceEpoch;
    if (end != null && (at < end || armAt < end)) {
      return 'made while another command was running';
    }
    return null;
  }

  static String _describe(DriveModeState s) => switch (s) {
        DriveModeVerified(:final mode, :final note) =>
          'verified ${mode.name}${note == null ? '' : ': $note'}',
        DriveModeProbe(:final note) =>
          'probe verified${note == null ? '' : ': $note'}',
        DriveModeUnavailable(:final reason) => 'unavailable: $reason',
        DriveModeUnknownTune(:final vector) => 'unknown tune $vector',
        DriveModeMixed(:final reason) => 'MIXED: $reason',
        DriveModeApplying(:final label) => 'still applying $label',
      };

  /// One retained log line; false (and a debug line) if it could not be
  /// written.
  bool _record(String? id, String? op, String outcome, String? detail,
      {String? token, Map<String, Object?>? data}) {
    final line = jsonEncode({
      't': _now().toIso8601String(),
      'id': id,
      'op': op,
      'outcome': outcome,
      if (token != null) 'session': token,
      'detail': detail,
      if (data != null) 'data': data,
    });
    debugPrint('probe test: $line');
    try {
      log.writeAsStringSync('$line\n', mode: FileMode.append, flush: true);
      return true;
    } on Object {
      return false;
    }
  }
}
