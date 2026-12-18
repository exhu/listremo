module orglistremo.thumb.storage;

import core.thread : Thread;
import orglistremo.thumb.model :
  formatExtension, StorageKind, StorageMode, ThumbFormat;
import std.file :
  dirEntries, exists, getSize, mkdirRecurse, remove, rename, rmdir, SpanMode,
  write;
import std.format : format;
import std.path : buildNormalizedPath, buildPath, dirName;
import std.process : thisProcessID;

struct ExternalRemoveSummary {
  size_t removedFiles;
  size_t missingFiles;
  size_t removedDirs;
  ulong freedBytes;
}

StorageKind resolveStorageKind(
  StorageMode mode,
  size_t byteSize,
  size_t inlineThreshold
) @safe pure nothrow @nogc {
  final switch (mode) {
    case StorageMode.db:
      return StorageKind.db;
    case StorageMode.dir:
      return StorageKind.dir;
    case StorageMode.mixed:
      return byteSize <= inlineThreshold ? StorageKind.db : StorageKind.dir;
  }
}

string buildThumbRelPath(
  string sha256,
  uint maxSize,
  ThumbFormat fmt
) @safe pure {
  assert(sha256.length >= 4, "sha256 must be at least 4 characters");
  const string shard1 = sha256[0 .. 2];
  const string shard2 = sha256[2 .. 4];
  const string ext = formatExtension(fmt);
  return format(
    "%d/%s/%s/%s/%s.%s",
    maxSize,
    cast(string) fmt,
    shard1,
    shard2,
    sha256,
    ext
  );
}

string resolveExternalPath(string dataDir, string relPath) @safe pure {
  return buildPath(dataDir, relPath);
}

void writeFileAtomic(string destPath, const(ubyte)[] data) {
  const string parent = dirName(destPath);
  if (parent.length > 0 && !exists(parent)) {
    mkdirRecurse(parent);
  }
  const ulong tid = cast(ulong) cast(void*) Thread.getThis();
  const string tmpPath = format("%s.tmp.%d.%d", destPath, thisProcessID, tid);
  scope (failure) {
    tryRemoveFile(tmpPath);
  }
  write(tmpPath, data);
  rename(tmpPath, destPath);
}

bool removeExternalFile(string fullPath) {
  if (!exists(fullPath)) {
    return false;
  }
  remove(fullPath);
  return true;
}

ulong safeFileSize(string path) {
  try {
    return getSize(path);
  } catch (Exception) {
    return 0;
  }
}

ExternalRemoveSummary removeExternalRelPaths(
  string dataDir,
  in string[] relPaths
) {
  ExternalRemoveSummary summary;
  foreach (string relPath; relPaths) {
    const string full = resolveExternalPath(dataDir, relPath);
    if (!exists(full)) {
      summary.missingFiles++;
      continue;
    }
    summary.freedBytes += safeFileSize(full);
    if (removeExternalFile(full)) {
      summary.removedFiles++;
      summary.removedDirs += pruneEmptyParentDirs(dirName(full), dataDir);
    }
  }
  return summary;
}

size_t pruneEmptyParentDirs(string startDir, string stopAtDir) {
  const string normStop = buildNormalizedPath(stopAtDir);
  string current = buildNormalizedPath(startDir);
  size_t removed = 0;

  while (current.length > normStop.length && current != normStop) {
    if (!exists(current) || !isDirectoryEmpty(current)) {
      break;
    }
    try {
      rmdir(current);
      removed++;
    } catch (Exception) {
      break;
    }
    const string next = buildNormalizedPath(dirName(current));
    if (next == current) {
      break;
    }
    current = next;
  }
  return removed;
}

private:

void tryRemoveFile(string path) {
  if (!exists(path)) {
    return;
  }
  try {
    remove(path);
  } catch (Exception) {
  }
}

bool isDirectoryEmpty(string dirPath) {
  foreach (_entry; dirEntries(dirPath, SpanMode.shallow)) {
    return false;
  }
  return true;
}

unittest {
  import orglistremo.internal.testutil : TempDir;
  import std.file : read;

  assert(resolveStorageKind(StorageMode.db, 999_999, 100) == StorageKind.db);
  assert(resolveStorageKind(StorageMode.dir, 1, 100) == StorageKind.dir);
  assert(resolveStorageKind(StorageMode.mixed, 100, 100) == StorageKind.db);
  assert(resolveStorageKind(StorageMode.mixed, 101, 100) == StorageKind.dir);

  const string hash =
    "abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789";
  const string rel = buildThumbRelPath(hash, 256, ThumbFormat.webp);
  assert(rel == "256/webp/ab/cd/" ~ hash ~ ".webp");
  const string relJpg = buildThumbRelPath(hash, 512, ThumbFormat.jpeg);
  assert(relJpg == "512/jpeg/ab/cd/" ~ hash ~ ".jpg");

  TempDir tmp = TempDir("thumb_storage");
  const string dataDir = tmp.subPath("data");
  const string full = resolveExternalPath(dataDir, rel);
  const ubyte[] payload = [1, 2, 3, 4, 5];
  writeFileAtomic(full, payload);
  assert(exists(full));
  assert(cast(ubyte[]) read(full) == payload);

  assert(removeExternalFile(full));
  assert(!removeExternalFile(full));
  const size_t pruned = pruneEmptyParentDirs(dirName(full), dataDir);
  assert(pruned == 4);
  assert(exists(dataDir));

  writeFileAtomic(full, payload);
  const ExternalRemoveSummary rmSum = removeExternalRelPaths(
    dataDir, [rel, relJpg]
  );
  assert(rmSum.removedFiles == 1);
  assert(rmSum.missingFiles == 1);
  assert(rmSum.removedDirs == 4);
  assert(rmSum.freedBytes == payload.length);
  assert(!exists(full));
  assert(exists(dataDir));
}
