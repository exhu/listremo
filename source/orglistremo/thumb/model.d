module orglistremo.thumb.model;

import std.algorithm.iteration : splitter;
import std.algorithm.sorting : sort;
import std.array : Appender, array;
import std.conv : to;
import std.string : lastIndexOf, strip, toLower;

enum uint defaultThumbSize = 256;
enum uint defaultThumbQuality = 80;
enum size_t defaultInlineThreshold = 100 * 1024;
enum uint defaultBatchSize = 16;

enum ThumbFormat : string {
  webp = "webp",
  jpeg = "jpeg",
  png = "png",
  jxl = "jxl"
}

enum StorageMode : string {
  db = "db",
  dir = "dir",
  mixed = "mixed"
}

enum StorageKind : string {
  db = "db",
  dir = "dir"
}

enum StorageFilter : string {
  all = "all",
  db = "db",
  dir = "dir"
}

enum EncoderBackend : string {
  autoBackend = "auto",
  ffmpeg = "ffmpeg"
}

enum MediaFilter : string {
  all = "all",
  image = "image",
  video = "video"
}

struct ThumbKey {
  string sha256;
  uint maxSize;
  ThumbFormat format;
}

struct ThumbExisting {
  ThumbKey key;
  StorageKind storageKind;
  string relPath;
}

struct ThumbRecord {
  string sha256;
  uint maxSize;
  ThumbFormat format;
  uint width;
  uint height;
  ulong byteSize;
  uint quality;
  StorageKind storageKind;
  string relPath;
  ubyte[] data;
  long createdAt;
}

struct ThumbSourceFile {
  string fullPath;
  ulong size;
  long mtime;
}

struct ThumbCandidate {
  string sha256;
  ThumbSourceFile[] sources;
}

struct ThumbStatsRow {
  uint maxSize;
  ThumbFormat format;
  StorageKind storageKind;
  ulong count;
  ulong totalBytes;
}

struct ThumbStats {
  ThumbStatsRow[] rows;
  ulong totalCount;
  ulong dbCount;
  ulong dbBytes;
  ulong dirCount;
  ulong dirBytes;
}

struct GenerateSummary {
  size_t totalCandidates;
  size_t generated;
  size_t skippedExisting;
  size_t skippedOffline;
  size_t skippedStale;
  size_t failed;
  string[] failedFiles;
}

struct PruneSummary {
  size_t removedRows;
  size_t removedFiles;
  size_t missingFiles;
  size_t removedOrphans;
  size_t removedDirs;
  ulong freedBytes;
}

struct ThumbDeleteFilter {
  uint[] sizes;
  ThumbFormat[] formats;
  StorageFilter storage = StorageFilter.all;
}

struct ThumbDeletePlan {
  ulong totalCount() const @safe pure nothrow @nogc {
    return dbCount + dirCount;
  }

  ulong dbCount;
  ulong dbBytes;
  ulong dirCount;
  ulong dirBytes;
}

struct ThumbDeleteResult {
  ulong removedRows;
  string[] externalRelPaths;
}

string formatExtension(ThumbFormat fmt) @safe pure nothrow @nogc {
  final switch (fmt) {
    case ThumbFormat.webp:
      return "webp";
    case ThumbFormat.jpeg:
      return "jpg";
    case ThumbFormat.png:
      return "png";
    case ThumbFormat.jxl:
      return "jxl";
  }
}

bool parseThumbFormat(string raw, out ThumbFormat parsed) @safe pure {
  const string lower = raw.strip().toLower();
  if (lower == "webp") {
    parsed = ThumbFormat.webp;
    return true;
  }
  if (lower == "jpeg" || lower == "jpg") {
    parsed = ThumbFormat.jpeg;
    return true;
  }
  if (lower == "png") {
    parsed = ThumbFormat.png;
    return true;
  }
  if (lower == "jxl" || lower == "jpeg-xl" || lower == "jpegxl") {
    parsed = ThumbFormat.jxl;
    return true;
  }
  return false;
}

