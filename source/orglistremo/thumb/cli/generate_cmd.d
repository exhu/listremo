module orglistremo.thumb.cli.generate_cmd;

import core.sync.mutex : Mutex;
import d2sqlite3 : Database;
import orglistremo.cli.args : ArgCursor, parseChoice;
import orglistremo.thumb.cli.context : requireThumbsWritable, ThumbContext;
import orglistremo.thumb.db.catalog :
  CatalogLoadResult, loadMediaCandidates, openCatalogReadOnly;
import orglistremo.thumb.db.repo : ThumbRepository;
import orglistremo.thumb.encoder :
  computeVideoSeekSeconds, EncodedThumbnail, EncodeRequest, encodeThumbnail,
  isExecutableAvailable, probeVideoDuration, resolveBackend;
import orglistremo.thumb.model :
  defaultBatchSize, defaultInlineThreshold, defaultThumbQuality,
  defaultThumbSize, EncoderBackend, GenerateSummary, isSupportedVideoName,
  MediaFilter, parseEncoderBackend, parseSizesList, parseThumbFormat,
  StorageKind, StorageMode, ThumbCandidate, ThumbExisting, ThumbFormat,
  ThumbKey, ThumbRecord, ThumbSourceFile;
import orglistremo.thumb.storage :
  buildThumbRelPath, pruneEmptyParentDirs, removeExternalFile,
  resolveExternalPath, resolveStorageKind, writeFileAtomic;
import std.algorithm.comparison : min;
import std.array : Appender;
import std.conv : to;
import std.datetime.systime : Clock;
import std.file :
  exists, getSize, isFile, mkdirRecurse, rmdirRecurse, tempDir,
  timeLastModified;
import std.format : format;
import std.parallelism : TaskPool, totalCPUs;
import std.path : buildPath, dirName;
import std.process : thisProcessID;
import std.stdio : File, stderr, stdout, writefln, writeln;

struct GenerateArgs {
  bool allFlag;
  bool useGlob;
  uint[] sizes = [defaultThumbSize];
  ThumbFormat format = ThumbFormat.webp;
  uint quality = defaultThumbQuality;
  StorageMode storage = StorageMode.mixed;
  size_t inlineThreshold = defaultInlineThreshold;
  EncoderBackend backend = EncoderBackend.autoBackend;
  MediaFilter media = MediaFilter.all;
  uint jobs = 1;
  bool force;
  bool dryRun;
  bool noProgress;
  string[] targets;
}

int handleThumbGenerateCommand(ref ThumbContext ctx, string[] args) {
  GenerateArgs parsed;
  if (!parseGenerateArgs(args, parsed)) {
    return 1;
  }
  if (!parsed.dryRun && !requireThumbsWritable(ctx.dbCtx)) {
    return 1;
  }

  EncoderBackend activeBackend;
  string backendErr;
  if (!resolveBackend(
        parsed.backend, parsed.format, activeBackend, backendErr
      )) {
    stderr.writefln("Error: %s", backendErr);
    return 1;
  }
  parsed.backend = activeBackend;

  Database catalogDb;
  string catErr;
  if (!openCatalogReadOnly(
        ctx.catalogDbPath, ctx.dbCtx.busyTimeoutMs, catalogDb, catErr
      )) {
    stderr.writefln("Error: %s", catErr);
    return 1;
  }
  scope (exit) {
    catalogDb.close();
  }

  const CatalogLoadResult loaded = loadMediaCandidates(
    catalogDb, parsed.targets, parsed.allFlag, parsed.useGlob, parsed.media
  );
  if (loaded.hadMissingTarget && loaded.candidates.length == 0) {
    return 1;
  }

  ThumbRepository repo = ThumbRepository(ctx.dbCtx.db);
  const ThumbExisting[ThumbKey] existing = repo.loadAllExisting();
  GenerateSummary summary;
  summary.totalCandidates = loaded.candidates.length;
  GenerateTask[] tasks = planTasks(
    loaded.candidates, existing, parsed, ctx.dataDir, summary
  );

  if (parsed.dryRun) {
    size_t plannedThumbs = 0;
    foreach (ref const GenerateTask t; tasks) {
      plannedThumbs += t.sizes.length;
    }
    printFileList(
      stdout, "Files to generate", collectPlannedPaths(tasks)
    );
    writefln(
      "Dry run: %d candidate file(s), %d thumbnail(s) to generate, " ~
      "%d already present.",
      summary.totalCandidates,
      plannedThumbs,
      summary.skippedExisting
    );
    return loaded.hadMissingTarget ? 1 : 0;
  }

  if (tasks.length == 0) {
    writefln(
      "Up to date: %d candidate file(s), %d thumbnail(s) already present.",
      summary.totalCandidates,
      summary.skippedExisting
    );
    return loaded.hadMissingTarget ? 1 : 0;
  }

  executeTasks(ctx, repo, parsed, existing, tasks, summary);
  writefln(
    "Done: %d generated, %d existing, %d offline, %d stale, %d failed.",
    summary.generated,
    summary.skippedExisting,
    summary.skippedOffline,
    summary.skippedStale,
    summary.failed
  );
  printFileList(
    stderr, "Failed files", sortUniquePaths(summary.failedFiles)
  );
  return (summary.failed > 0 || loaded.hadMissingTarget) ? 1 : 0;
}

