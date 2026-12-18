module orglistremo.db.internal.schema;

import d2sqlite3 : Database, PeekMode, ResultRange, Row, Statement;

package(orglistremo):

bool tableExists(ref Database db, string tableName) {
  Statement stmt = db.prepare(`
    SELECT 1 FROM sqlite_master
    WHERE type = 'table' AND name = ?
    LIMIT 1;
  `);
  stmt.bind(1, tableName);
  ResultRange results = stmt.execute();
  return !results.empty;
}

bool columnExists(
  ref Database db,
  string tableName,
  string columnName
) {
  import std.exception : enforce;
  import std.format : format;

  enforce!Exception(isValidSqlIdentifier(tableName), "Invalid SQL identifier");

  Statement stmt = db.prepare(
    format(`PRAGMA table_info("%s");`, tableName)
  );
  ResultRange results = stmt.execute();
  foreach (Row row; results) {
    if (row.peek!(string, PeekMode.slice)(1) == columnName) {
      return true;
    }
  }
  return false;
}

private:

bool isValidSqlIdentifier(string name) @safe pure nothrow @nogc {
  if (name.length == 0) {
    return false;
  }
  foreach (const char c; name) {
    const bool ok = (c >= 'a' && c <= 'z')
      || (c >= 'A' && c <= 'Z')
      || (c >= '0' && c <= '9')
      || c == '_';
    if (!ok) {
      return false;
    }
  }
  return true;
}
