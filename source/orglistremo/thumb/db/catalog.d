module orglistremo.thumb.db.catalog;

import d2sqlite3 : Database, PeekMode, Row, Statement;
import orglistremo.db.connection : hasTable, openReadOnlyDatabase;
import orglistremo.db.repo : EntryRepository, ListEntriesFilter, RootRepository;
import orglistremo.model :
  emptyHash, Entry, EntryType, Root, RootSummary, TargetSpec;
import orglistremo.thumb.model :
  isSupportedMediaName, MediaFilter, ThumbCandidate, ThumbSourceFile;
import std.array : Appender;
import std.file : exists, isDir;
import std.path : buildPath;
import std.stdio : stderr, writefln;

struct CatalogLoadResult {
  ThumbCandidate[] candidates;
  size_t matchedRoots;
  size_t offlineRoots;
  bool hadMissingTarget;
}

bool openCatalogReadOnly(
  string catalogDbPath,
  uint busyTimeoutMs,
  out Database db,
  out string errorMsg
) {
  if (!exists(catalogDbPath)) {
    errorMsg = "Catalog database does not exist: " ~ catalogDbPath;
    return false;
  }
  try {
    db = openReadOnlyDatabase(catalogDbPath, busyTimeoutMs);
  } catch (Exception e) {
    errorMsg = "Failed to open catalog database: " ~ e.msg;
    return false;
  }
  if (!hasTable(db, "roots") || !hasTable(db, "entries")) {
    db.close();
    errorMsg = "Catalog database is missing required 'roots'/'entries' tables.";
    return false;
  }
  return true;
}

CatalogLoadResult loadMediaCandidates(
  ref Database catalogDb,
  in string[] targets,
  bool allFlag,
  bool useGlob,
  MediaFilter mediaFilter = MediaFilter.all
) {
  CatalogLoadResult result;
  RootRepository rootRepo = RootRepository(catalogDb);
  EntryRepository entryRepo = EntryRepository(catalogDb);

  string[long] rootPaths;
  bool[long] rootOnline;
  bool[long] warnedOffline;
  foreach (ref const RootSummary rs; rootRepo.listRoots()) {
    rootPaths[rs.root.id] = rs.root.path;
    rootOnline[rs.root.id] = exists(rs.root.path) && isDir(rs.root.path);
  }

  const string[] effectiveTargets = (allFlag && targets.length == 0)
    ? [":"]
    : targets;

  ThumbSourceFile[][string] onlineByHash;
  ThumbSourceFile[][string] offlineByHash;
  bool[long] seenRoots;

  foreach (string rawTarget; effectiveTargets) {
    const TargetSpec spec = TargetSpec.parse(rawTarget, useGlob);
    Root[] matched = useGlob
      ? rootRepo.findByGlob(spec.rootName)
      : rootRepo.findByPattern(spec.rootName);
    if (matched.length == 0 && !allFlag) {
      stderr.writefln("Error: No root matched target '%s'.", rawTarget);
      result.hadMissingTarget = true;
      continue;
    }
    foreach (ref const Root r; matched) {
      seenRoots[r.id] = true;
      if (!rootOnline.get(r.id, false) && (r.id in warnedOffline) is null) {
        warnedOffline[r.id] = true;
        stderr.writefln(
          "Warning: Root '%s' is offline (path not found: %s).",
          r.name,
          r.path
        );
      }
    }

    ListEntriesFilter filter;
    filter.typeFilter = EntryType.file;
    filter.useGlob = useGlob;
    if (spec.hasSubpath) {
      filter.subpath = spec.subpath;
    }
    Entry[] entries = entryRepo.listEntriesByPattern(spec.rootName, filter);
    foreach (ref const Entry e; entries) {
      if (e.isDir || e.size == 0 || e.sha256 == emptyHash ||
          e.sha256.length < 4 || !isSupportedMediaName(e.name, mediaFilter)) {
        continue;
      }
      const string* base = e.rootId in rootPaths;
      if (base is null) {
        continue;
      }
      const ThumbSourceFile src = ThumbSourceFile(
        buildPath(*base, e.relPath),
        e.size,
        e.mtime
      );
      if (rootOnline.get(e.rootId, false)) {
        onlineByHash[e.sha256] ~= src;
      } else {
        offlineByHash[e.sha256] ~= src;
      }
    }
  }

  result.matchedRoots = seenRoots.length;
  result.offlineRoots = warnedOffline.length;
  result.candidates = mergeCandidates(onlineByHash, offlineByHash);
  return result;
}

bool[string] loadAllReferencedHashes(ref Database catalogDb) {
  bool[string] hashes;
  Statement stmt = catalogDb.prepare(`
    SELECT DISTINCT sha256 FROM entries
    WHERE is_dir = 0 AND size > 0 AND sha256 != ?;
  `);
  stmt.bind(1, emptyHash);
  foreach (Row row; stmt.execute()) {
    hashes[row.peek!string(0)] = true;
  }
  return hashes;
}

bool[string] loadAllCatalogMediaHashes(ref Database catalogDb) {
  bool[string] hashes;
  Statement stmt = catalogDb.prepare(`
    SELECT name, sha256 FROM entries
    WHERE is_dir = 0 AND size > 0 AND sha256 != ?;
  `);
  stmt.bind(1, emptyHash);
  foreach (Row row; stmt.execute()) {
    const string name = row.peek!(string, PeekMode.slice)(0);
    if (isSupportedMediaName(name)) {
      hashes[row.peek!string(1)] = true;
    }
  }
  return hashes;
}

