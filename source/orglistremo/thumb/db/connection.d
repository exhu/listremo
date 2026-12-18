module orglistremo.thumb.db.connection;

import d2sqlite3 : Database, ResultRange, Statement;
import orglistremo.config : ensureDbDirectory;
import orglistremo.db.connection :
  DbOpenResult, hasTable, openRawConnection, openReadOnlyDatabase,
  readDbSchemaVersion;
import orglistremo.db.migration : applyWritePragmas;
import orglistremo.thumb.db.migration :
  createThumbTablesV1, insertThumbVersionRow, ThumbVersionRow;
import orglistremo.thumb.db.schema_version : thumbSchemaVersion;
import std.datetime.systime : Clock;
import std.file : exists;

DbOpenResult openThumbsDatabaseChecked(
  string dbPath,
  uint busyTimeoutMs = 60_000
) {
  assert(dbPath.length > 0, "dbPath cannot be empty");
  ensureDbDirectory(dbPath);

  Database db = openRawConnection(dbPath, busyTimeoutMs);
  if (!hasExistingTables(db)) {
    applyWritePragmas(db);
    createThumbTablesV1(db);
    const long now = Clock.currTime.toUnixTime();
    insertThumbVersionRow(db, ThumbVersionRow(thumbSchemaVersion, now, now));
    return DbOpenResult(db, thumbSchemaVersion, false);
  }

  const int dbVer = readDbSchemaVersion(db);
  if (dbVer != thumbSchemaVersion) {
    db.execute("PRAGMA query_only = ON;");
    return DbOpenResult(db, dbVer, true);
  }

  applyWritePragmas(db);
  return DbOpenResult(db, dbVer, false);
}

bool openThumbsDatabaseReadOnly(
  string dbPath,
  uint busyTimeoutMs,
  out Database db,
  out int dbSchemaVersion,
  out string errorMsg
) {
  if (dbPath.length == 0 || !exists(dbPath)) {
    errorMsg = "Thumbnail database does not exist: " ~ dbPath;
    return false;
  }
  try {
    db = openReadOnlyDatabase(dbPath, busyTimeoutMs);
  } catch (Exception e) {
    errorMsg = "Failed to open thumbnail database: " ~ e.msg;
    return false;
  }
  if (!hasTable(db, "thumbnails")) {
    db.close();
    errorMsg = "Thumbnail database is missing required 'thumbnails' table.";
    return false;
  }
  dbSchemaVersion = readDbSchemaVersion(db);
  return true;
}

private:

bool hasExistingTables(ref Database db) {
  Statement stmt = db.prepare(`
    SELECT 1 FROM sqlite_master
    WHERE type = 'table' AND name NOT LIKE 'sqlite_%'
    LIMIT 1;
  `);
  ResultRange results = stmt.execute();
  return !results.empty;
}

unittest {
  import orglistremo.internal.testutil : TempDir;

  DbOpenResult res = openThumbsDatabaseChecked(":memory:");
  assert(!res.isReadOnly);
  assert(res.dbSchemaVersion == thumbSchemaVersion);
  assert(readDbSchemaVersion(res.db) == thumbSchemaVersion);

  TempDir tmp = TempDir("thumb_conn");
  const string path = tmp.subPath("thumbs.db");
  Database legacy = Database(path);
  legacy.execute("CREATE TABLE legacy_marker (x INTEGER);");
  legacy.close();

  DbOpenResult legacyRes = openThumbsDatabaseChecked(path);
  assert(legacyRes.isReadOnly);
  assert(legacyRes.dbSchemaVersion == 0);
  legacyRes.db.close();

  Database roDb;
  int roVer;
  string errMsg;
  const string missing = tmp.subPath("missing.db");
  assert(!openThumbsDatabaseReadOnly(missing, 5000, roDb, roVer, errMsg));
  assert(!exists(missing));
  assert(!openThumbsDatabaseReadOnly(path, 5000, roDb, roVer, errMsg));

  const string validPath = tmp.subPath("valid.db");
  openThumbsDatabaseChecked(validPath).db.close();
  assert(openThumbsDatabaseReadOnly(validPath, 5000, roDb, roVer, errMsg));
  assert(roVer == thumbSchemaVersion);
  roDb.close();
}
