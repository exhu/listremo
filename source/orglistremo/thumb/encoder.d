module orglistremo.thumb.encoder;

import core.atomic : atomicOp;
import core.thread : Thread;
import orglistremo.thumb.dimensions : ImageDimensions, parseImageDimensions;
import orglistremo.thumb.model : EncoderBackend, formatExtension, ThumbFormat;
import std.algorithm.comparison : clamp;
import std.algorithm.iteration : splitter;
import std.conv : to;
import std.file : exists, getSize, isFile, read, remove;
import std.format : format;
import std.math.traits : isFinite;
import std.path : buildPath, pathSeparator;
import std.process : environment, execute, thisProcessID;
import std.string : strip;

struct EncodeRequest {
  EncoderBackend backend = EncoderBackend.autoBackend;
  string srcPath;
  ThumbFormat format = ThumbFormat.webp;
  uint maxSize = 256;
  uint quality = 80;
  string tempDir;
  bool isVideo = false;
  double seekSeconds = 0.0;
}

struct EncodedThumbnail {
  ubyte[] data;
  uint width;
  uint height;
}

bool resolveBackend(
  EncoderBackend requested,
  ThumbFormat fmt,
  out EncoderBackend resolved,
  out string errorMsg
) {
  final switch (requested) {
    case EncoderBackend.autoBackend:
    case EncoderBackend.ffmpeg:
      if (!isExecutableAvailable("ffmpeg")) {
        errorMsg = "Required encoder 'ffmpeg' was not found on PATH.";
        return false;
      }
      resolved = EncoderBackend.ffmpeg;
      return true;
  }
}

bool isExecutableAvailable(string name) {
  const string pathEnv = environment.get("PATH", null);
  foreach (string dir; pathEnv.splitter(pathSeparator)) {
    if (dir.length == 0) {
      continue;
    }
    const string candidate = buildPath(dir, name);
    if (exists(candidate) && isFile(candidate)) {
      return true;
    }
  }
  return false;
}

string[] buildFfmpegArgs(
  string srcPath,
  string dstPath,
  ThumbFormat fmt,
  uint maxSize,
  uint quality
) @safe pure {
  const uint q = clamp(quality, 1u, 100u);
  const string scale = format(
    "scale='min(%d,iw)':'min(%d,ih)':force_original_aspect_ratio=decrease",
    maxSize,
    maxSize
  );
  string[] args = [
    "ffmpeg", "-y", "-nostdin", "-v", "error",
    "-threads", "1",
    "-i", srcPath,
    "-frames:v", "1",
    "-map_metadata", "-1",
    "-filter_threads", "1",
    "-vf", scale
  ];
  args ~= buildFfmpegCodecArgs(fmt, q);
  args ~= dstPath;
  return args;
}

double probeVideoDuration(string srcPath) {
  try {
    auto res = execute([
      "ffprobe", "-v", "error",
      "-show_entries", "format=duration",
      "-of", "default=noprint_wrappers=1:nokey=1",
      srcPath
    ]);
    if (res.status != 0) {
      return 0.0;
    }
    const string raw = res.output.strip();
    if (raw.length == 0) {
      return 0.0;
    }
    const double dur = to!double(raw);
    return (isFinite(dur) && dur > 0.0) ? dur : 0.0;
  } catch (Exception) {
    return 0.0;
  }
}

double computeVideoSeekSeconds(
  double durationSeconds
) @safe pure nothrow @nogc {
  if (!isFinite(durationSeconds) || durationSeconds < 1.0) {
    return 0.0;
  }
  return durationSeconds * 0.10;
}

string[] buildFfmpegVideoArgs(
  string srcPath,
  string dstPath,
  ThumbFormat fmt,
  uint maxSize,
  uint quality,
  double seekSeconds
) @safe pure {
  const uint q = clamp(quality, 1u, 100u);
  const string vf = buildVideoScaleFilter(maxSize) ~ ",thumbnail=30";
  string[] args = [
    "ffmpeg", "-y", "-nostdin", "-v", "error",
    "-threads", "1"
  ];
  if (isFinite(seekSeconds) && seekSeconds > 0.0) {
    args ~= ["-ss", format("%.3f", seekSeconds)];
  }
  args ~= [
    "-i", srcPath,
    "-map", "0:V:0",
    "-an", "-sn", "-dn",
    "-frames:v", "1",
    "-map_metadata", "-1",
    "-filter_threads", "1",
    "-vf", vf
  ];
  args ~= buildFfmpegCodecArgs(fmt, q);
  args ~= dstPath;
  return args;
}

