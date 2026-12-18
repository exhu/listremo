module orglistremo.thumb.cli.export_cmd;

import orglistremo.cli.args : ArgCursor;
import orglistremo.thumb.cli.context : ThumbContext;
import orglistremo.thumb.db.repo : ThumbRepository;
import orglistremo.thumb.model :
  defaultThumbSize, parseSizeToken, parseThumbFormat, StorageKind, ThumbFormat,
  ThumbKey, ThumbRecord;
import orglistremo.thumb.storage : resolveExternalPath, writeFileAtomic;
import std.file : exists, read;
import std.stdio : stderr, writefln, writeln;

struct ExportArgs {
  string sha256;
  uint maxSize = defaultThumbSize;
  ThumbFormat format = ThumbFormat.webp;
  string outputPath;
  bool printPath;
}

int handleThumbExportCommand(ref ThumbContext ctx, string[] args) {
  ExportArgs parsed;
  if (!parseExportArgs(args, parsed)) {
    return 1;
  }

  ThumbRepository repo = ThumbRepository(ctx.dbCtx.db);
  ThumbRecord rec;
  const ThumbKey key = ThumbKey(parsed.sha256, parsed.maxSize, parsed.format);
  if (!repo.getThumbnail(key, rec)) {
    stderr.writefln(
      "Error: Thumbnail not found for %s (%d, %s).",
      parsed.sha256,
      parsed.maxSize,
      cast(string) parsed.format
    );
    return 1;
  }

  if (parsed.printPath) {
    if (rec.storageKind != StorageKind.dir) {
      stderr.writeln("Error: Thumbnail is stored inline in SQLite (no path).");
      return 1;
    }
    writeln(resolveExternalPath(ctx.dataDir, rec.relPath));
    return 0;
  }

  try {
    if (rec.storageKind == StorageKind.db) {
      writeFileAtomic(parsed.outputPath, rec.data);
    } else {
      const string src = resolveExternalPath(ctx.dataDir, rec.relPath);
      if (!exists(src)) {
        stderr.writefln("Error: External thumbnail file missing: %s", src);
        return 1;
      }
      writeFileAtomic(parsed.outputPath, cast(ubyte[]) read(src));
    }
    return 0;
  } catch (Exception e) {
    stderr.writefln("Error exporting thumbnail: %s", e.msg);
    return 1;
  }
}

private:

bool parseExportArgs(string[] args, out ExportArgs parsed) {
  ArgCursor cur = ArgCursor(args);
  while (!cur.empty()) {
    string val;
    if (cur.matchFlag("--size")) {
      if (!cur.nextValue("--size", val) ||
          !parseSizeToken(val, parsed.maxSize)) {
        stderr.writefln("Invalid --size '%s'.", val);
        return false;
      }
    } else if (cur.matchFlag("--format")) {
      if (!cur.nextValue("--format", val) ||
          !parseThumbFormat(val, parsed.format)) {
        stderr.writefln("Invalid --format '%s'.", val);
        return false;
      }
    } else if (cur.matchFlag("-o", "--output")) {
      if (!cur.nextValue("--output", parsed.outputPath)) {
        return false;
      }
    } else if (cur.matchFlag("--print-path")) {
      parsed.printPath = true;
    } else if (cur.isOption()) {
      stderr.writefln("Unknown flag '%s' for export.", cur.front());
      return false;
    } else if (parsed.sha256.length == 0) {
      parsed.sha256 = cur.take();
    } else {
      stderr.writefln("Unexpected argument '%s' for export.", cur.front());
      return false;
    }
  }
  if (parsed.sha256.length == 0) {
    stderr.writeln("Error: Missing <sha256> argument for export.");
    return false;
  }
  if (parsed.printPath && parsed.outputPath.length > 0) {
    stderr.writeln("Error: Cannot specify both --output and --print-path.");
    return false;
  }
  if (!parsed.printPath && parsed.outputPath.length == 0) {
    stderr.writeln("Error: Specify either --output <path> or --print-path.");
    return false;
  }
  return true;
}
