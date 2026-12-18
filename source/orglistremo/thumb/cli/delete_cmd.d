module orglistremo.thumb.cli.delete_cmd;

import orglistremo.cli.args : ArgCursor, parseChoice;
import orglistremo.cli.context : backupIfRequested, BackupOptions;
import orglistremo.output.options : OutputOptions;
import orglistremo.thumb.cli.context : requireThumbsWritable, ThumbContext;
import orglistremo.thumb.db.repo : ThumbRepository;
import orglistremo.thumb.model :
  parseFormatsList, parseSizesList, StorageFilter, ThumbDeleteFilter,
  ThumbDeletePlan, ThumbDeleteResult, ThumbFormat;
import orglistremo.thumb.storage :
  ExternalRemoveSummary, removeExternalRelPaths;
import std.algorithm.searching : canFind;
import std.algorithm.sorting : sort;
import std.stdio : stderr, writefln, writeln;

struct DeleteArgs {
  uint[] sizes;
  ThumbFormat[] formats;
  StorageFilter storage = StorageFilter.all;
  bool allFlag;
  bool dryRun;
  bool vacuum;
  bool noBackup;
}

int handleThumbDeleteCommand(ref ThumbContext ctx, string[] args) {
  DeleteArgs parsed;
  if (!parseDeleteArgs(args, parsed)) {
    return 1;
  }
  if (!parsed.dryRun && !requireThumbsWritable(ctx.dbCtx)) {
    return 1;
  }

  ThumbRepository repo = ThumbRepository(ctx.dbCtx.db);
  const ThumbDeleteFilter filter = ThumbDeleteFilter(
    parsed.sizes, parsed.formats, parsed.storage
  );
  const ThumbDeletePlan plan = repo.planDelete(filter);

  if (parsed.dryRun) {
    printDryRun(plan);
    return 0;
  }
  if (plan.totalCount() == 0 && !parsed.vacuum) {
    writeln("Nothing to delete.");
    return 0;
  }
  if (!confirmAndBackup(ctx, plan, parsed.noBackup)) {
    return 1;
  }

  const ThumbDeleteResult res = repo.deleteByFilter(filter);
  const ExternalRemoveSummary files = removeExternalRelPaths(
    ctx.dataDir, res.externalRelPaths
  );
  if (parsed.vacuum) {
    repo.vacuum();
  }
  writefln(
    "Deleted %d row(s) (%d inline / %d byte(s)), %d file(s) " ~
    "(%d already missing), %d empty dir(s), freed %d external byte(s).",
    res.removedRows,
    plan.dbCount,
    plan.dbBytes,
    files.removedFiles,
    files.missingFiles,
    files.removedDirs,
    files.freedBytes
  );
  return 0;
}

private:

bool parseDeleteArgs(string[] args, out DeleteArgs parsed) {
  ArgCursor cur = ArgCursor(args);
  while (!cur.empty()) {
    string val;
    if (cur.matchFlag("--size", "--sizes")) {
      uint[] chunk;
      if (!cur.nextValue("--sizes", val) || !parseSizesList(val, chunk)) {
        stderr.writefln("Invalid --sizes '%s'.", val);
        return false;
      }
      mergeUnique(parsed.sizes, chunk);
      parsed.sizes.sort();
    } else if (cur.matchFlag("--format", "--formats")) {
      ThumbFormat[] chunk;
      if (!cur.nextValue("--formats", val) || !parseFormatsList(val, chunk)) {
        stderr.writefln(
          "Invalid --formats '%s'. Valid values: webp, jpeg, png, jxl.", val
        );
        return false;
      }
      mergeUnique(parsed.formats, chunk);
      parsed.formats.sort!((a, b) => cast(string) a < cast(string) b);
    } else if (cur.matchFlag("--storage")) {
      if (!cur.nextValue("--storage", val) ||
          !parseChoice(val, parsed.storage, "--storage")) {
        return false;
      }
    } else if (cur.matchFlag("--all")) {
      parsed.allFlag = true;
    } else if (cur.matchFlag("--dry-run")) {
      parsed.dryRun = true;
    } else if (cur.matchFlag("--vacuum")) {
      parsed.vacuum = true;
    } else if (cur.matchFlag("--no-backup")) {
      parsed.noBackup = true;
    } else if (cur.isOption()) {
      stderr.writefln("Unknown flag '%s' for delete.", cur.front());
      return false;
    } else {
      stderr.writefln("Unexpected argument '%s' for delete.", cur.front());
      return false;
    }
  }
  if (!parsed.allFlag && parsed.sizes.length == 0 &&
      parsed.formats.length == 0) {
    stderr.writeln("Error: Specify --sizes, --formats, or --all for delete.");
    return false;
  }
  return true;
}

void mergeUnique(T)(ref T[] dest, in T[] items) @safe pure {
  foreach (T item; items) {
    if (!dest.canFind(item)) {
      dest ~= item;
    }
  }
}

void printDryRun(in ThumbDeletePlan plan) {
  writefln(
    "Dry run: would delete %d thumbnail(s) " ~
    "(%d inline / %d byte(s), %d external / %d byte(s)).",
    plan.totalCount(),
    plan.dbCount,
    plan.dbBytes,
    plan.dirCount,
    plan.dirBytes
  );
}

