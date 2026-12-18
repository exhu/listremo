module orglistremo.thumb.app;

import orglistremo.cli.context : DbContext;
import orglistremo.config :
  resolveDbPath, resolveThumbsDataDir, resolveThumbsDbPath;
import orglistremo.db.connection : DbOpenResult;
import orglistremo.thumb.cli.context : ThumbContext;
import orglistremo.thumb.cli.export_cmd : handleThumbExportCommand;
import orglistremo.thumb.cli.generate_cmd : handleThumbGenerateCommand;
import orglistremo.thumb.cli.migrate_cmd : handleThumbMigrateCommand;
import orglistremo.thumb.cli.prune_cmd : handleThumbPruneCommand;
import orglistremo.thumb.cli.status_cmd : handleThumbStatusCommand;
import orglistremo.thumb.cli.usage : printThumbUsage;
import orglistremo.thumb.db.connection : openThumbsDatabaseChecked;
import orglistremo.thumb.db.schema_version : thumbSchemaVersion;
import std.getopt : config, getopt;
import std.stdio : stderr, writefln, writeln;

version (unittest) {
  import orglistremo.thumb;
} else {
  int main(string[] args) {
    return runThumbApp(args);
  }
}

int runThumbApp(string[] args) {
  ThumbGlobalOptions globals;
  if (!parseGlobalOptions(args, globals)) {
    return 1;
  }

  if (globals.showHelp || args.length <= 1 || args[1] == "help") {
    printThumbUsage();
    return 0;
  }

  if (args[1].length > 0 && args[1][0] == '-') {
    stderr.writefln(
      "Unrecognized option '%s'. Run 'listremo-thumb help'.", args[1]
    );
    return 1;
  }

  ThumbContext ctx;
  if (!openThumbContext(globals, ctx)) {
    return 1;
  }
  scope (exit) {
    ctx.dbCtx.db.close();
  }

  return dispatchThumbCommand(ctx, args[1 .. $]);
}

private:

struct ThumbGlobalOptions {
  string cliCatalogDb;
  string cliThumbsDb;
  string cliDataDir;
  uint busyTimeoutMs = 60_000;
  bool showHelp;
}

bool parseGlobalOptions(ref string[] args, out ThumbGlobalOptions globals) {
  try {
    getopt(
      args,
      config.passThrough,
      config.caseSensitive,
      "db", "Path to listremo catalog SQLite database", &globals.cliCatalogDb,
      "thumbs-db", "Path to thumbnails SQLite database", &globals.cliThumbsDb,
      "data-dir", "Directory for external thumbnails", &globals.cliDataDir,
      "busy-timeout", "SQLite busy timeout in ms (default 60000)",
      &globals.busyTimeoutMs,
      "help|h", "Display this help message", &globals.showHelp
    );
    return true;
  } catch (Exception e) {
    stderr.writefln("Error parsing global options: %s", e.msg);
    return false;
  }
}

bool openThumbContext(in ThumbGlobalOptions globals, out ThumbContext ctx) {
  const string thumbsDbPath = resolveThumbsDbPath(globals.cliThumbsDb);
  const string catalogDbPath = resolveDbPath(globals.cliCatalogDb);
  const string dataDir = resolveThumbsDataDir(
    thumbsDbPath, globals.cliDataDir
  );

  DbOpenResult openRes;
  try {
    openRes = openThumbsDatabaseChecked(thumbsDbPath, globals.busyTimeoutMs);
  } catch (Exception e) {
    stderr.writefln(
      "Failed to open thumbnail database '%s': %s", thumbsDbPath, e.msg
    );
    return false;
  }

  if (openRes.isReadOnly) {
    stderr.writefln(
      "Warning: Thumbnail database schema version (%d) does not match " ~
      "expected version (%d).",
      openRes.dbSchemaVersion,
      thumbSchemaVersion
    );
    stderr.writeln(
      "Working in read-only mode. " ~
      "Run 'listremo-thumb migrate' to update the database."
    );
  }

  ctx = ThumbContext(
    DbContext(
      openRes.db,
      thumbsDbPath,
      openRes.dbSchemaVersion,
      openRes.isReadOnly,
      globals.busyTimeoutMs
    ),
    catalogDbPath,
    dataDir
  );
  return true;
}