string[] buildFfmpegVideoFallbackArgs(
  string srcPath,
  string dstPath,
  ThumbFormat fmt,
  uint maxSize,
  uint quality
) @safe pure {
  const uint q = clamp(quality, 1u, 100u);
  const string vf = buildVideoScaleFilter(maxSize);
  string[] args = [
    "ffmpeg", "-y", "-nostdin", "-v", "error",
    "-threads", "1",
    "-i", srcPath,
    "-an", "-sn", "-dn",
    "-frames:v", "1",
    "-map_metadata", "-1",
    "-filter_threads", "1",
    "-vf", vf
  ];
  args ~= buildFfmpegCodecArgs(fmt, q);
  args ~= dstPath;
  return args;
}

EncodedThumbnail encodeThumbnail(in EncodeRequest req) {
  assert(req.srcPath.length > 0, "srcPath cannot be empty");
  assert(req.maxSize > 0, "maxSize must be positive");

  EncoderBackend active = req.backend == EncoderBackend.autoBackend
    ? EncoderBackend.ffmpeg
    : req.backend;

  final switch (active) {
    case EncoderBackend.autoBackend:
    case EncoderBackend.ffmpeg:
      return encodeWithFfmpeg(req);
  }
}

private:

shared ulong tempSeq = 0;

string buildVideoScaleFilter(uint maxSize) @safe pure {
  return format(
    "scale='min(%d,iw*sar)':'min(%d,ih)':" ~
    "force_original_aspect_ratio=decrease,setsar=1",
    maxSize,
    maxSize
  );
}

bool runFfmpeg(in string[] args, string tmpPath, out string errMsg) {
  auto res = execute(args);
  if (res.status == 0 && exists(tmpPath) && getSize(tmpPath) > 0) {
    return true;
  }
  const string msg = res.output.strip();
  if (res.status != 0) {
    errMsg = msg.length > 0
      ? format("ffmpeg exited with %d: %s", res.status, msg)
      : format("ffmpeg exited with %d", res.status);
  } else {
    errMsg = "ffmpeg produced no output frame";
  }
  return false;
}

string[] buildFfmpegCodecArgs(ThumbFormat fmt, uint quality) @safe pure {
  final switch (fmt) {
    case ThumbFormat.webp:
      return ["-c:v", "libwebp", "-quality", to!string(quality), "-f", "webp"];
    case ThumbFormat.jpeg:
      const uint qScale = 2 + ((100 - quality) * 29) / 99;
      return ["-c:v", "mjpeg", "-q:v", to!string(qScale), "-f", "image2"];
    case ThumbFormat.png:
      return ["-c:v", "png", "-compression_level", "6", "-f", "image2"];
    case ThumbFormat.jxl:
      const double dist = jxlDistanceFromQuality(quality);
      return [
        "-c:v", "libjxl",
        "-distance", format("%.2f", dist),
        "-f", "image2"
      ];
  }
}

double jxlDistanceFromQuality(uint quality) @safe pure nothrow @nogc {
  if (quality >= 100) {
    return 0.0;
  }
  const double raw = quality >= 30
    ? 0.1 + (100 - quality) * 0.09
    : 6.4 + (30 - quality) * 0.25;
  return clamp(raw, 0.0, 15.0);
}

void tryRemoveTemp(string path) {
  if (!exists(path)) {
    return;
  }
  try {
    remove(path);
  } catch (Exception) {
  }
}

