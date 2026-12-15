import 'package:sqlite3/sqlite3.dart';

/// Turns a file written by this build back into the schema builds before
/// pack identities (user_version 4) wrote: the separate-file objects
/// removed, and the replay claims back in `charge_outcomes(sim,
/// outcome_us)`. Tests that need an older schema strip further from here.
void downgradeToV4(Database db) {
  db.execute('''
    CREATE TABLE charge_outcomes(
      sim INTEGER NOT NULL, outcome_us INTEGER NOT NULL,
      session INTEGER NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
      PRIMARY KEY(sim, outcome_us))''');
  db.execute('INSERT OR IGNORE INTO charge_outcomes(sim, outcome_us, session) '
      'SELECT sim, outcome_us, session FROM charge_claims');
  for (final t in [
    'session_segments',
    'charge_claims',
    'setup_log',
    'pack_state',
    'cart_state',
    'cart_state_archive',
    'pending_summaries',
    'meta',
    'segments',
    'pack_epochs',
  ]) {
    db.execute('DROP TABLE $t');
  }
  db.execute('DROP INDEX samples_segment_signal_seq');
  db.execute('ALTER TABLE samples DROP COLUMN seq');
  db.execute('ALTER TABLE samples DROP COLUMN segment');
  db.execute('ALTER TABLE sessions DROP COLUMN epoch_seq');
  db.execute('ALTER TABLE sessions DROP COLUMN segment');
  db.userVersion = 4;
}
