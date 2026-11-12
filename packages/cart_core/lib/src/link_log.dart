/// A low-rate log of the controller link's reconnect loop: each change of
/// state or reason at once; the same outcome again only as a periodic
/// "still ..." line with the number of attempts, every [repeatEvery]
/// ([quietEvery] for the expected states: `off`, key off, and `none`, no
/// cable). So a link stuck in `lost` for minutes says so in logcat, and a
/// cart parked with the key off adds a line every ten minutes.
class LinkLog {
  LinkLog(this._sink,
      {DateTime Function()? clock,
      this.repeatEvery = const Duration(minutes: 1),
      this.quietEvery = const Duration(minutes: 10)})
      : _now = clock ?? DateTime.now;

  final void Function(String line) _sink;
  final DateTime Function() _now;
  final Duration repeatEvery;
  final Duration quietEvery;

  String? _state, _reason;
  DateTime? _since, _loggedAt;
  int _repeats = 0;

  /// One attempt's outcome: the `ctrl.link` state it left and why.
  void note(String state, String reason) {
    final now = _now();
    if (state != _state || reason != _reason) {
      final was = _state;
      final tries = _repeats;
      _state = state;
      _reason = reason;
      _since = _loggedAt = now;
      _repeats = 0;
      final after =
          was != null && tries > 0 ? ' (after ${tries + 1} attempts $was)' : '';
      _sink('$state: $reason$after');
      return;
    }
    _repeats++;
    final every = state == 'off' || state == 'none' ? quietEvery : repeatEvery;
    if (now.difference(_loggedAt!) >= every) {
      _loggedAt = now;
      final mins = now.difference(_since!).inMinutes;
      _sink('still $state for $mins min (${_repeats + 1} attempts): $reason');
    }
  }
}