private:

struct GenerateTask {
  ThumbCandidate candidate;
  uint[] sizes;
}

struct PendingWrite {
  ThumbRecord record;
  string oldExternalRelPath;
}

enum SourceLookupStatus {
  found,
  offline,
  stale
}

bool parseGenerateArgs(string[] args, out GenerateArgs parsed) {
  ArgCursor cur = ArgCursor(args);
  while (!cur.empty()) {
    string val;
    if (cur.matchFlag("--all")) {
      parsed.allFlag = true;
    } else if (cur.matchFlag("--glob")) {
      parsed.useGlob = true;
    } else if (cur.matchFlag("--force")) {
      parsed.force = true;
    } else if (cur.matchFlag("--dry-run")) {
      parsed.dryRun = true;
    } else if (cur.matchFlag("--no-progress")) {
      parsed.noProgress = true;
    } else if (cur.matchFlag("--sizes")) {
      if (!cur.nextValue("--sizes", val) ||
          !parseSizesList(val, parsed.sizes)) {
        stderr.writefln("Invalid --sizes '%s'.", val);
        return false;
      }
    } else if (cur.matchFlag("--format")) {
      if (!cur.nextValue("--format", val) ||
          !parseThumbFormat(val, parsed.format)) {
        stderr.writefln(
          "Invalid --format '%s'. Valid values: webp, jpeg, png, jxl.", val
        );
        return false;
      }
    } else if (cur.matchFlag("--quality")) {
      if (!cur.nextValue("--quality", val) ||
          !parseUintRange(val, 1, 100, "--quality", parsed.quality)) {
        return false;
      }
    } else if (cur.matchFlag("--storage")) {
      if (!cur.nextValue("--storage", val) ||
          !parseChoice(val, parsed.storage, "--storage")) {
        return false;
      }
    } else if (cur.matchFlag("--inline-threshold")) {
      if (!cur.nextValue("--inline-threshold", val) ||
          !parseSizeT(val, "--inline-threshold", parsed.inlineThreshold)) {
        return false;
      }
    } else if (cur.matchFlag("--backend")) {
      if (!cur.nextValue("--backend", val) ||
          !parseEncoderBackend(val, parsed.backend)) {
        stderr.writefln(
          "Invalid --backend '%s'. Valid values: auto, ffmpeg.", val
        );
        return false;
      }
    } else if (cur.matchFlag("--media")) {
      if (!cur.nextValue("--media", val) ||
          !parseChoice(val, parsed.media, "--media")) {
        return false;
      }
    } else if (cur.matchFlag("-j", "--jobs")) {
      if (!cur.nextValue("--jobs", val) ||
          !parseUintRange(val, 0, 1024, "--jobs", parsed.jobs)) {
        return false;
      }
    } else if (cur.isOption()) {
      stderr.writefln("Unknown flag '%s' for generate.", cur.front());
      return false;
    } else {
      parsed.targets ~= cur.take();
    }
  }
  if (!parsed.allFlag && parsed.targets.length == 0) {
    stderr.writeln("Error: Specify target(s) or --all for generate.");
    return false;
  }
  return true;
}

