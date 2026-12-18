module orglistremo.output.thumbs;

import d2sqlite3 : Database;
import orglistremo.model : emptyHash;
import orglistremo.output.options : OutputThumbOptions;
import orglistremo.thumb.db.connection : openThumbsDatabaseReadOnly;
import orglistremo.thumb.db.repo : ThumbQuery, ThumbRepository;
import orglistremo.thumb.db.schema_version : thumbSchemaVersion;
import orglistremo.thumb.model :
  formatExtension, StorageKind, ThumbRecord;
import orglistremo.thumb.storage : resolveExternalPath, writeFileAtomic;
import std.file : exists, read;
import std.path : baseName, buildPath, stripExtension;
import std.stdio : stderr, writefln;
import std.uri : encodeComponent;

package(orglistremo):

struct ExportedThumb {
  string href;
  uint width;
  uint height;
}

string resolveHtmlThumbDir(string htmlOutputPath) @safe pure {
  return stripExtension(htmlOutputPath) ~ "_img";
}

string resolveHtmlThumbDirHref(string thumbDir) @safe pure {
  return encodeComponent(baseName(thumbDir));
}

final class HtmlThumbExporter {
  static bool open(
    in OutputThumbOptions opts,
    string htmlOutputPath,
    out HtmlThumbExporter exporter,
    out string errorMsg
  ) {
    Database db;
    int dbVer;
    if (!openThumbsDatabaseReadOnly(
      opts.thumbsDbPath, opts.busyTimeoutMs, db, dbVer, errorMsg
    )) {
      return false;
    }
    if (dbVer != thumbSchemaVersion) {
      stderr.writefln(
        "Warning: Thumbnail DB schema version (%d) differs from expected (%d).",
        dbVer,
        thumbSchemaVersion
      );
    }
    const string exportDir = resolveHtmlThumbDir(htmlOutputPath);
    const string exportDirHref = resolveHtmlThumbDirHref(exportDir);
    ThumbRepository repo = ThumbRepository(db);
    ThumbQuery filter;
    filter.maxSize = opts.size;
    filter.hasSize = opts.hasSize;
    filter.format = opts.format;
    filter.hasFormat = opts.hasFormat;
    bool[string] hashes = repo.loadMatchingHashes(filter);
    exporter = new HtmlThumbExporter(
      db, opts, exportDir, exportDirHref, hashes
    );
    return true;
  }

  void close() {
    if (!closed) {
      db.close();
      closed = true;
    }
  }

  bool tryExport(string sha256, out ExportedThumb result) {
    if (sha256.length == 0 || sha256 == emptyHash) {
      return false;
    }
    if (const ThumbCacheEntry* cached = sha256 in cache) {
      result = cached.thumb;
      return cached.found;
    }
    if ((sha256 in availableHashes) is null) {
      cache[sha256] = ThumbCacheEntry(false, ExportedThumb.init);
      return false;
    }
    return exportAndCache(sha256, result);
  }

  size_t exportedCount() const @safe pure nothrow @nogc {
    return count;
  }

  string exportDirectory() const @safe pure nothrow @nogc {
    return exportDir;
  }

private:
  this(
    Database db,
    in OutputThumbOptions opts,
    string exportDir,
    string exportDirHref,
    bool[string] availableHashes
  ) {
    this.db = db;
    this.opts = opts;
    this.exportDir = exportDir;
    this.exportDirHref = exportDirHref;
    this.availableHashes = availableHashes;
  }

  bool exportAndCache(string sha256, out ExportedThumb result) {
    ThumbRepository repo = ThumbRepository(db);
    ThumbQuery query;
    query.sha256 = sha256;
    query.maxSize = opts.size;
    query.hasSize = opts.hasSize;
    query.format = opts.format;
    query.hasFormat = opts.hasFormat;

    ThumbRecord rec;
    if (!repo.findBestThumbnail(query, rec)) {
      cache[sha256] = ThumbCacheEntry(false, ExportedThumb.init);
      return false;
    }

    const(ubyte)[] bytes;
    if (!readThumbBytes(rec, bytes)) {
      cache[sha256] = ThumbCacheEntry(false, ExportedThumb.init);
      return false;
    }

    const string fileName = sha256 ~ "." ~ formatExtension(rec.format);
    const string destPath = buildPath(exportDir, fileName);
    writeFileAtomic(destPath, bytes);

    result = ExportedThumb(
      exportDirHref ~ "/" ~ fileName, rec.width, rec.height
    );
    cache[sha256] = ThumbCacheEntry(true, result);
    count++;
    return true;
  }