bool confirmAndBackup(
  ref ThumbContext ctx,
  in ThumbDeletePlan plan,
  bool noBackup
) {
  if (!noBackup && plan.dirCount > 0 && ctx.dbCtx.dbPath != ":memory:") {
    stderr.writefln(
      "Warning: %d external file(s) in '%s' will be removed from disk " ~
      "without backup.",
      plan.dirCount,
      ctx.dataDir
    );
    stderr.flush();
  }
  OutputOptions opts;
  return backupIfRequested(
    ctx.dbCtx, BackupOptions(noBackup, opts, "Delete")
  );
}

unittest {
  import d2sqlite3 : Database;
  import orglistremo.cli.context : DbContext;
  import orglistremo.internal.testutil : TempDir;
  import orglistremo.thumb.db.connection : openThumbsDatabaseChecked;
  import orglistremo.thumb.db.schema_version : thumbSchemaVersion;
  import orglistremo.thumb.model : StorageKind, ThumbRecord;
  import orglistremo.thumb.storage :
    buildThumbRelPath, resolveExternalPath, writeFileAtomic;
  import std.file : exists;

  DeleteArgs parsed;
  assert(!parseDeleteArgs(["delete"], parsed));
  assert(!parseDeleteArgs(["delete", "--storage", "dir"], parsed));
  assert(!parseDeleteArgs(["delete", "--storage", "db"], parsed));
  assert(!parseDeleteArgs(["delete", "--storage", "all"], parsed));
  assert(!parseDeleteArgs(
    ["delete", "--storage", "external", "--all"], parsed
  ));
  assert(!parseDeleteArgs(["delete", "--storage", "mixed", "--all"], parsed));
  assert(!parseDeleteArgs(["delete", "--sizes", "bad"], parsed));
  assert(!parseDeleteArgs(["delete", "--formats", "gif"], parsed));
  assert(!parseDeleteArgs(["delete", "--bogus"], parsed));
  assert(!parseDeleteArgs(["delete", "--all", "extra"], parsed));

  assert(parseDeleteArgs(["delete", "--all", "--storage", "dir"], parsed));
  assert(parsed.allFlag && parsed.storage == StorageFilter.dir);

  assert(parseDeleteArgs([
    "delete", "--size", "512", "--sizes", "tiny,512",
    "--format", "jpg", "--formats", "webp,jpeg",
    "--dry-run", "--vacuum", "--no-backup"
  ], parsed));
  assert(parsed.sizes == [64, 512]);
  assert(parsed.formats == [ThumbFormat.jpeg, ThumbFormat.webp]);
  assert(parsed.storage == StorageFilter.all);
  assert(parsed.dryRun && parsed.vacuum && parsed.noBackup);

  TempDir tmp = TempDir("thumb_delete_cmd");
  const string dataDir = tmp.subPath("data");
  Database db = openThumbsDatabaseChecked(":memory:").db;
  scope (exit) {
    db.close();
  }
  ThumbRepository repo = ThumbRepository(db);
  const string sha = "abcd0001";
  const string relJxl = buildThumbRelPath(sha, 256, ThumbFormat.jxl);
  const string relWebp = buildThumbRelPath(sha, 64, ThumbFormat.webp);
  const string fullJxl = resolveExternalPath(dataDir, relJxl);
  writeFileAtomic(fullJxl, [1, 2, 3, 4]);
  // Leave relWebp missing on disk intentionally to test missingFiles path

  ThumbRecord rDb = ThumbRecord(
    sha, 256, ThumbFormat.jxl, 256, 256, 3, 80,
    StorageKind.db, null, [9, 8, 7], 1
  );
  rDb.sha256 = "abcd0002";
  ThumbRecord rDirJxl = ThumbRecord(
    sha, 256, ThumbFormat.jxl, 256, 256, 4, 80,
    StorageKind.dir, relJxl, null, 2
  );
  ThumbRecord rDirWebp = ThumbRecord(
    sha, 64, ThumbFormat.webp, 64, 64, 5, 80,
    StorageKind.dir, relWebp, null, 3
  );
  repo.upsertBatch([rDb, rDirJxl, rDirWebp]);

  ThumbContext roCtx = ThumbContext(
    DbContext(db, ":memory:", thumbSchemaVersion, true), null, dataDir
  );
  assert(handleThumbDeleteCommand(roCtx, ["delete", "--all"]) == 1);
  assert(
    handleThumbDeleteCommand(roCtx, ["delete", "--all", "--dry-run"]) == 0
  );
  assert(repo.collectStats().totalCount == 3);

  ThumbContext ctx = ThumbContext(
    DbContext(db, ":memory:", thumbSchemaVersion, false), null, dataDir
  );
  // Delete only external jxl; inline jxl and external webp remain
  assert(handleThumbDeleteCommand(ctx, [
    "delete", "--formats", "jxl", "--storage", "dir", "--no-backup"
  ]) == 0);
  assert(!exists(fullJxl));
  assert(repo.collectStats().totalCount == 2);

  // Delete inline jxl only
  assert(handleThumbDeleteCommand(ctx, [
    "delete", "--storage", "db", "--all", "--no-backup"
  ]) == 0);
  assert(repo.collectStats().totalCount == 1);

  // No-match succeeds cleanly
  assert(handleThumbDeleteCommand(ctx, [
    "delete", "--formats", "png", "--no-backup"
  ]) == 0);
  assert(repo.collectStats().totalCount == 1);

  // Delete remaining row whose external file is missing
  assert(handleThumbDeleteCommand(ctx, [
    "delete", "--all", "--no-backup"
  ]) == 0);
  assert(repo.collectStats().totalCount == 0);
}