bool parseUintRange(
  string raw,
  uint minVal,
  uint maxVal,
  string optName,
  out uint parsed
) {
  try {
    const uint v = to!uint(raw);
    if (v >= minVal && v <= maxVal) {
      parsed = v;
      return true;
    }
  } catch (Exception) {
  }
  stderr.writefln(
    "Invalid %s '%s'. Expected integer in [%d, %d].",
    optName, raw, minVal, maxVal
  );
  return false;
}

bool parseSizeT(string raw, string optName, out size_t parsed) {
  try {
    parsed = to!size_t(raw);
    return true;
  } catch (Exception) {
    stderr.writefln("Invalid %s '%s'. Expected non-negative integer.",
      optName, raw);
    return false;
  }
}

GenerateTask[] planTasks(
  in ThumbCandidate[] candidates,
  in ThumbExisting[ThumbKey] existing,
  in GenerateArgs args,
  string dataDir,
  ref GenerateSummary summary
) {
  Appender!(GenerateTask[]) tasks;
  foreach (ref const ThumbCandidate c; candidates) {
    uint[] needed;
    foreach (const uint sz; args.sizes) {
      const ThumbKey key = ThumbKey(c.sha256, sz, args.format);
      const ThumbExisting* ex = key in existing;
      const bool present = !args.force && ex !is null &&
        (ex.storageKind == StorageKind.db ||
         exists(resolveExternalPath(dataDir, ex.relPath)));
      if (present) {
        summary.skippedExisting++;
      } else {
        needed ~= sz;
      }
    }
    if (needed.length > 0) {
      tasks.put(GenerateTask(
        ThumbCandidate(c.sha256, c.sources.dup), needed
      ));
    }
  }
  return tasks.data;
}

string[] sortUniquePaths(in string[] paths) {
  import std.algorithm.iteration : uniq;
  import std.algorithm.sorting : sort;
  import std.array : array;

  if (paths.length == 0) {
    return null;
  }
  string[] copy = paths.dup;
  copy.sort();
  return copy.uniq().array;
}

string[] collectPlannedPaths(in GenerateTask[] tasks) {
  Appender!(string[]) paths;
  paths.reserve(tasks.length);
  foreach (ref const GenerateTask task; tasks) {
    if (task.candidate.sources.length > 0) {
      paths.put(task.candidate.sources[0].fullPath);
    }
  }
  return sortUniquePaths(paths.data);
}

void printFileList(File output, string heading, in string[] paths) {
  if (paths.length == 0) {
    return;
  }
  output.writefln("%s (%d):", heading, paths.length);
  foreach (string path; paths) {
    output.writefln("  %s", path);
  }
  output.flush();
}

SourceLookupStatus findValidSource(
  in ThumbSourceFile[] sources,
  out string validPath,
  out string stalePath
) {
  bool sawAnyExisting = false;
  foreach (ref const ThumbSourceFile src; sources) {
    if (!exists(src.fullPath) || !isFile(src.fullPath)) {
      continue;
    }
    sawAnyExisting = true;
    try {
      const ulong diskSize = getSize(src.fullPath);
      const long diskMtime = timeLastModified(src.fullPath).toUnixTime();
      if (diskSize == src.size && diskMtime == src.mtime) {
        validPath = src.fullPath;
        return SourceLookupStatus.found;
      }
      if (stalePath.length == 0) {
        stalePath = src.fullPath;
      }
    } catch (Exception) {
      if (stalePath.length == 0) {
        stalePath = src.fullPath;
      }
    }
  }
  return sawAnyExisting
    ? SourceLookupStatus.stale
    : SourceLookupStatus.offline;
}

void tryRemoveDir(string path) {
  if (!exists(path)) {
    return;
  }
  try {
    rmdirRecurse(path);
  } catch (Exception) {
  }
}

bool hasVideoTask(in GenerateTask[] tasks) @safe pure {
  foreach (ref const GenerateTask task; tasks) {
    foreach (ref const ThumbSourceFile src; task.candidate.sources) {
      if (isSupportedVideoName(src.fullPath)) {
        return true;
      }
    }
  }
  return false;
}