string[] loadCatalogPathsForHashes(
  ref Database catalogDb,
  in bool[string] hashes
) {
  if (hashes.length == 0) {
    return null;
  }
  Appender!(string[]) paths;
  Statement stmt = catalogDb.prepare(`
    SELECT r.name, e.rel_path, e.sha256
    FROM entries e
    JOIN roots r ON r.id = e.root_id
    WHERE e.is_dir = 0 AND e.size > 0 AND e.sha256 != ?
    ORDER BY r.name ASC, e.rel_path ASC;
  `);
  stmt.bind(1, emptyHash);
  foreach (Row row; stmt.execute()) {
    const string sha = row.peek!(string, PeekMode.slice)(2);
    if ((sha in hashes) !is null) {
      const string rootName = row.peek!(string, PeekMode.slice)(0);
      const string relPath = row.peek!(string, PeekMode.slice)(1);
      paths.put(rootName ~ ":/" ~ relPath);
    }
  }
  return paths.data;
}

private:

ThumbCandidate[] mergeCandidates(
  ref ThumbSourceFile[][string] onlineByHash,
  ref ThumbSourceFile[][string] offlineByHash
) {
  bool[string] seen;
  Appender!(ThumbCandidate[]) buf;
  foreach (string sha, ThumbSourceFile[] srcs; onlineByHash) {
    seen[sha] = true;
    ThumbSourceFile[] combined = srcs;
    if (auto off = sha in offlineByHash) {
      combined ~= *off;
    }
    buf.put(ThumbCandidate(sha, combined));
  }
  foreach (string sha, ThumbSourceFile[] srcs; offlineByHash) {
    if ((sha in seen) is null) {
      buf.put(ThumbCandidate(sha, srcs));
    }
  }
  return buf.data;
}

unittest {
  import orglistremo.db.connection : openDatabase;
  import orglistremo.internal.testutil : TempDir;
  import orglistremo.model : EntryParams, makeEntry;
  import std.file : mkdirRecurse;

  TempDir tmp = TempDir("thumb_catalog");
  const string onlineDir = tmp.subPath("online");
  mkdirRecurse(onlineDir);
  const string offlineDir = tmp.subPath("missing_drive");

  Database db = openDatabase(":memory:");
  RootRepository rootRepo = RootRepository(db);
  const long rOff = rootRepo.addRoot("off", offlineDir);
  const long rOn = rootRepo.addRoot("on", onlineDir);

  const string h1 = "1111222233334444";
  const string h2 = "5555666677778888";
  const string h3 = "9999aaaabbbbcccc";
  EntryRepository entryRepo = EntryRepository(db);
  Entry eOff = makeEntry(
    EntryParams(0, rOff, "off", "a.jpg", false, 10, 1, h1)
  );
  Entry eOn = makeEntry(EntryParams(0, rOn, "on", "b.JPG", false, 10, 1, h1));
  Entry eTxt = makeEntry(EntryParams(0, rOn, "on", "c.txt", false, 10, 1, h2));
  Entry eVid = makeEntry(EntryParams(0, rOn, "on", "d.mkv", false, 50, 1, h3));
  Entry eEmpty = makeEntry(
    EntryParams(0, rOn, "on", "e.png", false, 0, 1, "0")
  );
  entryRepo.saveSyncEntries(rOff, [eOff], 1);
  entryRepo.saveSyncEntries(rOn, [eOn, eTxt, eVid, eEmpty], 1);

  const CatalogLoadResult loaded = loadMediaCandidates(db, null, true, false);
  assert(loaded.matchedRoots == 2);
  assert(loaded.offlineRoots == 1);
  assert(loaded.candidates.length == 2);

  const CatalogLoadResult imgOnly = loadMediaCandidates(
    db, null, true, false, MediaFilter.image
  );
  assert(imgOnly.candidates.length == 1);
  assert(imgOnly.candidates[0].sha256 == h1);
  assert(imgOnly.candidates[0].sources.length == 2);
  const string firstSrc = imgOnly.candidates[0].sources[0].fullPath;
  assert(firstSrc == buildPath(onlineDir, "b.JPG"));

  const CatalogLoadResult vidOnly = loadMediaCandidates(
    db, null, true, false, MediaFilter.video
  );
  assert(vidOnly.candidates.length == 1);
  assert(vidOnly.candidates[0].sha256 == h3);

  const bool[string] mediaHashes = loadAllCatalogMediaHashes(db);
  assert((h1 in mediaHashes) !is null);
  assert((h2 in mediaHashes) is null);
  assert((h3 in mediaHashes) !is null);

  const bool[string] allRefs = loadAllReferencedHashes(db);
  assert((h1 in allRefs) !is null);
  assert((h2 in allRefs) !is null);
  assert(("0" in allRefs) is null);

  Entry eDir = makeEntry(EntryParams(0, rOn, "on", "sub", true, 0, 1, h1));
  Entry eSub = makeEntry(
    EntryParams(0, rOn, "on", "sub/a.png", false, 10, 1, h1)
  );
  entryRepo.saveSyncEntries(rOn, [eOn, eTxt, eEmpty, eDir, eSub], 2);

  bool[string] emptySet;
  assert(loadCatalogPathsForHashes(db, emptySet).length == 0);
  const bool[string] wanted = [h1: true];
  assert(
    loadCatalogPathsForHashes(db, wanted) ==
    ["off:/a.jpg", "on:/b.JPG", "on:/sub/a.png"]
  );
}
