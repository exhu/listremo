module orglistremo.thumb.cli.prune_cmd;

import d2sqlite3 : Database;
import orglistremo.cli.args : ArgCursor;
import orglistremo.cli.context : backupIfRequested, BackupOptions;
import orglistremo.output.options : OutputOptions;
import orglistremo.thumb.cli.context : requireThumbsWritable, ThumbContext;
import orglistremo.thumb.db.catalog :
  loadAllReferencedHashes, openCatalogReadOnly;
import orglistremo.thumb.db.repo : ThumbRepository;
import orglistremo.thumb.model :
  PruneSummary, StorageKind, ThumbExisting, ThumbKey;
import orglistremo.thumb.storage :
  pruneEmptyParentDirs, removeExternalFile, resolveExternalPath;
import std.algorithm.searching : canFind;
import std.array : Appender, replace;
import std.file :
  DirEntry, dirEntries, exists, getSize, isDir, SpanMode;
import std.path : baseName, dirName, relativePath;
import std.stdio : stderr, writefln, writeln;

struct PruneArgs {
  bool dryRun;
  bool orphansOnly;
  bool vacuum;
  bool noBackup;
}

int handleThumbPruneCommand(ref ThumbContext ctx, string[] args) {
  PruneArgs parsed;
  if (!parsePruneArgs(args, parsed)) {
    return 1;
  }
  if (!parsed.dryRun && !requireThumbsWritable(ctx.dbCtx)) {
    return 1;
  }

  ThumbRepository repo = ThumbRepository(ctx.dbCtx.db);
  ThumbExisting[] rowsToDelete;
  if (!parsed.orphansOnly) {
    if (!findUnreferencedRows(ctx, repo, rowsToDelete)) {
      return 1;
    }
  }

  bool[string] keepPaths = repo.listAllExternalPaths();
  foreach (ref const ThumbExisting ex; rowsToDelete) {
    if (ex.storageKind == StorageKind.dir) {
      keepPaths.remove(ex.relPath);
    }
  }
  string[] orphanFiles = findOrphanFiles(ctx.dataDir, keepPaths);

  if (parsed.dryRun) {
    writefln(
      "Dry run: would remove %d DB row(s) and %d orphan file(s).",
      rowsToDelete.length,
      orphanFiles.length
    );
    return 0;
  }

  if (rowsToDelete.length == 0 && orphanFiles.length == 0 && !parsed.vacuum) {
    writeln("Nothing to prune.");
    return 0;
  }

  OutputOptions opts;
  if (!backupIfRequested(
        ctx.dbCtx, BackupOptions(parsed.noBackup, opts, "Prune")
      )) {
    return 1;
  }

  const PruneSummary summary = executePrune(
    ctx, repo, rowsToDelete, orphanFiles, parsed.vacuum
  );
  writefln(
    "Pruned %d row(s), %d file(s) (%d already missing), " ~
    "%d orphan(s), %d empty dir(s), freed %d byte(s).",
    summary.removedRows,
    summary.removedFiles,
    summary.missingFiles,
    summary.removedOrphans,
    summary.removedDirs,
    summary.freedBytes
  );
  return 0;
}

private:

bool parsePruneArgs(string[] args, out PruneArgs parsed) {
  ArgCursor cur = ArgCursor(args);
  while (!cur.empty()) {
    if (cur.matchFlag("--dry-run")) {
      parsed.dryRun = true;
    } else if (cur.matchFlag("--orphans-only")) {
      parsed.orphansOnly = true;
    } else if (cur.matchFlag("--vacuum")) {
      parsed.vacuum = true;
    } else if (cur.matchFlag("--no-backup")) {
      parsed.noBackup = true;
    } else if (cur.isOption()) {
      stderr.writefln("Unknown flag '%s' for prune.", cur.front());
      return false;
    } else {
      stderr.writefln("Unexpected argument '%s' for prune.", cur.front());
      return false;
    }
  }
  return true;
}

bool findUnreferencedRows(
  ref ThumbContext ctx,
  ref ThumbRepository repo,
  out ThumbExisting[] rowsToDelete
) {
  Database catalogDb;
  string errMsg;
  if (!openCatalogReadOnly(
        ctx.catalogDbPath, ctx.dbCtx.busyTimeoutMs, catalogDb, errMsg
      )) {
    stderr.writefln("Error: %s", errMsg);
    return false;
  }
  scope (exit) {
    catalogDb.close();
  }

  const bool[string] referenced = loadAllReferencedHashes(catalogDb);
  const ThumbExisting[ThumbKey] existing = repo.loadAllExisting();
  Appender!(ThumbExisting[]) buf;
  foreach (ref const ThumbKey key, ref const ThumbExisting ex; existing) {
    if ((key.sha256 in referenced) is null) {
      buf.put(ex);
    }
  }
  rowsToDelete = buf.data;
  return true;
}

string[] findOrphanFiles(string dataDir, in bool[string] keepRelPaths) {
  if (dataDir.length == 0 || !exists(dataDir) || !isDir(dataDir)) {
    return null;
  }
  Appender!(string[]) orphans;
  foreach (DirEntry entry; dirEntries(dataDir, SpanMode.depth)) {
    if (entry.isDir) {
      continue;
    }
    if (baseName(entry.name).canFind(".tmp.")) {
      continue;
    }
    const string rel = relativePath(entry.name, dataDir).replace('\\', '/');
    if ((rel in keepRelPaths) is null) {
      orphans.put(entry.name);
    }
  }
  return orphans.data;
}

PruneSummary executePrune(
  ref ThumbContext ctx,
  ref ThumbRepository repo,
  in ThumbExisting[] rowsToDelete,
  in string[] orphanFiles,
  bool doVacuum
) {
  PruneSummary summary;
  Appender!(ThumbKey[]) keys;
  keys.reserve(rowsToDelete.length);
  foreach (ref const ThumbExisting ex; rowsToDelete) {
    keys.put(ex.key);
  }
  repo.deleteByKeys(keys.data);
  summary.removedRows = rowsToDelete.length;

  foreach (ref const ThumbExisting ex; rowsToDelete) {
    if (ex.storageKind != StorageKind.dir) {
      continue;
    }
    const string full = resolveExternalPath(ctx.dataDir, ex.relPath);
    if (!exists(full)) {
      summary.missingFiles++;
      continue;
    }
    summary.freedBytes += safeFileSize(full);
    if (removeExternalFile(full)) {
      summary.removedFiles++;
      summary.removedDirs += pruneEmptyParentDirs(dirName(full), ctx.dataDir);
    }
  }

  foreach (string orphan; orphanFiles) {
    summary.freedBytes += safeFileSize(orphan);
    if (removeExternalFile(orphan)) {
      summary.removedOrphans++;
      summary.removedDirs += pruneEmptyParentDirs(dirName(orphan), ctx.dataDir);
    }
  }

  if (doVacuum) {
    repo.vacuum();
  }
  return summary;
}

ulong safeFileSize(string path) {
  try {
    return getSize(path);
  } catch (Exception) {
    return 0;
  }
}