void executeTasks(
  ref ThumbContext ctx,
  ref ThumbRepository repo,
  in GenerateArgs args,
  in ThumbExisting[ThumbKey] existing,
  GenerateTask[] tasks,
  ref GenerateSummary summary
) {
  const string workTmp = buildPath(
    tempDir(), format("listremo_thumb_%d", thisProcessID)
  );
  mkdirRecurse(workTmp);
  scope (exit) {
    tryRemoveDir(workTmp);
  }

  const bool needsProbe = hasVideoTask(tasks);
  const bool hasFfprobe = needsProbe && isExecutableAvailable("ffprobe");
  if (needsProbe && !hasFfprobe) {
    stderr.writeln(
      "Warning: 'ffprobe' was not found on PATH; " ~
      "video thumbnails will start from frame 0."
    );
  }

  const uint requested = args.jobs == 0 ? totalCPUs : args.jobs;
  const uint numWorkers = min(requested, cast(uint) tasks.length);
  auto pool = new TaskPool(numWorkers > 0 ? numWorkers : 1);
  scope (exit) {
    pool.finish(true);
  }

  auto mtx = new Mutex();
  PendingWrite[] buffer;
  size_t processedCount = 0;

  void flushBufferLocked() {
    if (buffer.length == 0) {
      return;
    }
    ThumbRecord[] recs = new ThumbRecord[buffer.length];
    foreach (size_t i, ref PendingWrite pw; buffer) {
      recs[i] = pw.record;
    }
    repo.upsertBatch(recs);
    foreach (ref const PendingWrite pw; buffer) {
      if (pw.oldExternalRelPath.length > 0 &&
          pw.oldExternalRelPath != pw.record.relPath) {
        const string oldFull = resolveExternalPath(
          ctx.dataDir, pw.oldExternalRelPath
        );
        if (removeExternalFile(oldFull)) {
          pruneEmptyParentDirs(dirName(oldFull), ctx.dataDir);
        }
      }
    }
    buffer.length = 0;
  }

  foreach (task; pool.parallel(tasks)) {
    processSingleTask(
      ctx, args, existing, workTmp, hasFfprobe, task, mtx, buffer, summary,
      processedCount, tasks.length, &flushBufferLocked
    );
  }

  mtx.lock();
  scope (exit) {
    mtx.unlock();
  }
  flushBufferLocked();
}

void processSingleTask(
  ref ThumbContext ctx,
  in GenerateArgs args,
  in ThumbExisting[ThumbKey] existing,
  string workTmp,
  bool hasFfprobe,
  in GenerateTask task,
  Mutex mtx,
  ref PendingWrite[] buffer,
  ref GenerateSummary summary,
  ref size_t processedCount,
  size_t totalTasks,
  scope void delegate() flushBufferLocked
) {
  string srcPath;
  string stalePath;
  const SourceLookupStatus status = findValidSource(
    task.candidate.sources, srcPath, stalePath
  );
  if (status != SourceLookupStatus.found) {
    mtx.lock();
    scope (exit) {
      mtx.unlock();
    }
    if (status == SourceLookupStatus.offline) {
      summary.skippedOffline += task.sizes.length;
    } else {
      summary.skippedStale += task.sizes.length;
      stderr.writefln(
        "Warning: Skipping stale file '%s' (differs from catalog; " ~
        "run 'listremo sync' first).",
        stalePath
      );
    }
    processedCount++;
    return;
  }

  const bool isVideo = isSupportedVideoName(srcPath);
  const double seekSec = (isVideo && hasFfprobe)
    ? computeVideoSeekSeconds(probeVideoDuration(srcPath))
    : 0.0;

  foreach (const uint sz; task.sizes) {
    try {
      const EncodeRequest req = EncodeRequest(
        args.backend, srcPath, args.format, sz, args.quality, workTmp,
        isVideo, seekSec
      );
      const EncodedThumbnail enc = encodeThumbnail(req);
      const StorageKind kind = resolveStorageKind(
        args.storage, enc.data.length, args.inlineThreshold
      );

      ThumbRecord rec;
      rec.sha256 = task.candidate.sha256;
      rec.maxSize = sz;
      rec.format = args.format;
      rec.width = enc.width;
      rec.height = enc.height;
      rec.byteSize = enc.data.length;
      rec.quality = args.quality;
      rec.storageKind = kind;
      rec.createdAt = Clock.currTime.toUnixTime();

      if (kind == StorageKind.dir) {
        rec.relPath = buildThumbRelPath(rec.sha256, sz, args.format);
        const string extPath = resolveExternalPath(ctx.dataDir, rec.relPath);
        writeFileAtomic(extPath, enc.data);
      } else {
        rec.data = enc.data.dup;
      }

      string oldRel;
      const ThumbKey key = ThumbKey(rec.sha256, sz, args.format);
      if (const ThumbExisting* prev = key in existing) {
        if (prev.storageKind == StorageKind.dir) {
          oldRel = prev.relPath;
        }
      }

      mtx.lock();
      scope (exit) {
        mtx.unlock();
      }
      buffer ~= PendingWrite(rec, oldRel);
      summary.generated++;
      if (buffer.length >= defaultBatchSize) {
        flushBufferLocked();
      }
    } catch (Exception e) {
      mtx.lock();
      scope (exit) {
        mtx.unlock();
      }
      summary.failed++;
      summary.failedFiles ~= srcPath;
      stderr.writefln(
        "Error: Failed to thumbnail '%s' (%dpx): %s", srcPath, sz, e.msg
      );
    }
  }

  mtx.lock();
  scope (exit) {
    mtx.unlock();
  }
  processedCount++;
  if (!args.noProgress && (processedCount % 10 == 0 ||
      processedCount == totalTasks)) {
    writeln(format("Progress: %d/%d file(s)", processedCount, totalTasks));
  }
}

