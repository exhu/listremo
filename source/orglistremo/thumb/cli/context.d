module orglistremo.thumb.cli.context;

import orglistremo.cli.context : DbContext;
import orglistremo.thumb.db.schema_version : thumbSchemaVersion;
import std.stdio : stderr, writefln;

struct ThumbContext {
  DbContext dbCtx;
  string catalogDbPath;
  string dataDir;
}

bool requireThumbsWritable(in DbContext ctx) {
  if (ctx.isReadOnly) {
    stderr.writefln(
      "Error: Command is not available in read-only mode " ~
      "(thumbnail schema version %d, expected %d). " ~
      "Run 'listremo-thumb migrate' first.",
      ctx.dbSchemaVersion,
      thumbSchemaVersion
    );
    return false;
  }
  return true;
}
