module orglistremo.thumb.cli.status_cmd;

import d2sqlite3 : Database;
import orglistremo.cli.args : ArgCursor;
import orglistremo.thumb.cli.context : ThumbContext;
import orglistremo.thumb.db.catalog :
  loadAllCatalogMediaHashes, loadAllReferencedHashes,
  loadCatalogPathsForHashes, openCatalogReadOnly;
import orglistremo.thumb.db.repo : ThumbRepository;
import orglistremo.thumb.model :
  ThumbExisting, ThumbKey, ThumbStats, ThumbStatsRow;
import std.stdio : File, stderr, stdout, writefln, writeln;

struct StatusArgs {
  bool showPaths;
}

int handleThumbStatusCommand(ref ThumbContext ctx, string[] args) {
  StatusArgs parsed;
  if (!parseStatusArgs(args, parsed)) {
    return 1;
  }

  ThumbRepository repo = ThumbRepository(ctx.dbCtx.db);
  const ThumbStats stats = repo.collectStats();

  writefln("Thumbnail DB: %s (schema v%d%s)",
    ctx.dbCtx.dbPath,
    ctx.dbCtx.dbSchemaVersion,
    ctx.dbCtx.isReadOnly ? ", read-only" : ""
  );
  writefln("Data dir:     %s", ctx.dataDir);
  writefln("Total:        %d (%d inline / %d bytes, %d external / %d bytes)",
    stats.totalCount,
    stats.dbCount,
    stats.dbBytes,
    stats.dirCount,
    stats.dirBytes
  );

  if (stats.rows.length > 0) {
    writeln();
    writefln("%-6s  %-6s  %-7s  %10s  %12s",
      "SIZE", "FORMAT", "STORAGE", "COUNT", "BYTES");
    foreach (ref const ThumbStatsRow r; stats.rows) {
      writefln("%-6d  %-6s  %-7s  %10d  %12d",
        r.maxSize,
        cast(string) r.format,
        cast(string) r.storageKind,
        r.count,
        r.totalBytes
      );
    }
  }

  return printCatalogCoverage(ctx, repo, parsed.showPaths) ? 0 : 1;
}

private:

bool parseStatusArgs(string[] args, out StatusArgs parsed) {
  ArgCursor cur = ArgCursor(args);
  while (!cur.empty()) {
    if (cur.matchFlag("--paths")) {
      parsed.showPaths = true;
    } else if (cur.isOption()) {
      stderr.writefln("Unknown flag '%s' for status.", cur.front());
      return false;
    } else {
      stderr.writefln("Unexpected argument '%s' for status.", cur.front());
      return false;
    }
  }
  return true;
}

bool printCatalogCoverage(
  ref ThumbContext ctx,
  ref ThumbRepository repo,
  bool showPaths
) {
  if (ctx.catalogDbPath.length == 0 || ctx.catalogDbPath == ":memory:") {
    if (showPaths) {
      writeln();
      writeln("Catalog:      unavailable (no catalog database configured)");
      return false;
    }
    return true;
  }
  Database catalogDb;
  string errMsg;
  if (!openCatalogReadOnly(
        ctx.catalogDbPath, ctx.dbCtx.busyTimeoutMs, catalogDb, errMsg
      )) {
    writeln();
    writefln("Catalog:      unavailable (%s)", errMsg);
    return !showPaths;
  }
  scope (exit) {
    catalogDb.close();
  }

  const bool[string] mediaHashes = loadAllCatalogMediaHashes(catalogDb);
  const bool[string] allRefs = loadAllReferencedHashes(catalogDb);
  const ThumbExisting[ThumbKey] existing = repo.loadAllExisting();

  bool[string] coveredHashes;
  bool[string] thumbHashes;
  size_t unreferencedRows = 0;
  foreach (ref const ThumbKey key, ref const ThumbExisting _ex; existing) {
    thumbHashes[key.sha256] = true;
    if ((key.sha256 in mediaHashes) !is null) {
      coveredHashes[key.sha256] = true;
    }
    if ((key.sha256 in allRefs) is null) {
      unreferencedRows++;
    }
  }

  const size_t missingHashes = mediaHashes.length - coveredHashes.length;
  writeln();
  writefln("Catalog DB:   %s", ctx.catalogDbPath);
  writefln("Media hashes: %d total, %d covered, %d missing",
    mediaHashes.length,
    coveredHashes.length,
    missingHashes
  );
  writefln("Unreferenced: %d thumbnail row(s)", unreferencedRows);

  if (showPaths) {
    const string[] paths = loadCatalogPathsForHashes(catalogDb, thumbHashes);
    printThumbPaths(stdout, paths);
  }
  return true;
}

void printThumbPaths(File output, in string[] paths) {
  output.writeln();
  output.writefln("Paths with thumbnails (%d):", paths.length);
  foreach (string path; paths) {
    output.writefln("  %s", path);
  }
}

unittest {
  import orglistremo.internal.testutil : TempDir;
  import std.file : readText;

  StatusArgs parsed;
  assert(parseStatusArgs(["status"], parsed) && !parsed.showPaths);
  assert(parseStatusArgs(["status", "--paths"], parsed) && parsed.showPaths);
  assert(!parseStatusArgs(["status", "--unknown"], parsed));
  assert(!parseStatusArgs(["status", "extra"], parsed));

  TempDir tmp = TempDir("thumb_status_print");
  const string outPath = tmp.subPath("out.txt");
  {
    File f = File(outPath, "w");
    printThumbPaths(f, null);
    printThumbPaths(f, ["off:/a.jpg", "on:/dir/b.png"]);
  }
  const string expected =
    "\nPaths with thumbnails (0):\n" ~
    "\nPaths with thumbnails (2):\n" ~
    "  off:/a.jpg\n" ~
    "  on:/dir/b.png\n";
  assert(readText(outPath) == expected);
}
