module orglistremo.db.internal.sql;

import d2sqlite3 : Statement;
import orglistremo.model : EntryType, SortField;
import orglistremo.pattern :
  escapeLikeLiteral, isWildcard, NamePattern, unescapePatternEscapes,
  userPatternToLike;

package(orglistremo):

enum entrySelectSql = `
  SELECT
    e.id, e.root_id, r.name AS root_name, e.rel_path,
    e.is_dir, e.size, e.mtime, e.sha256
  FROM entries e
  JOIN roots r ON r.id = e.root_id
`;

enum entryColumnsSql =
  "root_id, rel_path, parent_path, name, is_dir, size, mtime, sha256";

enum entryUpsertConflictSql = `
  ON CONFLICT(root_id, rel_path) DO UPDATE SET
    parent_path = excluded.parent_path,
    name = excluded.name,
    is_dir = excluded.is_dir,
    size = excluded.size,
    mtime = excluded.mtime,
    sha256 = excluded.sha256;
`;

string buildEntryUpsertSql(string tableName) @safe pure {
  return "INSERT INTO " ~ tableName ~ " (" ~ entryColumnsSql ~ ") " ~
    "VALUES (?, ?, ?, ?, ?, ?, ?, ?) " ~ entryUpsertConflictSql;
}

string buildPatternMatchSql(string column, bool useGlob) @safe pure {
  return useGlob
    ? (column ~ " GLOB ?")
    : (column ~ " LIKE ? ESCAPE '\\'");
}

void bindPatternMatch(
  ref Statement stmt,
  ref int idx,
  in NamePattern pat
) {
  stmt.bind(idx++, pat.toSqlPattern());
}

string buildTypeFilterSql(
  EntryType typeFilter,
  string entryPrefix
) @safe pure {
  if (typeFilter == EntryType.file) {
    return " AND " ~ entryPrefix ~ "is_dir = 0";
  }
  if (typeFilter == EntryType.dir) {
    return " AND " ~ entryPrefix ~ "is_dir = 1";
  }
  return "";
}

struct SubpathQuery {
  string subpath;
  bool useGlob;
}

string buildSubpathSql(in SubpathQuery query, string entryPrefix) @safe pure {
  const bool pattern = isWildcard(query.subpath, query.useGlob);
  const string matchExpr = buildPatternMatchSql(
    entryPrefix ~ "rel_path", query.useGlob
  );
  if (pattern) {
    return matchExpr;
  }
  return "(" ~ entryPrefix ~ "rel_path = ? OR " ~ matchExpr ~ ")";
}

string buildEntrySortSql(SortField sort, bool includeRootName) @safe pure {
  const string rootOrder = includeRootName ? "r.name ASC, " : "";
  switch (sort) {
    case SortField.size:
      return " ORDER BY e.size DESC, " ~ rootOrder ~ "e.rel_path ASC";
    case SortField.mtime:
      return " ORDER BY e.mtime DESC, " ~ rootOrder ~ "e.rel_path ASC";
    case SortField.path:
    default:
      return " ORDER BY " ~ rootOrder ~ "e.rel_path ASC";
  }
}

void bindSubpath(
  ref Statement stmt,
  ref int idx,
  in SubpathQuery query
) {
  const bool pattern = isWildcard(query.subpath, query.useGlob);
  if (query.useGlob) {
    if (pattern) {
      stmt.bind(idx++, query.subpath);
    } else {
      stmt.bind(idx++, query.subpath);
      stmt.bind(idx++, query.subpath ~ "/*");
    }
  } else {
    if (pattern) {
      stmt.bind(idx++, userPatternToLike(query.subpath));
    } else {
      const string unescaped = unescapePatternEscapes(query.subpath);
      stmt.bind(idx++, unescaped);
      stmt.bind(idx++, escapeLikeLiteral(unescaped) ~ "/%");
    }
  }
}
