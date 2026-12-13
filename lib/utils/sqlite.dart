import 'package:sqlite3/sqlite3.dart';

/// Applies high-performance SQLite pragmas (WAL, relaxed fsync, 16 MB page
/// cache, in-memory temp store, and 5s busy timeout) immediately after opening
/// a database.
void configureSqliteDatabase(Database db) {
  db.execute('PRAGMA busy_timeout = 5000;');
  try {
    db.execute('PRAGMA journal_mode = WAL;');
  } catch (_) {
    // Ignore on databases/environments where WAL cannot be enabled (e.g. read-only).
  }
  db.execute('PRAGMA synchronous = NORMAL;');
  db.execute('PRAGMA temp_store = MEMORY;');
  db.execute('PRAGMA cache_size = -16000;');
}

/// Flushes WAL frames back into the main database file before copying/exporting.
void checkpointSqliteDatabase(Database db) {
  try {
    db.execute('PRAGMA wal_checkpoint(TRUNCATE);');
  } catch (_) {
    // Ignore if database is not in WAL mode or busy.
  }
}

/// Runs [action] inside a single SQLite transaction, rolling back on any error.
T runInSqliteTransaction<T>(Database db, T Function() action) {
  db.execute('BEGIN TRANSACTION;');
  var committed = false;
  try {
    final result = action();
    db.execute('COMMIT;');
    committed = true;
    return result;
  } finally {
    if (!committed) {
      try {
        db.execute('ROLLBACK;');
      } catch (_) {}
    }
  }
}
