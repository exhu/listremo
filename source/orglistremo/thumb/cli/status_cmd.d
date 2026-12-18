module orglistremo.thumb.cli.status_cmd;

import d2sqlite3 : Database;
import orglistremo.cli.args : ArgCursor;
import orglistremo.thumb.cli.context : ThumbContext;
import orglistremo.thumb.db.catalog :
  loadAllCatalogImageHashes, loadAllReferencedHashes, openCatalogReadOnly;
import orglistremo.thumb.db.repo : ThumbRepository;
import orglistremo.thumb.model :
  ThumbExisting, ThumbKey, ThumbStats, ThumbStatsRow;
import std.stdio : stderr, writefln, writeln;

int handleThumbStatusCommand(ref ThumbContext ctx, string[] args) {
  ArgCursor cur = ArgCursor(args);
  if (!cur.empty()) {
    stderr.writefln("Unexpected argument '%s' for status.", cur.front());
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

  printCatalogCoverage(ctx, repo);
  return 0;
}

private:

void printCatalogCoverage(ref ThumbContext ctx, ref ThumbRepository repo) {
  if (ctx.catalogDbPath.length == 0 || ctx.catalogDbPath == ":memory:") {
    return;
  }
  Database catalogDb;
  string errMsg;
  if (!openCatalogReadOnly(
        ctx.catalogDbPath, ctx.dbCtx.busyTimeoutMs, catalogDb, errMsg
      )) {
    writeln();
    writefln("Catalog:      unavailable (%s)", errMsg);
    return;
  }
  scope (exit) {
    catalogDb.close();
  }

  const bool[string] imageHashes = loadAllCatalogImageHashes(catalogDb);
  const bool[string] allRefs = loadAllReferencedHashes(catalogDb);
  const ThumbExisting[ThumbKey] existing = repo.loadAllExisting();

  bool[string] coveredHashes;
  size_t unreferencedRows = 0;
  foreach (ref const ThumbKey key, ref const ThumbExisting _ex; existing) {
    if ((key.sha256 in imageHashes) !is null) {
      coveredHashes[key.sha256] = true;
    }
    if ((key.sha256 in allRefs) is null) {
      unreferencedRows++;
    }
  }

  const size_t missingHashes = imageHashes.length - coveredHashes.length;
  writeln();
  writefln("Catalog DB:   %s", ctx.catalogDbPath);
  writefln("Image hashes: %d total, %d covered, %d missing",
    imageHashes.length,
    coveredHashes.length,
    missingHashes
  );
  writefln("Unreferenced: %d thumbnail row(s)", unreferencedRows);
}
