module orglistremo.thumb.cli.migrate_cmd;

import orglistremo.cli.args : ArgCursor;
import orglistremo.cli.context :
  backupIfRequested, BackupOptions;
import orglistremo.output.options : info, OutputOptions;
import orglistremo.thumb.cli.context : ThumbContext;
import orglistremo.thumb.db.migration : migrateThumbsDatabase;
import orglistremo.thumb.db.schema_version : thumbSchemaVersion;
import std.format : format;
import std.stdio : stderr, writefln;

int handleThumbMigrateCommand(ref ThumbContext ctx, string[] args) {
  bool noBackup = false;
  ArgCursor cur = ArgCursor(args);
  while (!cur.empty()) {
    if (cur.matchFlag("--no-backup")) {
      noBackup = true;
    } else if (cur.isOption()) {
      stderr.writefln("Unknown flag '%s' for migrate.", cur.front());
      return 1;
    } else {
      stderr.writefln("Unexpected argument '%s' for migrate.", cur.front());
      return 1;
    }
  }

  OutputOptions opts;
  if (ctx.dbCtx.dbSchemaVersion == thumbSchemaVersion) {
    info(
      opts,
      format(
        "Thumbnail database schema is already up to date (version %d).",
        thumbSchemaVersion
      )
    );
    return 0;
  }

  if (ctx.dbCtx.dbSchemaVersion < 0 ||
      ctx.dbCtx.dbSchemaVersion > thumbSchemaVersion) {
    stderr.writefln(
      "Error: Cannot migrate thumbnail database from version %d to %d.",
      ctx.dbCtx.dbSchemaVersion,
      thumbSchemaVersion
    );
    return 1;
  }

  if (!backupIfRequested(ctx.dbCtx, BackupOptions(noBackup, opts))) {
    return 1;
  }

  try {
    const int prev = ctx.dbCtx.dbSchemaVersion;
    migrateThumbsDatabase(ctx.dbCtx.db, prev);
    ctx.dbCtx.dbSchemaVersion = thumbSchemaVersion;
    ctx.dbCtx.isReadOnly = false;
    info(
      opts,
      format(
        "Migrated thumbnail database schema from version %d to %d.",
        prev,
        thumbSchemaVersion
      )
    );
    return 0;
  } catch (Exception e) {
    stderr.writefln("Error migrating thumbnail database: %s", e.msg);
    return 1;
  }
}
