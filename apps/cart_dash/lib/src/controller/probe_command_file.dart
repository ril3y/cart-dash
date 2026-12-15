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
///   connection's unpredictable token and the service's operation
///   generation ([DriveModeService.operationGeneration]), for the operator
///   to name.
/// - `probe_test.arm` (operator): `{"token", "generation", "at": epochMs}`.
/// - `probe_cmd.json` (operator): `{"id", "op": "probe"|"restore"|
///   "offset-on"|"offset-off" (the pedal offset, section 14),
///   "token", "generation", "at": epochMs}`.
/// - `probe_test.log` (app): one JSON line per outcome, by command id.
///   A command's step evidence is buffered in memory while it runs (no
///   disk I/O near a dispatch) and written when it returns, each step with
///   its own wall and monotonic time; a crash mid-operation can leave only
///   the `accepted` line.
///
/// A command runs once, now, or never:
/// - Arm and command files present at startup are discarded.
/// - Both files are deleted BEFORE anything runs; if either can't be
///   deleted, nothing runs (and the fault blocks further commands).
/// - The command's id is reserved first, before any other check: a
///   refused id never runs later.
/// - Refused unless: both parse; both name the current token and the
///   current operation generation (any refresh, mode change or command
///   since, even one that started and ended between polls, changes it);
///   the arming is at most [armFor] old and not newer than the command;
///   the command is at most [commandFor] old, not in the future, and newer
///   than the app start; its id has not been seen in this run. The service
///   checks the token and generation again as it starts.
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
  int? _publishedGen;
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
    final m = _modes();
    final t = m.sessionToken, g = m.operationGeneration;
    if (t == _published && g == _publishedGen) return;
    _published = t;
    _publishedGen = g;
    try {
      session.writeAsStringSync(jsonEncode({
        'token': t,
        'generation': g,
        'at': _now().millisecondsSinceEpoch,
      }));
    } on Object catch (e) {
      debugPrint('probe test: could not publish the session ($e)');
    }
  }

  Future<void> _handle() async {
    // Read each file on its own, then consume both before anything else;
    // fail closed.
    String? cmdText, armText, unreadable;
    try {
      cmdText = command.readAsStringSync();
    } on Object catch (e) {
      unreadable = 'the command is unreadable ($e)';
    }
    try {
      if (arm.existsSync()) armText = arm.readAsStringSync();
    } on Object catch (e) {
      unreadable ??= 'the arming is unreadable ($e)';
    }
    try {
      _delete(command);
      if (arm.existsSync()) _delete(arm);
    } on Object catch (e) {
      _fault = 'could not consume the command files ($e)';
      _record(_idOf(cmdText), null, 'fault', _fault!);
      return;
    }
    // Reserve the id before any other check: a refused id never runs.
    final idText = _idOf(cmdText);
    if (idText != null) {
      if (_seen.contains(idText)) {
        _record(idText, null, 'refused', 'duplicate id');
        return;
      }
      _seen.add(idText);
    }
    if (unreadable != null) {
      _record(idText, null, 'refused', unreadable);
      return;
    }
    Map<String, Object?> cmd;
    try {
      cmd = (jsonDecode(cmdText!) as Map).cast<String, Object?>();
    } on Object {
      _record(idText, null, 'refused', 'malformed command');
      return;
    }
    final op = cmd['op'];
    final opText = op is String ? op : null;
    Map<String, Object?>? armed;
    if (armText != null) {
      try {
        armed = (jsonDecode(armText) as Map).cast<String, Object?>();
      } on Object {
        _record(idText, opText, 'refused', 'malformed arming');
        return;
      }
    }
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
    final gen = cmd['generation']! as int;
    final r = switch (opText) {
      'offset-on' =>
        await modes.pedalOffsetCommand(token, on: true, generation: gen),
      'offset-off' =>
        await modes.pedalOffsetCommand(token, on: false, generation: gen),
      _ => await modes.probeCommand(token,
          toProbe: opText == 'probe', generation: gen),
    };
    if (!r.started) {
      _record(idText, opText, 'refused', 'not started: ${r.reason}',
          token: token);
      return;
    }
    var ok = true;
    for (final e in r.evidence) {
      ok &= _record(idText, opText, 'evidence', null, token: token, data: e);
    }
    ok &= _record(idText, opText, 'completed', _describe(r.state),
        token: token,
        data: {'framesSent': r.framesSent, 'framesUnknown': r.framesUnknown});
    if (!ok) _fault = 'the evidence log could not be written in full';
  }

  String? _refusal(Map<String, Object?> cmd, Map<String, Object?>? armed,
      String? id, String? op) {
    if (_fault != null) return 'blocked by a fault: $_fault';
    if (id == null || id.isEmpty) return 'no id';
    if (!const {'probe', 'restore', 'offset-on', 'offset-off'}.contains(op)) {
      return 'unknown op';
    }
    if (armed == null) return 'not armed';
    final token = _modes().sessionToken;
    if (token == null) return 'no controller connection';
    if (cmd['token'] != token) return 'the command names another connection';
    if (armed['token'] != token) return 'the arming names another connection';
    final gen = _modes().operationGeneration;
    if (cmd['generation'] is! int || armed['generation'] is! int) {
      return 'no operation generation';
    }
    if (cmd['generation'] != gen || armed['generation'] != gen) {
      return 'another operation ran since it was made';
    }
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
