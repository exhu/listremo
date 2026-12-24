module orglistremo.app;

import d2sqlite3 : Database;
import orglistremo.cli;
import orglistremo.cli.args : parseChoice;
import orglistremo.cli.context : DbContext;
import orglistremo.cli.ignore_cmd :
  handleIgnoreCommand, handleIgnoreDeleteCommand;
import orglistremo.cli.import_cmd : handleImportCommand;
import orglistremo.cli.migrate_cmd : handleMigrateCommand;
import orglistremo.cli.query_cmd :
  handleDuplicatesCommand, handleListCommand, handleUniqueCommand;
import orglistremo.cli.root_cmd : handleRootCommand;
import orglistremo.cli.sync_cmd : handleSyncCommand;
import orglistremo.cli.usage : printUsage;
import orglistremo.config : resolveDbPath, resolveThumbsDataDir;
import orglistremo.db.connection : DbOpenResult, openDatabaseChecked;
import orglistremo.db.schema_version : schemaVersion;
import orglistremo.output.console : shouldColorize;
import orglistremo.output.options : ColorMode, OutputFormat, OutputOptions;
import orglistremo.profile : extractProfile, Profile, profileDataDir;
import orglistremo.thumb.db.connection : openThumbsDatabaseReadOnly;
import orglistremo.thumb.model : parseSizeToken, parseThumbFormat;
import std.getopt : config, getopt;
import std.stdio : stderr, writefln, writeln;

version (unittest) {
  import orglistremo.app_version;
  import orglistremo.db;
  import orglistremo.internal.assets;
  import orglistremo.internal.os;
  import orglistremo.internal.testutil;
  import orglistremo.model;
  import orglistremo.output;
  import orglistremo.pattern;
  import orglistremo.sync;
} else {
  int main(string[] args) {
    return runApp(args);
  }
}

package(orglistremo):

int runApp(string[] args) {
  CliGlobalOptions globals;
  if (!parseGlobalOptions(args, globals)) {
    return 1;
  }

  if (globals.showHelp || args.length <= 1 || args[1] == "help") {
    printUsage();
    return 0;
  }

  if (args[1].length > 0 && args[1][0] == '-') {
    stderr.writefln("Unrecognized option '%s'. Run 'listremo help'.", args[1]);
    return 1;
  }

  OutputOptions opts;
  if (!buildOutputOptions(globals, opts)) {
    return 1;
  }

  if (opts.thumbs.thumbsDbPath.length > 0 &&
      !verifyThumbsDbReadable(
        opts.thumbs.thumbsDbPath, opts.thumbs.busyTimeoutMs
      )) {
    return 1;
  }

  DbContext ctx;
  if (!openAppDatabase(globals, ctx)) {
    return 1;
  }
  scope (exit) {
    ctx.db.close();
  }

  try {
    return dispatchCommand(ctx, args[1 .. $], opts);
  } catch (Exception e) {
    stderr.writefln("Error: %s", e.msg);
    return 1;
  }
}

int dispatchCommand(
  ref DbContext ctx,
  string[] subArgs,
  in OutputOptions opts
) {
  const string subcmd = subArgs[0];
  switch (subcmd) {
    case "root":
      return handleRootCommand(ctx, subArgs, opts);
    case "ignore":
      return handleIgnoreCommand(ctx, subArgs, opts);
    case "ignore-delete":
      return handleIgnoreDeleteCommand(ctx, subArgs, opts);
    case "sync":
      return handleSyncCommand(ctx, subArgs, opts);
    case "import":
      return handleImportCommand(ctx, subArgs, opts);
    case "migrate":
      return handleMigrateCommand(ctx, subArgs, opts);
    case "list":
    case "files":
      return handleListCommand(ctx.db, subArgs, opts);
    case "duplicates":
      return handleDuplicatesCommand(ctx.db, subArgs, opts);
    case "unique":
      return handleUniqueCommand(ctx.db, subArgs, opts);
    case "help":
      printUsage();
      return 0;
    default:
      stderr.writefln(
        "Unknown subcommand '%s'. Run 'listremo help'.", subcmd
      );
      return 1;
  }
}

private:

struct CliGlobalOptions {
  string cliDb;
  string formatStr = "console";
  bool csvFlag;
  bool htmlFlag;
  string outputPath;
  string thumbsDb;
  string thumbsDataDir;
  string thumbSizeStr;
  string thumbFormatStr;
  string colorStr = "auto";
  bool fullHash;
  bool showHelp;
  uint busyTimeoutMs = 60_000;
  Profile profile;
}