unittest {
  import orglistremo.internal.testutil : TempDir;
  import std.file : readText;

  assert(sortUniquePaths(null).length == 0);
  assert(
    sortUniquePaths(["b.jpg", "a.png", "b.jpg", "c.webp"]) ==
    ["a.png", "b.jpg", "c.webp"]
  );

  const ThumbCandidate c1 = ThumbCandidate("aaaa", [
    ThumbSourceFile("photos/z.jpg", 10, 1),
    ThumbSourceFile("offline/z_copy.jpg", 10, 1)
  ]);
  const ThumbCandidate c2 = ThumbCandidate("bbbb", [
    ThumbSourceFile("photos/a.png", 20, 2)
  ]);
  const ThumbCandidate c3 = ThumbCandidate("cccc", [
    ThumbSourceFile("photos/m.webp", 30, 3)
  ]);

  ThumbExisting[ThumbKey] existing;
  const ThumbKey k3 = ThumbKey("cccc", 256, ThumbFormat.webp);
  existing[k3] = ThumbExisting(k3, StorageKind.db, "");

  GenerateArgs args;
  GenerateSummary summary;
  const GenerateTask[] tasks = planTasks(
    [c1, c2, c3], existing, args, "", summary
  );
  assert(summary.skippedExisting == 1);
  const string[] planned = collectPlannedPaths(tasks);
  assert(planned == ["photos/a.png", "photos/z.jpg"]);
  assert(collectPlannedPaths(null).length == 0);

  args.force = true;
  GenerateSummary forceSummary;
  const GenerateTask[] forced = planTasks(
    [c1, c2, c3], existing, args, "", forceSummary
  );
  assert(
    collectPlannedPaths(forced) ==
    ["photos/a.png", "photos/m.webp", "photos/z.jpg"]
  );

  TempDir tmp = TempDir("thumb_gen_print");
  const string outPath = tmp.subPath("out.txt");
  {
    File f = File(outPath, "w");
    printFileList(f, "Files to generate", null);
    printFileList(f, "Files to generate", planned);
    printFileList(f, "Failed files", sortUniquePaths(["bad.jpg", "bad.jpg"]));
  }
  const string expected =
    "Files to generate (2):\n" ~
    "  photos/a.png\n" ~
    "  photos/z.jpg\n" ~
    "Failed files (1):\n" ~
    "  bad.jpg\n";
  assert(readText(outPath) == expected);

  GenerateArgs parsedMedia;
  assert(parseGenerateArgs(["generate", "--all"], parsedMedia));
  assert(parsedMedia.media == MediaFilter.all);
  assert(parseGenerateArgs(
    ["generate", "--all", "--media", "image"], parsedMedia
  ));
  assert(parsedMedia.media == MediaFilter.image);
  assert(parseGenerateArgs(
    ["generate", "--all", "--media", "video"], parsedMedia
  ));
  assert(parsedMedia.media == MediaFilter.video);
  assert(!parseGenerateArgs(
    ["generate", "--all", "--media", "audio"], parsedMedia
  ));
}