  bool readThumbBytes(in ThumbRecord rec, out const(ubyte)[] bytes) {
    if (rec.storageKind == StorageKind.db) {
      bytes = rec.data;
      return true;
    }
    const string src = resolveExternalPath(opts.dataDir, rec.relPath);
    if (!exists(src)) {
      if ((rec.sha256 in warnedMissing) is null) {
        warnedMissing[rec.sha256] = true;
        stderr.writefln(
          "Warning: External thumbnail file missing for %s: %s",
          rec.sha256,
          src
        );
      }
      return false;
    }
    bytes = cast(const(ubyte)[]) read(src);
    return true;
  }

  Database db;
  OutputThumbOptions opts;
  string exportDir;
  string exportDirHref;
  bool[string] availableHashes;
  ThumbCacheEntry[string] cache;
  bool[string] warnedMissing;
  size_t count;
  bool closed;
}

private:

struct ThumbCacheEntry {
  bool found;
  ExportedThumb thumb;
}

unittest {
  import orglistremo.internal.testutil : TempDir;
  import orglistremo.thumb.db.connection : openThumbsDatabaseChecked;
  import orglistremo.thumb.model : ThumbFormat;
  import orglistremo.thumb.storage : buildThumbRelPath;

  assert(resolveHtmlThumbDir("report.html") == "report_img");
  assert(resolveHtmlThumbDir("/tmp/dir/report.html") == "/tmp/dir/report_img");
  assert(resolveHtmlThumbDir("/tmp/dir/report") == "/tmp/dir/report_img");
  assert(
    resolveHtmlThumbDir("/tmp/dir/my report #1.html") ==
      "/tmp/dir/my report #1_img"
  );
  assert(
    resolveHtmlThumbDirHref("/tmp/dir/my report #1_img") ==
      "my%20report%20%231_img"
  );

  TempDir tmp = TempDir("output_thumbs");
  const string thumbsDbPath = tmp.subPath("thumbs.db");
  const string dataDir = tmp.subPath("thumbs_data");
  const string reportPath = tmp.subPath("my report.html");
  const string hInline = "aaaa1111bbbb2222";
  const string hExt = "cccc3333dddd4444";
  const string hMissingExt = "eeee5555ffff6666";

  const string extRel = buildThumbRelPath(hExt, 128, ThumbFormat.jpeg);
  writeFileAtomic(resolveExternalPath(dataDir, extRel), [7, 8, 9]);

  Database tdb = openThumbsDatabaseChecked(thumbsDbPath).db;
  ThumbRepository repo = ThumbRepository(tdb);
  ThumbRecord r1;
  r1.sha256 = hInline;
  r1.maxSize = 256;
  r1.format = ThumbFormat.webp;
  r1.width = 256;
  r1.height = 192;
  r1.byteSize = 3;
  r1.quality = 80;
  r1.storageKind = StorageKind.db;
  r1.data = [1, 2, 3];
  r1.createdAt = 1;

  ThumbRecord r2 = r1;
  r2.sha256 = hExt;
  r2.maxSize = 128;
  r2.format = ThumbFormat.jpeg;
  r2.width = 128;
  r2.height = 64;
  r2.storageKind = StorageKind.dir;
  r2.relPath = extRel;
  r2.data = null;

  ThumbRecord r3 = r2;
  r3.sha256 = hMissingExt;
  r3.relPath = "128/jpeg/ee/ee/missing.jpg";
  repo.upsertBatch([r1, r2, r3]);
  tdb.close();

  OutputThumbOptions opts;
  opts.thumbsDbPath = thumbsDbPath;
  opts.dataDir = dataDir;
  HtmlThumbExporter exp;
  string errMsg;
  assert(HtmlThumbExporter.open(opts, reportPath, exp, errMsg));
  scope (exit) {
    exp.close();
  }

  // Lazy creation: directory does not exist before any export
  assert(!exists(exp.exportDirectory()));

  ExportedThumb et;
  assert(!exp.tryExport("", et));
  assert(!exp.tryExport(emptyHash, et));
  assert(!exp.tryExport("notfound", et));
  assert(!exp.tryExport(hMissingExt, et));
  assert(!exists(exp.exportDirectory()));

  // Inline BLOB export + deduplication
  assert(exp.tryExport(hInline, et));
  assert(et.href == "my%20report_img/" ~ hInline ~ ".webp");
  assert(et.width == 256 && et.height == 192);
  assert(exists(buildPath(exp.exportDirectory(), hInline ~ ".webp")));
  assert(exp.exportedCount() == 1);
  assert(exp.tryExport(hInline, et));
  assert(exp.exportedCount() == 1);

  // External file export
  assert(exp.tryExport(hExt, et));
  assert(et.href == "my%20report_img/" ~ hExt ~ ".jpg");
  assert(et.width == 128 && et.height == 64);
  assert(
    cast(ubyte[]) read(buildPath(exp.exportDirectory(), hExt ~ ".jpg")) ==
      [7, 8, 9]
  );
  assert(exp.exportedCount() == 2);
}