bool openAppDatabase(in CliGlobalOptions globals, out DbContext ctx) {
  const string dbPath = resolveDbPath(globals.cliDb);
  DbOpenResult openRes;
  try {
    openRes = openDatabaseChecked(dbPath, globals.busyTimeoutMs);
  } catch (Exception e) {
    stderr.writefln("Failed to open database '%s': %s", dbPath, e.msg);
    return false;
  }

  if (openRes.isReadOnly) {
    printSchemaMismatchWarning(openRes.dbSchemaVersion);
  }

  ctx = DbContext(
    openRes.db,
    dbPath,
    openRes.dbSchemaVersion,
    openRes.isReadOnly,
    globals.busyTimeoutMs
  );
  return true;
}

void printSchemaMismatchWarning(int dbSchemaVer) {
  stderr.writefln(
    "Warning: Database schema version (%d) does not match " ~
    "application schema version (%d).",
    dbSchemaVer,
    schemaVersion
  );
  stderr.writeln(
    "Working in read-only mode. " ~
    "Run 'listremo migrate' to update the database."
  );
}

bool parseGlobalOptions(ref string[] args, out CliGlobalOptions globals) {
  if (!extractProfile(args, globals.profile)) {
    return false;
  }
  applyProfileDefaults(globals);

  try {
    getopt(
      args,
      config.passThrough,
      config.caseSensitive,
      // --profile is handled by extractProfile
      "db", "Path to SQLite database", &globals.cliDb,
      "format", "Output format (console, csv, html)", &globals.formatStr,
      "csv", "Shortcut for --format csv", &globals.csvFlag,
      "html", "Shortcut for --format html", &globals.htmlFlag,
      "output|o", "Write formatted output to file", &globals.outputPath,
      "thumbs-db", "Path to thumbnails SQLite DB (HTML only)",
      &globals.thumbsDb,
      "thumb-size", "Thumbnail size filter (preset or pixels)",
      &globals.thumbSizeStr,
      "thumb-format", "Thumbnail format filter (webp, jpeg, png, jxl)",
      &globals.thumbFormatStr,
      "thumbs-data-dir", "Directory for external thumbnails",
      &globals.thumbsDataDir,
      "color", "Color mode (auto, always, never)", &globals.colorStr,
      "full-hash", "Display full 64-char SHA256 in console", &globals.fullHash,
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

/// Must run before command line options are parsed, so that they override the
/// profile. Thumbnail settings are applied later by withProfileThumbs.
void applyProfileDefaults(ref CliGlobalOptions globals) {
  const Profile profile = globals.profile;
  globals.cliDb = profile.db;
  if (profile.format.length > 0) {
    globals.formatStr = profile.format;
  }
  if (profile.color.length > 0) {
    globals.colorStr = profile.color;
  }
  globals.fullHash = profile.fullHash.get(globals.fullHash);
  globals.busyTimeoutMs = profile.busyTimeoutMs.get(globals.busyTimeoutMs);
}

/// Fills thumbnail options missing on the command line from the profile. They
/// are ignored for output which does not support thumbnails.
CliGlobalOptions withProfileThumbs(
  in CliGlobalOptions globals,
  OutputFormat format
) {
  CliGlobalOptions res = globals;
  if (format != OutputFormat.html || globals.outputPath.length == 0) {
    return res;
  }
  const Profile profile = globals.profile;
  if (res.thumbsDb.length == 0) {
    res.thumbsDb = profile.thumbsDb;
  }
  if (res.thumbsDb.length == 0) {
    return res;
  }
  if (res.thumbsDataDir.length == 0) {
    res.thumbsDataDir = profileDataDir(profile, globals.thumbsDb);
  }
  if (res.thumbSizeStr.length == 0) {
    res.thumbSizeStr = profile.thumbSize;
  }
  if (res.thumbFormatStr.length == 0) {
    res.thumbFormatStr = profile.thumbFormat;
  }
  return res;
}

bool parseColorMode(string colorStr, out ColorMode colorMode) {
  if (colorStr == "auto") {
    colorMode = ColorMode.autoMode;
    return true;
  }
  if (colorStr == "always") {
    colorMode = ColorMode.always;
    return true;
  }
  if (colorStr == "never") {
    colorMode = ColorMode.never;
    return true;
  }
  stderr.writefln(
    "Invalid --color '%s'. Valid values: auto, always, never.",
    colorStr
  );
  return false;
}

bool buildOutputOptions(
  in CliGlobalOptions globals,
  out OutputOptions opts
) {
  OutputFormat parsedFormat;
  if (!parseChoice(globals.formatStr, parsedFormat, "--format")) {
    return false;
  }

  if (globals.csvFlag && globals.htmlFlag) {
    stderr.writeln("Error: Cannot specify both --csv and --html.");
    return false;
  }

  ColorMode colorMode;
  if (!parseColorMode(globals.colorStr, colorMode)) {
    return false;
  }

  if (globals.htmlFlag) {
    opts.format = OutputFormat.html;
  } else if (globals.csvFlag) {
    opts.format = OutputFormat.csv;
  } else {
    opts.format = parsedFormat;
  }

  opts.styler.enabled = (opts.format == OutputFormat.console)
    && (opts.outputPath.length == 0)
    && shouldColorize(colorMode);
  opts.fullHash = globals.fullHash;
  opts.outputPath = globals.outputPath;
  return populateThumbOptions(withProfileThumbs(globals, opts.format), opts);
}

bool populateThumbOptions(
  in CliGlobalOptions globals,
  ref OutputOptions opts
) {
  const bool hasThumbsDb = globals.thumbsDb.length > 0;
  if (!hasThumbsDb) {
    if (globals.thumbSizeStr.length > 0) {
      stderr.writeln("Error: --thumb-size requires --thumbs-db.");
      return false;
    }
    if (globals.thumbFormatStr.length > 0) {
      stderr.writeln("Error: --thumb-format requires --thumbs-db.");
      return false;
    }
    if (globals.thumbsDataDir.length > 0) {
      stderr.writeln("Error: --thumbs-data-dir requires --thumbs-db.");
      return false;
    }
    return true;
  }

  if (opts.format != OutputFormat.html) {
    stderr.writeln(
      "Error: --thumbs-db is only supported with HTML output " ~
      "(--html or --format html)."
    );
    return false;
  }
  if (globals.outputPath.length == 0) {
    stderr.writeln(
      "Error: --thumbs-db requires -o / --output <path> for HTML output."
    );
    return false;
  }

  opts.thumbs.thumbsDbPath = globals.thumbsDb;
  opts.thumbs.dataDir = resolveThumbsDataDir(
    globals.thumbsDb, globals.thumbsDataDir
  );
  opts.thumbs.busyTimeoutMs = globals.busyTimeoutMs;

  if (globals.thumbSizeStr.length > 0) {
    if (!parseSizeToken(globals.thumbSizeStr, opts.thumbs.size)) {
      stderr.writefln(
        "Error: Invalid --thumb-size '%s'.", globals.thumbSizeStr
      );
      return false;
    }
    opts.thumbs.hasSize = true;
  }
  if (globals.thumbFormatStr.length > 0) {
    if (!parseThumbFormat(globals.thumbFormatStr, opts.thumbs.format)) {
      stderr.writefln(
        "Error: Invalid --thumb-format '%s'.", globals.thumbFormatStr
      );
      return false;
    }
    opts.thumbs.hasFormat = true;
  }
  return true;
}

bool verifyThumbsDbReadable(string thumbsDbPath, uint busyTimeoutMs) {
  Database tdb;
  int dbVer;
  string errMsg;
  if (!openThumbsDatabaseReadOnly(
    thumbsDbPath, busyTimeoutMs, tdb, dbVer, errMsg
  )) {
    stderr.writefln("Error: %s", errMsg);
    return false;
  }
  tdb.close();
  return true;
}

unittest {
  import orglistremo.db.backup : proposeBackupPath, writeDatabaseBackup;
  import orglistremo.db.connection : openDatabase, readDbSchemaVersion;
  import orglistremo.db.repo : EntryRepository, RootRepository;
  import orglistremo.db.repo_locks :
    LockRequest, SyncLockInfo, SyncLockRepository;
  import orglistremo.internal.os : getLocalHostName;
  import orglistremo.internal.testutil :
    createLegacyV0Db, LegacyV0Options, TempDir;
  import orglistremo.model : Entry, Root;
  import std.exception : assertThrown;
  import std.file : mkdirRecurse, write;
  import std.path : buildPath;
  import std.process : execute, thisProcessID;

  // Test global options parsing
  string[] validArgs = ["listremo", "--format", "csv", "--color", "never"];
  CliGlobalOptions globals;
  assert(parseGlobalOptions(validArgs, globals));
  assert(globals.formatStr == "csv");
  assert(globals.colorStr == "never");

  OutputOptions opts;
  assert(buildOutputOptions(globals, opts));
  assert(opts.format == OutputFormat.csv);
  assert(!opts.styler.enabled);

  // Test html format and flags
  string[] htmlArgs = ["listremo", "--format", "html"];
  CliGlobalOptions htmlGlobals;
  assert(parseGlobalOptions(htmlArgs, htmlGlobals));
  assert(htmlGlobals.formatStr == "html");
  OutputOptions htmlOpts;
  assert(buildOutputOptions(htmlGlobals, htmlOpts));
  assert(htmlOpts.format == OutputFormat.html);

  string[] htmlFlagArgs = ["listremo", "--html"];
  CliGlobalOptions htmlFlagGlobals;
  assert(parseGlobalOptions(htmlFlagArgs, htmlFlagGlobals));
  assert(htmlFlagGlobals.htmlFlag);
  OutputOptions htmlFlagOpts;
  assert(buildOutputOptions(htmlFlagGlobals, htmlFlagOpts));
  assert(htmlFlagOpts.format == OutputFormat.html);

  // Test profile defaults, command line overrides and thumbnail settings
  {
    TempDir profTmp = TempDir("app_profile");
    const string prof = profTmp.subPath("my.json");
    write(prof, `{"db": "a.db", "thumbs-db": "t.db", "thumb-size": 128,
      "thumbs-data-dir": "td", "format": "csv", "full-hash": true}`);

    string[] profArgs = ["listremo", "-p", prof, "list"];
    CliGlobalOptions g;
    assert(parseGlobalOptions(profArgs, g));
    assert(profArgs == ["listremo", "list"]);
    assert(g.cliDb == profTmp.subPath("a.db"));
    OutputOptions o;
    assert(buildOutputOptions(g, o));
    assert(o.format == OutputFormat.csv && o.fullHash);
    assert(o.thumbs.thumbsDbPath.length == 0);

    profArgs = [
      "listremo", "--db", "b.db", "--html", "-o", "r.html",
      "--full-hash=false", "--profile", prof, "list"
    ];
    assert(parseGlobalOptions(profArgs, g));
    assert(g.cliDb == "b.db");
    assert(buildOutputOptions(g, o));
    assert(o.format == OutputFormat.html && !o.fullHash);
    assert(o.thumbs.thumbsDbPath == profTmp.subPath("t.db"));
    assert(o.thumbs.dataDir == profTmp.subPath("td"));
    assert(o.thumbs.hasSize && o.thumbs.size == 128);

    g.thumbsDb = "/other/thumbs.db";
    assert(buildOutputOptions(g, o));
    assert(o.thumbs.thumbsDbPath == "/other/thumbs.db");
    assert(o.thumbs.dataDir != profTmp.subPath("td"));

    // Typed --thumbs-db is still rejected without HTML output
    profArgs = ["listremo", "-p", prof, "--thumbs-db", "t.db", "list"];
    assert(parseGlobalOptions(profArgs, g));
    assert(!buildOutputOptions(g, o));
  }

  // Test conflicting csv and html flags
  string[] formatConflictArgs = ["listremo", "--csv", "--html"];
  CliGlobalOptions conflictGlobals;
  assert(parseGlobalOptions(formatConflictArgs, conflictGlobals));
  OutputOptions conflictOpts;
  assert(!buildOutputOptions(conflictGlobals, conflictOpts));

  // Test invalid global options
  globals.formatStr = "xml";
  assert(!buildOutputOptions(globals, opts));
  globals.formatStr = "console";
  globals.colorStr = "rainbow";
  assert(!buildOutputOptions(globals, opts));

  // Test command execution on memory db
  Database db = openDatabase(":memory:");
  DbContext ctx = DbContext(db, ":memory:", schemaVersion, false);
  OutputOptions testOpts;
  testOpts.styler.enabled = false;

  TempDir syncTempDir = TempDir("app_sync");

  assert(
    handleRootCommand(
      ctx, ["root", "add", "r_temp", syncTempDir.path], testOpts
    ) == 0
  );
  assert(
    handleSyncCommand(
      ctx, ["sync", "r_temp", "--no-progress"], testOpts
    ) == 0
  );

  // Inject entry into DB
  RootRepository rootRepo = RootRepository(db);
  Root rTemp;
  assert(rootRepo.findByName("r_temp", rTemp));
  EntryRepository entryRepo = EntryRepository(db);
  Entry dummy;
  dummy.rootId = rTemp.id;
  dummy.rootName = rTemp.name;
  dummy.relPath = "f.txt";
  dummy.name = "f.txt";
  dummy.isDir = false;
  dummy.size = 5;
  dummy.mtime = 1000;
  dummy.sha256 = "abc";
  entryRepo.saveSyncEntries(rTemp.id, [dummy], 1000);
  assert(entryRepo.hasCatalogedEntries(rTemp.id));

  // Sync without --force -> fatal error, returns 1
  assert(
    handleSyncCommand(
      ctx, ["sync", "r_temp", "--no-progress"], testOpts
    ) == 1
  );
  assert(entryRepo.hasCatalogedEntries(rTemp.id));

  // Sync with --force -> succeeds, returns 0
  assert(
    handleSyncCommand(
      ctx, ["sync", "r_temp", "--force", "--no-progress"], testOpts
    ) == 0
  );
  assert(!entryRepo.hasCatalogedEntries(rTemp.id));

  // Test sync continues on unreadable file and returns 1
  write(syncTempDir.subPath("ok.txt"), "good content");
  write(syncTempDir.subPath("bad.txt"), "secret content");
  execute(["chmod", "000", syncTempDir.subPath("bad.txt")]);
  scope (exit) {
    execute(["chmod", "644", syncTempDir.subPath("bad.txt")]);
  }

  assert(
    handleSyncCommand(
      ctx, ["sync", "r_temp", "--no-progress"], testOpts
    ) == 1
  );
  const rEntries = entryRepo.listEntriesByRootId(rTemp.id);
  bool foundOk = false;
  foreach (ref e; rEntries) {
    if (e.relPath == "ok.txt") {
      foundOk = true;
    }
  }
  assert(foundOk);

  // Test backup path proposal and read-only / migration workflow
  TempDir migDir = TempDir("app_migrate");
  const dbFile = migDir.subPath("catalog.db");
  const backup1 = migDir.subPath("catalog-backup-1.db");
  const backup2 = migDir.subPath("catalog-backup-2.db");

  assert(proposeBackupPath(dbFile) == backup1);
  write(backup1, "existing backup");
  assert(proposeBackupPath(dbFile) == backup2);

  createLegacyV0Db(
    dbFile, LegacyV0Options("old_root", "/mnt/old", 1650000000)
  );

  DbOpenResult openRes = openDatabaseChecked(dbFile);
  assert(openRes.isReadOnly);
  assert(openRes.dbSchemaVersion == 0);

  DbContext roCtx = DbContext(
    openRes.db, dbFile, openRes.dbSchemaVersion, openRes.isReadOnly
  );

  // Read-only commands succeed
  assert(dispatchCommand(roCtx, ["root", "list"], testOpts) == 0);
  assert(dispatchCommand(roCtx, ["list", "old_root"], testOpts) == 0);
  assert(dispatchCommand(roCtx, ["duplicates"], testOpts) == 0);
  assert(dispatchCommand(roCtx, ["unique"], testOpts) == 0);

  // Editing commands are blocked in read-only mode
  assert(
    dispatchCommand(roCtx, ["root", "add", "r2", "/mnt/r2"], testOpts) == 1
  );
  assert(
    dispatchCommand(roCtx, ["root", "remove", "old_root"], testOpts) == 1
  );
  assert(
    dispatchCommand(
      roCtx, ["root", "set-path", "old_root", "/mnt/new"], testOpts
    ) == 1
  );
  assert(dispatchCommand(roCtx, ["sync", "old_root"], testOpts) == 1);

  const roBackupDir = buildPath(migDir, "unwritable_dir");
  mkdirRecurse(roBackupDir);
  execute(["chmod", "500", roBackupDir]);
  const badBackupPath = buildPath(roBackupDir, "backup.db");
  assertThrown!Exception(writeDatabaseBackup(roCtx.db, badBackupPath));
  assert(readDbSchemaVersion(roCtx.db) == 0);

  // Migrate with --no-backup upgrades schema and unlocks write commands
  assert(dispatchCommand(roCtx, ["migrate", "--no-backup"], testOpts) == 0);
  assert(!roCtx.isReadOnly);
  assert(roCtx.dbSchemaVersion == schemaVersion);
  assert(readDbSchemaVersion(roCtx.db) == schemaVersion);

  // Calling migrate again when already up to date succeeds as no-op
  assert(dispatchCommand(roCtx, ["migrate", "--no-backup"], testOpts) == 0);

  // Editing command now works
  assert(
    dispatchCommand(roCtx, ["root", "add", "r2", "/mnt/r2"], testOpts) == 0
  );

  // Test root sync lock, stale lock auto-break, and --break-lock
  const testRootPath = buildPath(migDir, "sync_lock_test_dir");
  mkdirRecurse(testRootPath);
  assert(
    dispatchCommand(
      roCtx, ["root", "add", "lock_root", testRootPath], testOpts
    ) == 0
  );

  Root lockRoot;
  assert(RootRepository(roCtx.db).findByName("lock_root", lockRoot));

  SyncLockRepository lockRepo = SyncLockRepository(roCtx.db);
  SyncLockInfo existing;

  assert(
    lockRepo.acquireLock(
      LockRequest(lockRoot.id, thisProcessID, getLocalHostName(), 1700000000),
      existing
    )
  );
  assert(
    dispatchCommand(
      roCtx, ["sync", "lock_root", "--no-backup"], testOpts
    ) == 1
  );
  assert(
    dispatchCommand(
      roCtx, ["sync", "lock_root", "--break-lock", "--no-backup"], testOpts
    ) == 0
  );

  version (Posix) {
    assert(
      lockRepo.acquireLock(
        LockRequest(lockRoot.id, 99_999_999, getLocalHostName(), 1700000000),
        existing
      )
    );
    assert(
      dispatchCommand(
        roCtx, ["sync", "lock_root", "--no-backup"], testOpts
      ) == 0
    );
  }

  roCtx.db.close();
}

unittest {
  import orglistremo.db.connection : openDatabase;
  import orglistremo.internal.testutil : TempDir;
  import std.file : mkdirRecurse;

  TempDir appTestDir = TempDir("app_pattern");
  const d1 = appTestDir.subPath("d1");
  const d2 = appTestDir.subPath("d2");
  mkdirRecurse(d1);
  mkdirRecurse(d2);

  Database db = openDatabase(":memory:");
  DbContext ctx = DbContext(db, ":memory:", schemaVersion, false, 60_000);
  OutputOptions opts;
  opts.format = OutputFormat.console;

  // 1. Test root add and root list [pattern]
  assert(dispatchCommand(ctx, ["root", "add", "alpha_1", d1], opts) == 0);
  assert(dispatchCommand(ctx, ["root", "add", "alpha_2", d2], opts) == 0);
  assert(dispatchCommand(ctx, ["root", "add", "beta", d2], opts) == 0);

  assert(dispatchCommand(ctx, ["root", "list"], opts) == 0);
  assert(dispatchCommand(ctx, ["root", "list", "alpha%"], opts) == 0);
  assert(dispatchCommand(ctx, ["root", "list", "beta"], opts) == 0);
  assert(dispatchCommand(ctx, ["root", "list", "nonexistent%"], opts) == 0);
  assert(dispatchCommand(ctx, ["root", "list", "too", "many"], opts) == 1);

  // 2. Test sync with pattern
  assert(dispatchCommand(ctx, ["sync", "alpha%", "--no-progress"], opts) == 1);
  assert(
    dispatchCommand(
      ctx, ["sync", "--all", "alpha%", "--dry-run", "--no-progress"], opts
    ) == 0
  );
  assert(
    dispatchCommand(
      ctx, ["sync", "--all", "alpha%", "--no-progress"], opts
    ) == 0
  );
  assert(
    dispatchCommand(
      ctx, ["sync", "beta", "--dry-run", "--no-progress"], opts
    ) == 0
  );
  assert(dispatchCommand(ctx, ["sync", "beta", "--no-progress"], opts) == 0);
  assert(dispatchCommand(ctx, ["sync", "b%", "--no-progress"], opts) == 0);
  assert(
    dispatchCommand(
      ctx, ["sync", "nonexistent%", "--no-progress"], opts
    ) == 1
  );
  assert(
    dispatchCommand(
      ctx, ["sync", "--all", "nonexistent%", "--no-progress"], opts
    ) == 1
  );

  // 3. Test list with pattern
  assert(dispatchCommand(ctx, ["list", "%"], opts) == 0);
  assert(dispatchCommand(ctx, ["list", ":"], opts) == 0);
  assert(dispatchCommand(ctx, ["list", "alpha%"], opts) == 0);
  assert(dispatchCommand(ctx, ["list", "alpha_1:%"], opts) == 0);
  assert(dispatchCommand(ctx, ["list", "nonexistent%"], opts) == 1);
  assert(dispatchCommand(ctx, ["list", "nonexistent"], opts) == 1);

  // 4. Test list with --glob and --hash
  assert(dispatchCommand(ctx, ["list"], opts) == 1);
  assert(dispatchCommand(ctx, ["list", "--glob"], opts) == 1);
  assert(dispatchCommand(ctx, ["list", "--hash"], opts) == 1);
  assert(dispatchCommand(ctx, ["list", "alpha_1", "--hash"], opts) == 1);
  assert(
    dispatchCommand(ctx, ["list", "--hash", "0", "alpha_1"], opts) == 1
  );
  assert(dispatchCommand(ctx, ["list", "alpha%", "beta"], opts) == 0);
  assert(dispatchCommand(ctx, ["list", "alpha%", "nonexistent"], opts) == 1);
  assert(dispatchCommand(ctx, ["list", "--hash", "0"], opts) == 0);
  assert(dispatchCommand(ctx, ["list", "--hash", "e3b0%"], opts) == 0);
  assert(
    dispatchCommand(ctx, ["list", "alpha_1", "--hash", "0"], opts) == 0
  );
  assert(
    dispatchCommand(
      ctx, ["list", "alpha_1:/", "beta", "--hash", "0"], opts
    ) == 0
  );
  assert(dispatchCommand(ctx, ["list", "alpha*", "--glob"], opts) == 0);
  assert(
    dispatchCommand(
      ctx, ["list", "alpha_[12]", "beta", "--glob"], opts
    ) == 0
  );
  assert(dispatchCommand(ctx, ["list", "alpha_1:*", "--glob"], opts) == 0);
  assert(dispatchCommand(ctx, ["list", ":*", "--glob"], opts) == 0);
  assert(dispatchCommand(ctx, ["list", "ALPHA*", "--glob"], opts) == 1);
  assert(
    dispatchCommand(
      ctx, ["list", "alpha*", "--glob", "--hash", "0"], opts
    ) == 0
  );
  assert(
    dispatchCommand(ctx, ["list", "--glob", "--hash", "0"], opts) == 0
  );
  assert(dispatchCommand(ctx, ["files", "--hash", "0"], opts) == 0);

  // 5. Test duplicates with pattern(s) and --glob
  assert(dispatchCommand(ctx, ["duplicates", "alpha%"], opts) == 0);
  assert(dispatchCommand(ctx, ["duplicates", "alpha%", "beta"], opts) == 0);
  assert(dispatchCommand(ctx, ["duplicates", "alpha*", "--glob"], opts) == 0);
  assert(
    dispatchCommand(
      ctx, ["duplicates", "alpha_[12]", "beta", "--glob"], opts
    ) == 0
  );
  assert(dispatchCommand(ctx, ["duplicates", "alpha_1:/"], opts) == 0);
  assert(dispatchCommand(ctx, ["duplicates", ":/", "--glob"], opts) == 0);
  assert(dispatchCommand(ctx, ["duplicates", "ALPHA*", "--glob"], opts) == 1);
  assert(dispatchCommand(ctx, ["duplicates", "nonexistent%"], opts) == 1);
  assert(dispatchCommand(ctx, ["duplicates", "nonexistent"], opts) == 1);
  assert(
    dispatchCommand(ctx, ["duplicates", "alpha%", "nonexistent"], opts) == 1
  );

  // 6. Test unique with pattern(s) and --glob
  assert(dispatchCommand(ctx, ["unique", "alpha%"], opts) == 0);
  assert(dispatchCommand(ctx, ["unique", "alpha%", "beta"], opts) == 0);
  assert(dispatchCommand(ctx, ["unique", "alpha*", "--glob"], opts) == 0);
  assert(
    dispatchCommand(
      ctx, ["unique", "alpha_[12]", "beta", "--glob"], opts
    ) == 0
  );
  assert(dispatchCommand(ctx, ["unique", "alpha_1:/"], opts) == 0);
  assert(dispatchCommand(ctx, ["unique", ":/", "--glob"], opts) == 0);
  assert(dispatchCommand(ctx, ["unique", "ALPHA*", "--glob"], opts) == 1);
  assert(dispatchCommand(ctx, ["unique", "nonexistent%"], opts) == 1);
  assert(dispatchCommand(ctx, ["unique", "nonexistent"], opts) == 1);
  assert(
    dispatchCommand(ctx, ["unique", "alpha%", "nonexistent"], opts) == 1
  );

  // 7. Test ignore and ignore-delete commands
  assert(dispatchCommand(ctx, ["ignore", "alpha%"], opts) == 0);
  assert(dispatchCommand(ctx, ["ignore-delete", "alpha%"], opts) == 0);
}

unittest {
  import orglistremo.db.connection : openDatabase;
  import orglistremo.db.repo : EntryRepository, RootRepository;
  import orglistremo.internal.testutil : TempDir;
  import orglistremo.model : Entry, EntryParams, makeEntry;
  import orglistremo.thumb.db.connection : openThumbsDatabaseChecked;
  import orglistremo.thumb.db.repo : ThumbRepository;
  import orglistremo.thumb.model : StorageKind, ThumbFormat, ThumbRecord;
  import orglistremo.thumb.storage :
    buildThumbRelPath, resolveExternalPath, writeFileAtomic;
  import std.algorithm.searching : canFind;
  import std.file : exists, mkdirRecurse, readText, write;
  import std.path : buildPath;

  // Validate thumbnail option combinations
  CliGlobalOptions g;
  OutputOptions o;
  g.thumbSizeStr = "128";
  assert(!buildOutputOptions(g, o));
  g = CliGlobalOptions.init;
  g.thumbFormatStr = "webp";
  assert(!buildOutputOptions(g, o));
  g = CliGlobalOptions.init;
  g.thumbsDataDir = "/tmp/d";
  assert(!buildOutputOptions(g, o));
  g = CliGlobalOptions.init;
  g.thumbsDb = "/tmp/t.db";
  assert(!buildOutputOptions(g, o)); // not html
  g.htmlFlag = true;
  assert(!buildOutputOptions(g, o)); // missing -o
  g.outputPath = "/tmp/out.html";
  assert(buildOutputOptions(g, o));
  assert(!o.thumbs.hasSize && !o.thumbs.hasFormat);
  g.thumbSizeStr = "bogus";
  assert(!buildOutputOptions(g, o));
  g.thumbSizeStr = "normal";
  g.thumbFormatStr = "gif";
  assert(!buildOutputOptions(g, o));
  g.thumbFormatStr = "jpg";
  assert(buildOutputOptions(g, o));
  assert(o.thumbs.hasSize && o.thumbs.size == 128);
  assert(o.thumbs.hasFormat && o.thumbs.format == ThumbFormat.jpeg);

  // End-to-end HTML thumbnail report test
  TempDir tmp = TempDir("app_html_thumbs");
  const string rootDir = tmp.subPath("photos");
  mkdirRecurse(rootDir);
  const string catDbPath = tmp.subPath("catalog.db");
  const string thumbsDbPath = tmp.subPath("thumbs.db");
  const string dataDir = tmp.subPath("thumbs_data");
  const string sha1 =
    "1111111111111111111111111111111111111111111111111111111111111111";
  const string sha2 =
    "2222222222222222222222222222222222222222222222222222222222222222";

  Database cdb = openDatabase(catDbPath);
  const long rid = RootRepository(cdb).addRoot("photos", rootDir);
  Entry e1 = makeEntry(
    EntryParams(0, rid, "photos", "a.jpg", false, 10, 1, sha1)
  );
  Entry e2 = makeEntry(
    EntryParams(0, rid, "photos", "b.jpg", false, 10, 2, sha1)
  );
  Entry e3 = makeEntry(
    EntryParams(0, rid, "photos", "c.png", false, 20, 3, sha2)
  );
  EntryRepository(cdb).saveSyncEntries(rid, [e1, e2, e3], 1);
  cdb.close();

  const string extRel = buildThumbRelPath(sha2, 512, ThumbFormat.jpeg);
  writeFileAtomic(resolveExternalPath(dataDir, extRel), [9, 8, 7]);
  Database tdb = openThumbsDatabaseChecked(thumbsDbPath).db;
  ThumbRecord r1 = ThumbRecord(
    sha1, 256, ThumbFormat.webp, 256, 200, 3, 80,
    StorageKind.db, null, [1, 2, 3], 1
  );
  ThumbRecord r2 = ThumbRecord(
    sha2, 512, ThumbFormat.jpeg, 512, 300, 3, 80,
    StorageKind.dir, extRel, null, 1
  );
  ThumbRepository(tdb).upsertBatch([r1, r2]);
  tdb.close();

  // Missing thumbs.db fails fast without overwriting existing report file
  const string reportPath = tmp.subPath("report.html");
  write(reportPath, "keep-me");
  assert(runApp([
    "listremo", "--db", catDbPath, "--html", "-o", reportPath,
    "--thumbs-db", tmp.subPath("nope.db"), "list", "photos"
  ]) == 1);
  assert(readText(reportPath) == "keep-me");

  // list with best-available thumbnails (inline + external)
  assert(runApp([
    "listremo", "--db", catDbPath, "--html", "-o", reportPath,
    "--thumbs-db", thumbsDbPath, "list", "photos"
  ]) == 0);
  const string imgDir = tmp.subPath("report_img");
  assert(exists(buildPath(imgDir, sha1 ~ ".webp")));
  assert(exists(buildPath(imgDir, sha2 ~ ".jpg")));
  const string listHtml = readText(reportPath);
  assert(listHtml.canFind("report_img/" ~ sha1 ~ ".webp"));
  assert(listHtml.canFind("report_img/" ~ sha2 ~ ".jpg"));

  // duplicates with strict --thumb-format webp exports only sha1
  const string dupPath = tmp.subPath("dups.html");
  assert(runApp([
    "listremo", "--db", catDbPath, "--html", "-o", dupPath,
    "--thumbs-db", thumbsDbPath, "--thumb-format", "webp", "duplicates"
  ]) == 0);
  const string dupImgDir = tmp.subPath("dups_img");
  assert(exists(buildPath(dupImgDir, sha1 ~ ".webp")));
  assert(!exists(buildPath(dupImgDir, sha2 ~ ".jpg")));
  assert(readText(dupPath).canFind(`alt="Group 1"`));

  // unique with --thumb-size 512 exports sha2
  const string uniqPath = tmp.subPath("uniq.html");
  assert(runApp([
    "listremo", "--db", catDbPath, "--html", "-o", uniqPath,
    "--thumbs-db", thumbsDbPath, "--thumb-size", "512", "unique"
  ]) == 0);
  assert(exists(buildPath(tmp.subPath("uniq_img"), sha2 ~ ".jpg")));

  // root list does not create _img directory
  const string rootsPath = tmp.subPath("roots.html");
  assert(runApp([
    "listremo", "--db", catDbPath, "--html", "-o", rootsPath,
    "--thumbs-db", thumbsDbPath, "root", "list"
  ]) == 0);
  assert(exists(rootsPath));
  assert(!exists(tmp.subPath("roots_img")));
}