EncodedThumbnail encodeWithFfmpeg(in EncodeRequest req) {
  const ulong seq = atomicOp!"+="(tempSeq, 1);
  const ulong tid = cast(ulong) cast(void*) Thread.getThis();
  const string ext = formatExtension(req.format);
  const string tmpPath = buildPath(
    req.tempDir,
    format("thumb_%d_%d_%d.%s", thisProcessID, tid, seq, ext)
  );
  scope (exit) {
    tryRemoveTemp(tmpPath);
  }

  string errMsg;
  if (req.isVideo) {
    const string[] primary = buildFfmpegVideoArgs(
      req.srcPath, tmpPath, req.format, req.maxSize, req.quality,
      req.seekSeconds
    );
    if (!runFfmpeg(primary, tmpPath, errMsg)) {
      tryRemoveTemp(tmpPath);
      const string[] fallback = buildFfmpegVideoFallbackArgs(
        req.srcPath, tmpPath, req.format, req.maxSize, req.quality
      );
      if (!runFfmpeg(fallback, tmpPath, errMsg)) {
        throw new Exception(errMsg);
      }
    }
  } else {
    const string[] args = buildFfmpegArgs(
      req.srcPath, tmpPath, req.format, req.maxSize, req.quality
    );
    if (!runFfmpeg(args, tmpPath, errMsg)) {
      throw new Exception(errMsg);
    }
  }

  ubyte[] bytes = cast(ubyte[]) read(tmpPath);
  const ImageDimensions dims = parseImageDimensions(bytes, req.format);
  return EncodedThumbnail(bytes, dims.width, dims.height);
}

unittest {
  import std.algorithm.searching : canFind;

  const string[] webpArgs = buildFfmpegArgs(
    "in.jpg", "out.webp", ThumbFormat.webp, 256, 80
  );
  assert(webpArgs[0] == "ffmpeg");
  assert(webpArgs.canFind("libwebp"));
  assert(webpArgs.canFind("80"));
  assert(webpArgs.canFind("-frames:v"));
  assert(webpArgs.canFind("-map_metadata"));

  const string[] jpgArgs = buildFfmpegArgs(
    "in.png", "out.jpg", ThumbFormat.jpeg, 128, 100
  );
  assert(jpgArgs.canFind("mjpeg"));
  assert(jpgArgs.canFind("2"));

  const string[] pngArgs = buildFfmpegArgs(
    "in.webp", "out.png", ThumbFormat.png, 64, 50
  );
  assert(pngArgs.canFind("png"));
  assert(pngArgs.canFind("-compression_level"));

  const string[] jxlArgs = buildFfmpegArgs(
    "in.jxl", "out.jxl", ThumbFormat.jxl, 512, 100
  );
  assert(jxlArgs.canFind("libjxl"));
  assert(jxlArgs.canFind("0.00"));

  assert(computeVideoSeekSeconds(-5.0) == 0.0);
  assert(computeVideoSeekSeconds(0.0) == 0.0);
  assert(computeVideoSeekSeconds(0.9) == 0.0);
  assert(computeVideoSeekSeconds(10.0) == 1.0);
  assert(computeVideoSeekSeconds(double.nan) == 0.0);
  assert(computeVideoSeekSeconds(double.infinity) == 0.0);

  const string[] vidSeek = buildFfmpegVideoArgs(
    "in.mkv", "out.webp", ThumbFormat.webp, 256, 80, 12.5
  );
  assert(vidSeek.canFind("-ss"));
  assert(vidSeek.canFind("12.500"));
  assert(vidSeek.canFind("0:V:0"));
  assert(vidSeek.canFind("-an"));
  assert(vidSeek.canFind("-sn"));
  assert(vidSeek.canFind("-dn"));

  const string[] vidNoSeek = buildFfmpegVideoArgs(
    "in.gif", "out.webp", ThumbFormat.webp, 128, 80, 0.0
  );
  assert(!vidNoSeek.canFind("-ss"));

  const string[] vidFallback = buildFfmpegVideoFallbackArgs(
    "in.avi", "out.jpg", ThumbFormat.jpeg, 128, 80
  );
  assert(!vidFallback.canFind("-ss"));
  assert(!vidFallback.canFind("0:V:0"));
  assert(vidFallback.canFind("-an"));
}