bool parseStorageKind(string raw, out StorageKind parsed) @safe pure {
  if (raw == "db") {
    parsed = StorageKind.db;
    return true;
  }
  if (raw == "dir") {
    parsed = StorageKind.dir;
    return true;
  }
  return false;
}

bool parseEncoderBackend(string raw, out EncoderBackend parsed) @safe pure {
  const string lower = raw.strip().toLower();
  if (lower == "auto") {
    parsed = EncoderBackend.autoBackend;
    return true;
  }
  if (lower == "ffmpeg") {
    parsed = EncoderBackend.ffmpeg;
    return true;
  }
  return false;
}

bool isSupportedImageName(string fileName) @safe pure {
  const string ext = fileExtensionLower(fileName);
  return ext == "jpg" || ext == "jpeg" || ext == "jpe" ||
    ext == "png" || ext == "webp" || ext == "jxl";
}

bool isSupportedVideoName(string fileName) @safe pure {
  const string ext = fileExtensionLower(fileName);
  switch (ext) {
    case "mp4", "m4v", "mov", "webm", "mkv", "avi",
         "mpg", "mpeg", "wmv", "flv", "ts", "m2ts",
         "mts", "3gp", "ogv", "vob", "gif":
      return true;
    default:
      return false;
  }
}

bool isSupportedMediaName(
  string fileName,
  MediaFilter filter = MediaFilter.all
) @safe pure {
  final switch (filter) {
    case MediaFilter.all:
      return isSupportedImageName(fileName) || isSupportedVideoName(fileName);
    case MediaFilter.image:
      return isSupportedImageName(fileName);
    case MediaFilter.video:
      return isSupportedVideoName(fileName);
  }
}

bool parseSizeToken(string token, out uint sizeVal) @safe pure {
  const string lower = token.strip().toLower();
  switch (lower) {
    case "tiny":
      sizeVal = 64;
      return true;
    case "normal":
      sizeVal = 128;
      return true;
    case "large":
      sizeVal = 256;
      return true;
    case "xlarge":
      sizeVal = 512;
      return true;
    case "xxlarge":
      sizeVal = 1024;
      return true;
    default:
      break;
  }
  try {
    const uint parsed = to!uint(lower);
    if (parsed > 0 && parsed <= 16_384) {
      sizeVal = parsed;
      return true;
    }
  } catch (Exception) {
  }
  return false;
}

bool parseSizesList(string raw, out uint[] sizes) @safe pure {
  bool[uint] seen;
  Appender!(uint[]) buf;
  foreach (string part; raw.splitter(',')) {
    const string trimmed = part.strip();
    if (trimmed.length == 0) {
      return false;
    }
    uint val;
    if (!parseSizeToken(trimmed, val)) {
      return false;
    }
    if ((val in seen) is null) {
      seen[val] = true;
      buf.put(val);
    }
  }
  uint[] result = buf.data;
  if (result.length == 0) {
    return false;
  }
  result.sort();
  sizes = result;
  return true;
}

bool parseFormatsList(string raw, out ThumbFormat[] formats) @safe pure {
  bool[ThumbFormat] seen;
  Appender!(ThumbFormat[]) buf;
  foreach (string part; raw.splitter(',')) {
    const string trimmed = part.strip();
    if (trimmed.length == 0) {
      return false;
    }
    ThumbFormat val;
    if (!parseThumbFormat(trimmed, val)) {
      return false;
    }
    if ((val in seen) is null) {
      seen[val] = true;
      buf.put(val);
    }
  }
  ThumbFormat[] result = buf.data;
  if (result.length == 0) {
    return false;
  }
  result.sort!((a, b) => cast(string) a < cast(string) b);
  formats = result;
  return true;
}

private:

string fileExtensionLower(string fileName) @safe pure {
  const ptrdiff_t dot = fileName.lastIndexOf('.');
  if (dot < 0 || dot + 1 >= fileName.length) {
    return null;
  }
  return fileName[dot + 1 .. $].toLower();
}

unittest {
  ThumbFormat fmt;
  assert(parseThumbFormat("webp", fmt) && fmt == ThumbFormat.webp);
  assert(parseThumbFormat("JPG", fmt) && fmt == ThumbFormat.jpeg);
  assert(parseThumbFormat("jpeg", fmt) && fmt == ThumbFormat.jpeg);
  assert(parseThumbFormat("png", fmt) && fmt == ThumbFormat.png);
  assert(parseThumbFormat("jpeg-xl", fmt) && fmt == ThumbFormat.jxl);
  assert(parseThumbFormat("jxl", fmt) && fmt == ThumbFormat.jxl);
  assert(!parseThumbFormat("gif", fmt));

  assert(formatExtension(ThumbFormat.jpeg) == "jpg");
  assert(formatExtension(ThumbFormat.jxl) == "jxl");

  assert(isSupportedImageName("photo.JPG"));
  assert(isSupportedImageName("pic.jpeg"));
  assert(isSupportedImageName("pic.jpe"));
  assert(isSupportedImageName("icon.png"));
  assert(isSupportedImageName("img.webp"));
  assert(isSupportedImageName("raw.jxl"));
  assert(!isSupportedImageName("doc.pdf"));
  assert(!isSupportedImageName("noext"));
  assert(!isSupportedImageName("trailing."));
  assert(!isSupportedImageName("clip.mp4"));

  foreach (string ext; [
    "mp4", "m4v", "mov", "webm", "mkv", "avi",
    "mpg", "mpeg", "wmv", "flv", "ts", "m2ts",
    "mts", "3gp", "ogv", "vob", "gif", "MOV", "MKV"
  ]) {
    assert(isSupportedVideoName("clip." ~ ext));
    assert(isSupportedMediaName("clip." ~ ext, MediaFilter.all));
    assert(isSupportedMediaName("clip." ~ ext, MediaFilter.video));
    assert(!isSupportedMediaName("clip." ~ ext, MediaFilter.image));
  }
  assert(!isSupportedVideoName("photo.jpg"));
  assert(!isSupportedVideoName("noext"));
  assert(isSupportedMediaName("photo.jpg", MediaFilter.all));
  assert(isSupportedMediaName("photo.jpg", MediaFilter.image));
  assert(!isSupportedMediaName("photo.jpg", MediaFilter.video));
  assert(!isSupportedMediaName("doc.pdf", MediaFilter.all));

  uint[] sizes;
  assert(parseSizesList("512,normal,256,512,tiny", sizes));
  assert(sizes == [64, 128, 256, 512]);
  assert(!parseSizesList("", sizes));
  assert(!parseSizesList("0", sizes));
  assert(!parseSizesList("256,", sizes));
  assert(!parseSizesList("huge", sizes));

  ThumbFormat[] fmts;
  assert(parseFormatsList("webp,JPG,jxl,jpeg-xl,webp", fmts));
  assert(fmts == [ThumbFormat.jpeg, ThumbFormat.jxl, ThumbFormat.webp]);
  assert(parseFormatsList("png", fmts) && fmts == [ThumbFormat.png]);
  assert(!parseFormatsList("", fmts));
  assert(!parseFormatsList("webp,", fmts));
  assert(!parseFormatsList(",png", fmts));
  assert(!parseFormatsList("webp,gif", fmts));

  EncoderBackend backend;
  assert(parseEncoderBackend("auto", backend));
  assert(backend == EncoderBackend.autoBackend);
  assert(parseEncoderBackend("FFMPEG", backend));
  assert(backend == EncoderBackend.ffmpeg);
  assert(!parseEncoderBackend("unknown", backend));
}
