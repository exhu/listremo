module orglistremo.thumb.encoder;

import core.atomic : atomicOp;
import core.thread : Thread;
import orglistremo.thumb.dimensions : ImageDimensions, parseImageDimensions;
import orglistremo.thumb.model : EncoderBackend, formatExtension, ThumbFormat;
import std.algorithm.comparison : clamp;
import std.algorithm.iteration : splitter;
import std.conv : to;
import std.file : exists, isFile, read, remove;
import std.format : format;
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

  const string[] args = buildFfmpegArgs(
    req.srcPath, tmpPath, req.format, req.maxSize, req.quality
  );
  auto res = execute(args);
  if (res.status != 0) {
    const string msg = res.output.strip();
    throw new Exception(
      msg.length > 0
        ? format("ffmpeg exited with %d: %s", res.status, msg)
        : format("ffmpeg exited with %d", res.status)
    );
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
}
