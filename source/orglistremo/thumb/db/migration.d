module orglistremo.thumb.db.migration;

import d2sqlite3 : Database, ResultRange, Statement;
import orglistremo.app_version : appVersion;
import orglistremo.db.connection : hasTable;
import orglistremo.db.migration : applyWritePragmas;
import orglistremo.db.transaction : withQueryOnlyDisabled, withTransaction;
import orglistremo.thumb.db.schema_version : thumbSchemaVersion;
import std.datetime.systime : Clock;
import std.format : format;

struct ThumbVersionRow {
  int targetVersion;
  long creationDate;
  long modificationDate;
}

void migrateThumbsDatabase(ref Database db, int fromVersion) {
  if (fromVersion < 0 || fromVersion >= thumbSchemaVersion) {
    throw new Exception(
      format(
        "Unsupported thumbnail schema migration from version %d to %d",
        fromVersion,
        thumbSchemaVersion
      )
    );
  }

  withQueryOnlyDisabled(db, false, {
    withTransaction(db, {
      runMigrationSteps(db, fromVersion);
    });
  });
  applyWritePragmas(db);
}

void createThumbTablesV1(ref Database db) {
  db.execute(`
    CREATE TABLE IF NOT EXISTS version (
      id                INTEGER PRIMARY KEY AUTOINCREMENT,
      schema_version    INTEGER NOT NULL,
      app_version       TEXT NOT NULL,
      creation_date     INTEGER NOT NULL,
      modification_date INTEGER NOT NULL
    );
  `);

  db.execute(`
    CREATE TABLE IF NOT EXISTS thumbnails (
      sha256       TEXT NOT NULL,
      max_size     INTEGER NOT NULL,
      format       TEXT NOT NULL,
      width        INTEGER NOT NULL,
      height       INTEGER NOT NULL,
      byte_size    INTEGER NOT NULL,
      quality      INTEGER NOT NULL,
      storage_kind TEXT NOT NULL CHECK (storage_kind IN ('db', 'dir')),
      rel_path     TEXT,
      data         BLOB,
      created_at   INTEGER NOT NULL,
      PRIMARY KEY (sha256, max_size, format),
      CHECK (
        (storage_kind = 'db'  AND data IS NOT NULL AND rel_path IS NULL) OR
        (storage_kind = 'dir' AND rel_path IS NOT NULL AND data IS NULL)
      )
    );
  `);

  db.execute(`
    CREATE INDEX IF NOT EXISTS idx_thumbnails_sha256
    ON thumbnails(sha256);
  `);
  db.execute(`
    CREATE INDEX IF NOT EXISTS idx_thumbnails_storage_kind
    ON thumbnails(storage_kind);
  `);
}

void insertThumbVersionRow(ref Database db, in ThumbVersionRow row) {
  Statement stmt = db.prepare(`
    INSERT INTO version (
      schema_version, app_version, creation_date, modification_date
    ) VALUES (?, ?, ?, ?);
  `);
  stmt.bind(1, row.targetVersion);
  stmt.bind(2, appVersion);
  stmt.bind(3, row.creationDate);
  stmt.bind(4, row.modificationDate);
  stmt.execute();
}

private:

long resolveCreationDate(ref Database db, long fallbackNow) {
  if (hasTable(db, "version")) {
    Statement stmt = db.prepare(`
      SELECT creation_date FROM version
      ORDER BY id ASC
      LIMIT 1;
    `);
    ResultRange res = stmt.execute();
    if (!res.empty) {
      return res.front.peek!long(0);
    }
  }
  return fallbackNow;
}

void runMigrationSteps(ref Database db, int fromVersion) {
  const long now = Clock.currTime.toUnixTime();
  const long creationDate = resolveCreationDate(db, now);

  for (int v = fromVersion; v < thumbSchemaVersion; v++) {
    switch (v) {
      case 0:
        createThumbTablesV1(db);
        insertThumbVersionRow(db, ThumbVersionRow(1, creationDate, now));
        break;
      default:
        throw new Exception(
          format("Unhandled thumbnail migration step from version %d", v)
        );
    }
  }
}

unittest {
  import std.exception : assertThrown;

  Database db = Database(":memory:");
  db.execute("PRAGMA query_only = ON;");
  migrateThumbsDatabase(db, 0);
  const int ver = db.execute(
    "SELECT schema_version FROM version ORDER BY id DESC LIMIT 1"
  ).oneValue!int;
  assert(ver == thumbSchemaVersion);
  assertThrown!Exception(migrateThumbsDatabase(db, thumbSchemaVersion));
  assertThrown!Exception(migrateThumbsDatabase(db, -1));

  // Verify CHECK constraint rejects mismatched storage_kind / payload
  assertThrown!Exception(db.execute(`
    INSERT INTO thumbnails (
      sha256, max_size, format, width, height, byte_size,
      quality, storage_kind, rel_path, data, created_at
    ) VALUES ('abcd', 256, 'webp', 10, 10, 0, 80, 'db', NULL, NULL, 1);
  `));
  assertThrown!Exception(db.execute(`
    INSERT INTO thumbnails (
      sha256, max_size, format, width, height, byte_size,
      quality, storage_kind, rel_path, data, created_at
    ) VALUES ('abcd', 256, 'webp', 10, 10, 1, 80, 'dir', 'a', X'01', 1);
  `));
}