int dispatchThumbCommand(ref ThumbContext ctx, string[] subArgs) {
  const string subcmd = subArgs[0];
  switch (subcmd) {
    case "generate":
      return handleThumbGenerateCommand(ctx, subArgs);
    case "prune":
      return handleThumbPruneCommand(ctx, subArgs);
    case "status":
      return handleThumbStatusCommand(ctx, subArgs);
    case "export":
      return handleThumbExportCommand(ctx, subArgs);
    case "migrate":
      return handleThumbMigrateCommand(ctx, subArgs);
    case "help":
      printThumbUsage();
      return 0;
    default:
      stderr.writefln(
        "Unknown subcommand '%s'. Run 'listremo-thumb help'.", subcmd
      );
      return 1;
  }
}

unittest {
  import d2sqlite3 : Database;
  import orglistremo.db.connection : openDatabase;
  import orglistremo.db.repo : EntryRepository, RootRepository;
  import orglistremo.internal.testutil : TempDir;
  import orglistremo.model : Entry, EntryParams, makeEntry;
  import orglistremo.thumb.encoder : isExecutableAvailable;
  import orglistremo.thumb.model : ThumbFormat, ThumbKey;
  import orglistremo.thumb.storage : buildThumbRelPath, resolveExternalPath;
  import std.file :
    exists, getSize, mkdirRecurse, remove, timeLastModified, write;
  import std.path : buildPath;
  import std.process : execute;

  assert(runThumbApp(["listremo-thumb", "--help"]) == 0);
  assert(runThumbApp(["listremo-thumb", "help"]) == 0);
  assert(runThumbApp(["listremo-thumb", "unknown"]) == 1);

  {
    TempDir statusTmp = TempDir("thumb_status_cli");
    const string sThumbs = statusTmp.subPath("thumbs.db");
    const string sMissing = statusTmp.subPath("missing.db");
    assert(runThumbApp([
      "listremo-thumb", "--db", sMissing, "--thumbs-db", sThumbs, "status"
    ]) == 0);
    assert(runThumbApp([
      "listremo-thumb", "--db", sMissing, "--thumbs-db", sThumbs,
      "status", "--paths"
    ]) == 1);
    assert(runThumbApp([
      "listremo-thumb", "--db", sMissing, "--thumbs-db", sThumbs,
      "status", "--bogus"
    ]) == 1);
  }

  if (!isExecutableAvailable("ffmpeg")) {
    return;
  }

  TempDir tmp = TempDir("thumb_e2e");
  const string rootDir = tmp.subPath("photos");
  const string offlineDir = tmp.subPath("offline_drive");
  mkdirRecurse(rootDir);

  const string pngPath = buildPath(rootDir, "sample.png");
  auto gen = execute([
    "ffmpeg", "-y", "-nostdin", "-v", "error",
    "-f", "lavfi", "-i", "color=c=blue:s=320x160",
    "-frames:v", "1", pngPath
  ]);
  assert(gen.status == 0);

  const string catDbPath = tmp.subPath("listremo.db");
  const string thumbsDbPath = tmp.subPath("thumbs.db");
  const string dataDir = tmp.subPath("thumbs_data");
  const string sha =
    "abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789";

  Database catDb = openDatabase(catDbPath);
  RootRepository rootRepo = RootRepository(catDb);
  const long rOn = rootRepo.addRoot("photos", rootDir);
  const long rOff = rootRepo.addRoot("offline", offlineDir);
  EntryRepository entryRepo = EntryRepository(catDb);
  Entry eOn = makeEntry(EntryParams(
    0, rOn, "photos", "sample.png", false,
    getSize(pngPath), timeLastModified(pngPath).toUnixTime(), sha
  ));
  Entry eOff = makeEntry(EntryParams(
    0, rOff, "offline", "copy.png", false,
    getSize(pngPath), timeLastModified(pngPath).toUnixTime(), sha
  ));
  entryRepo.saveSyncEntries(rOn, [eOn], 1);
  entryRepo.saveSyncEntries(rOff, [eOff], 1);
  catDb.close();

  // Generate in dir mode with two sizes and jxl format
  assert(runThumbApp([
    "listremo-thumb", "--db", catDbPath, "--thumbs-db", thumbsDbPath,
    "--data-dir", dataDir, "generate", "--all", "--sizes", "64,256",
    "--format", "jxl", "--storage", "dir", "-j", "2", "--no-progress"
  ]) == 0);
  const string jxl64 = resolveExternalPath(
    dataDir, buildThumbRelPath(sha, 64, ThumbFormat.jxl)
  );
  assert(exists(jxl64));

  // Generate webp in db mode
  assert(runThumbApp([
    "listremo-thumb", "--db", catDbPath, "--thumbs-db", thumbsDbPath,
    "--data-dir", dataDir, "generate", "--all", "--sizes", "128",
    "--format", "webp", "--storage", "db", "--no-progress"
  ]) == 0);

  // Incremental re-run succeeds as no-op
  assert(runThumbApp([
    "listremo-thumb", "--db", catDbPath, "--thumbs-db", thumbsDbPath,
    "--data-dir", dataDir, "generate", "--all", "--sizes", "64,256",
    "--format", "jxl", "--storage", "dir", "--no-progress"
  ]) == 0);

  // Delete external file manually and verify generate restores it
  remove(jxl64);
  assert(!exists(jxl64));
  assert(runThumbApp([
    "listremo-thumb", "--db", catDbPath, "--thumbs-db", thumbsDbPath,
    "--data-dir", dataDir, "generate", "--all", "--sizes", "64",
    "--format", "jxl", "--storage", "dir", "--no-progress"
  ]) == 0);
  assert(exists(jxl64));

  // Export inline webp
  const string exported = tmp.subPath("out.webp");
  assert(runThumbApp([
    "listremo-thumb", "--db", catDbPath, "--thumbs-db", thumbsDbPath,
    "--data-dir", dataDir, "export", sha, "--size", "128", "-o", exported
  ]) == 0);
  assert(exists(exported) && getSize(exported) > 0);

  // Status succeeds (with and without --paths)
  assert(runThumbApp([
    "listremo-thumb", "--db", catDbPath, "--thumbs-db", thumbsDbPath,
    "--data-dir", dataDir, "status"
  ]) == 0);
  assert(runThumbApp([
    "listremo-thumb", "--db", catDbPath, "--thumbs-db", thumbsDbPath,
    "--data-dir", dataDir, "status", "--paths"
  ]) == 0);

  // Removing online root keeps thumbnails (offline root still refs sha)
  catDb = openDatabase(catDbPath);
  RootRepository(catDb).removeRoot("photos");
  catDb.close();
  assert(runThumbApp([
    "listremo-thumb", "--db", catDbPath, "--thumbs-db", thumbsDbPath,
    "--data-dir", dataDir, "prune", "--no-backup"
  ]) == 0);
  assert(exists(jxl64));

  // Add orphan file, remove offline root, prune deletes both
  const string orphan = buildPath(dataDir, "orphan.webp");
  write(orphan, "junk");
  catDb = openDatabase(catDbPath);
  RootRepository(catDb).removeRoot("offline");
  catDb.close();
  assert(runThumbApp([
    "listremo-thumb", "--db", catDbPath, "--thumbs-db", thumbsDbPath,
    "--data-dir", dataDir, "prune", "--no-backup", "--vacuum"
  ]) == 0);
  assert(!exists(jxl64));
  assert(!exists(orphan));
}
