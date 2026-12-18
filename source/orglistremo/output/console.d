module orglistremo.output.console;

import core.time : dur, Duration, MonoTime;
import orglistremo.internal.os : getTerminalWidth, isStdoutTty, isTty;
import orglistremo.model :
  DuplicateGroup, DuplicateStats, Entry, RootSummary, summarizeDuplicates;
import orglistremo.output.options :
  AnsiCode, ColorMode, OutputFormat, OutputOptions, Styler;
import orglistremo.output.units :
  formatEntryType, formatHash, formatSizeHuman, formatSizeHumanBuf,
  formatUnixTimeBuf;
import orglistremo.sync.progress : SyncPhase, SyncProgress;
import std.format : format;
import std.stdio : File, stdout;

package(orglistremo):

final class ConsoleProgressReporter {
  this(
    in OutputOptions opts,
    uint intervalMs = 1000,
    File stream = stdout
  ) {
    this.styler = opts.styler;
    this.interval = dur!"msecs"(intervalMs);
    this.stream = stream;
    this.isTty = (opts.format == OutputFormat.console)
      && .isTty(stream.fileno);
  }

  void update(const ref SyncProgress progress) {
    if (!isTty) {
      return;
    }
    const MonoTime now = MonoTime.currTime;
    const bool phaseChanged = !hasOutput || (progress.phase != lastPhase);
    if (!phaseChanged && (now - lastUpdateTime) < interval) {
      return;
    }
    lastUpdateTime = now;
    lastPhase = progress.phase;
    hasOutput = true;

    size_t visibleLen;
    const string line = formatProgressLine(progress, visibleLen);
    renderLine(line, visibleLen);
  }

  void clear() {
    if (!isTty || lastVisibleLen == 0) {
      return;
    }
    if (styler.enabled) {
      stream.writef("\r\033[K");
    } else {
      import std.array : replicate;
      stream.writef("\r%s\r", " ".replicate(lastVisibleLen));
    }
    stream.flush();
    lastVisibleLen = 0;
  }

  size_t currentVisibleLength() const {
    return lastVisibleLen;
  }

package(orglistremo):
  void enableTtyForTest(bool enabled = true) {
    this.isTty = enabled;
  }

private:
  void renderLine(string line, size_t visibleLen) {
    if (styler.enabled) {
      stream.writef("\r%s\033[K", line);
    } else {
      string spaces = "";
      if (lastVisibleLen > visibleLen) {
        import std.array : replicate;
        spaces = " ".replicate(lastVisibleLen - visibleLen);
      }
      stream.writef("\r%s%s", line, spaces);
    }
    stream.flush();
    lastVisibleLen = visibleLen;
  }

  string formatProgressLine(
    const ref SyncProgress progress,
    out size_t visibleLen
  ) const {
    if (progress.phase == SyncPhase.saving) {
      const string msg = "  Saving database entries...";
      visibleLen = msg.length;
      return styler.enabled ? styler.header(msg) : msg;
    }

    const bool isHash = (progress.phase == SyncPhase.hashing);
    const string tag = isHash ? "[hash]" : "[scan]";
    const string styledTag = isHash ? styler.size(tag) : styler.header(tag);

    const string sizeStr = formatSizeHuman(progress.totalBytes);
    const string prefixTail = format(
      " %d files, %d dirs (%s) | ",
      progress.fileCount, progress.dirCount, sizeStr
    );
    const string styledPrefix = "  " ~ styledTag ~ prefixTail;

    string rawPath = progress.currentPath;
    if (isHash && progress.fileBytesTotal > 0) {
      const int pct = cast(int)(
        (progress.fileBytesHashed * 100) / progress.fileBytesTotal
      );
      rawPath = format("%s (%d%%)", progress.currentPath, pct);
    }

    const uint termWidth = getTerminalWidth(stream.fileno);
    const size_t visiblePrefixLen = 2 + tag.length + prefixTail.length;
    const size_t avail = (termWidth > visiblePrefixLen + 1)
      ? termWidth - visiblePrefixLen - 1
      : 0;
    const string truncatedPath = truncatePathLeft(rawPath, avail);

    visibleLen = visiblePrefixLen + truncatedPath.length;
    return styledPrefix ~ truncatedPath;
  }

  Styler styler;
  Duration interval;
  File stream;
  bool isTty;
  MonoTime lastUpdateTime;
  SyncPhase lastPhase;
  bool hasOutput;
  size_t lastVisibleLen;
}

bool shouldColorize(ColorMode mode) {
  if (mode == ColorMode.always) {
    return true;
  }
  if (mode == ColorMode.never) {
    return false;
  }
  import std.process : environment;

  if (environment.get("NO_COLOR", null) !is null) {
    return false;
  }
  return isStdoutTty();
}

string formatEntryPath(in Entry e, in Styler styler) {
  if (e.rootName.length > 0) {
    const string rootPart = styler.root(e.rootName);
    if (e.isDir) {
      if (e.relPath == "." || e.relPath.length == 0) {
        return rootPart ~ styler.dir(":/");
      }
      return rootPart ~ ":/" ~ styler.dir(e.relPath ~ "/");
    }
    return rootPart ~ ":/" ~ e.relPath;
  }

  if (e.isDir) {
    const string p = (e.relPath == "." || e.relPath.length == 0)
      ? "/"
      : e.relPath ~ "/";
    return styler.dir(p);
  }
  return e.relPath;
}

void printConsoleRoots(
  in RootSummary[] summaries,
  in OutputOptions options,
  File outStream = stdout
) {
  if (summaries.length == 0) {
    outStream.writeln("No storage roots registered.");
    return;
  }

  writeStyledCells(outStream, options.styler, [
    ConsoleCell("NAME", AnsiCode.header, -18),
    ConsoleCell("PATH", AnsiCode.header, -25),
    ConsoleCell("LAST SYNC", AnsiCode.header, -19),
    ConsoleCell("FILES", AnsiCode.header, 8),
    ConsoleCell("DIRS", AnsiCode.header, 8),
    ConsoleCell("SIZE", AnsiCode.header, 12),
    ConsoleCell("FREE SPACE", AnsiCode.header, 12)
  ]);

  char[32] sizeBuf = void;
  char[32] freeBuf = void;
  char[32] syncBuf = void;
  foreach (ref const s; summaries) {
    const char[] rawSize = formatSizeHumanBuf(s.totalSize, sizeBuf);
    const char[] syncStr = s.root.hasLastSync
      ? formatUnixTimeBuf(s.root.lastSync, syncBuf)
      : "never";
    const char[] freeStr = s.root.hasFreeSpace
      ? formatSizeHumanBuf(s.root.freeSpace, freeBuf)
      : "-";
    writeStyledCell(
      outStream, options.styler, ConsoleCell(s.root.name, AnsiCode.root, -18)
    );
    outStream.writef(" %-25s ", s.root.path);
    writeStyledCell(
      outStream, options.styler, ConsoleCell(syncStr, AnsiCode.date, -19)
    );
    outStream.writef(" %8d %8d ", s.fileCount, s.dirCount);
    writeStyledCell(
      outStream, options.styler, ConsoleCell(rawSize, AnsiCode.size, 12)
    );
    outStream.write(' ');
    writeStyledCell(
      outStream, options.styler, ConsoleCell(freeStr, AnsiCode.size, 12)
    );
    outStream.writeln();
  }
}

void printConsoleEntries(
  in Entry[] entries,
  in OutputOptions options,
  File outStream = stdout
) {
  if (entries.length == 0) {
    outStream.writeln("No entries found.");
    return;
  }

  writeStyledCells(outStream, options.styler, [
    ConsoleCell("TYPE", AnsiCode.header, -4),
    ConsoleCell("SIZE", AnsiCode.header, -12),
    ConsoleCell("MODIFIED", AnsiCode.header, -19),
    ConsoleCell("SHA256", AnsiCode.header, -14),
    ConsoleCell("PATH", AnsiCode.header, 0)
  ]);

  char[32] sizeBuf = void;
  char[32] mtimeBuf = void;
  foreach (ref const e; entries) {
    const string typeStr = formatEntryType(e.isDir);
    const string hStr = formatHash(e.sha256, options.fullHash);
    const char[] sizeStr = formatSizeHumanBuf(e.size, sizeBuf);
    const char[] mtimeStr = formatUnixTimeBuf(e.mtime, mtimeBuf);

    writeStyledCell(
      outStream,
      options.styler,
      ConsoleCell(typeStr, e.isDir ? AnsiCode.dir : null, -4)
    );
    outStream.write(' ');
    writeStyledCell(
      outStream, options.styler, ConsoleCell(sizeStr, AnsiCode.size, -12)
    );
    outStream.write(' ');
    writeStyledCell(
      outStream, options.styler, ConsoleCell(mtimeStr, AnsiCode.date, -19)
    );
    outStream.write(' ');
    writeStyledCell(
      outStream, options.styler, ConsoleCell(hStr, AnsiCode.hash, -14)
    );
    outStream.write(' ');
    writeEntryPath(outStream, e, options.styler);
    outStream.writeln();
  }
}

void printConsoleDuplicates(
  in DuplicateGroup[] groups,
  in OutputOptions options,
  File outStream = stdout
) {
  if (groups.length == 0) {
    outStream.writeln("No duplicate entries found.");
    return;
  }

  const DuplicateStats stats = summarizeDuplicates(groups);
  char[32] sizeBuf = void;

  foreach (ref const g; groups) {
    const string typeStr = formatEntryType(g.isDir);
    const string hStr = formatHash(g.sha256, options.fullHash);
    const char[] sizeStr = formatSizeHumanBuf(g.size, sizeBuf);

    outStream.write('[');
    writeStyledCell(
      outStream,
      options.styler,
      ConsoleCell(typeStr, g.isDir ? AnsiCode.dir : null)
    );
    outStream.write("] SHA256: ");
    writeStyledCell(
      outStream, options.styler, ConsoleCell(hStr, AnsiCode.hash)
    );
    outStream.write(" | Size: ");
    writeStyledCell(
      outStream, options.styler, ConsoleCell(sizeStr, AnsiCode.size)
    );
    outStream.writefln(" (%d copies)", g.entries.length);

    foreach (ref const e; g.entries) {
      outStream.write("  -> ");
      writeEntryPath(outStream, e, options.styler);
      outStream.writeln();
    }
  }

  const char[] wastedStr = formatSizeHumanBuf(stats.duplicateBytes, sizeBuf);
  outStream.writef(
    "\nSummary: %d duplicate group(s), %d wasted copies (",
    stats.groupCount,
    stats.duplicateCopies
  );
  writeStyledCell(
    outStream, options.styler, ConsoleCell(wastedStr, AnsiCode.size)
  );
  outStream.writeln(" recoverable)");
}

void printConsoleUnique(
  in Entry[] entries,
  in OutputOptions options,
  File outStream = stdout
) {
  if (entries.length == 0) {
    outStream.writeln("No unique entries found.");
    return;
  }

  printConsoleEntries(entries, options, outStream);
  outStream.writefln("\nTotal unique entries: %d", entries.length);
}

private:

struct ConsoleCell {
  const(char)[] text;
  string ansiCode;
  int width = 0;
}

void writeStyledCell(
  File outStream,
  in Styler styler,
  in ConsoleCell cell
) {
  const bool color = styler.enabled && cell.ansiCode.length > 0;
  if (color) {
    outStream.write("\033[", cell.ansiCode, "m");
  }
  if (cell.width == 0) {
    outStream.write(cell.text);
  } else {
    outStream.writef("%*s", cell.width, cell.text);
  }
  if (color) {
    outStream.write("\033[0m");
  }
}

void writeStyledCells(
  File outStream,
  in Styler styler,
  in ConsoleCell[] cells
) {
  foreach (i, ref const cell; cells) {
    if (i > 0) {
      outStream.write(' ');
    }
    writeStyledCell(outStream, styler, cell);
  }
  outStream.writeln();
}

void writeEntryPath(File outStream, in Entry e, in Styler styler) {
  if (e.rootName.length > 0) {
    writeStyledCell(
      outStream, styler, ConsoleCell(e.rootName, AnsiCode.root)
    );
    if (e.isDir) {
      if (e.relPath == "." || e.relPath.length == 0) {
        writeStyledCell(outStream, styler, ConsoleCell(":/", AnsiCode.dir));
        return;
      }
      outStream.write(":/");
      if (styler.enabled) {
        outStream.write("\033[", AnsiCode.dir, "m", e.relPath, "/\033[0m");
      } else {
        outStream.write(e.relPath, '/');
      }
      return;
    }
    outStream.write(":/", e.relPath);
    return;
  }

  if (e.isDir) {
    if (e.relPath == "." || e.relPath.length == 0) {
      writeStyledCell(outStream, styler, ConsoleCell("/", AnsiCode.dir));
    } else if (styler.enabled) {
      outStream.write("\033[", AnsiCode.dir, "m", e.relPath, "/\033[0m");
    } else {
      outStream.write(e.relPath, '/');
    }
    return;
  }
  outStream.write(e.relPath);
}

size_t countCodePoints(string s) @safe pure nothrow @nogc {
  size_t count = 0;
  foreach (const char c; s) {
    if ((c & 0xC0) != 0x80) {
      count++;
    }
  }
  return count;
}

size_t findSuffixStart(
  string s,
  size_t targetCodePoints
) @safe pure nothrow @nogc {
  if (targetCodePoints == 0 || s.length == 0) {
    return s.length;
  }
  size_t count = 0;
  size_t i = s.length;
  while (i > 0) {
    i--;
    if ((s[i] & 0xC0) != 0x80) {
      count++;
      if (count == targetCodePoints) {
        return i;
      }
    }
  }
  return 0;
}

string truncatePathLeft(string path, size_t maxLen) {
  if (maxLen == 0) {
    return "";
  }
  if (path.length <= maxLen || countCodePoints(path) <= maxLen) {
    return path;
  }
  if (maxLen <= 3) {
    const size_t start = findSuffixStart(path, maxLen);
    return path[start .. $];
  }
  const size_t start = findSuffixStart(path, maxLen - 3);
  return "..." ~ path[start .. $];
}

unittest {
  import orglistremo.internal.testutil : captureOutput;
  import orglistremo.model : Root;

  Styler styler;
  styler.enabled = false;

  // Test formatEntryPath
  Entry e1 = Entry(1, 1, "r1", "doc.txt", ".", "doc.txt", false, 10, 0, "h");
  assert(formatEntryPath(e1, styler) == "r1:/doc.txt");

  Entry e2 = Entry(2, 1, "r1", "photos", ".", "photos", true, 0, 0, "h");
  assert(formatEntryPath(e2, styler) == "r1:/photos/");

  Entry e3 = Entry(3, 1, "r1", ".", null, ".", true, 0, 0, "h");
  assert(formatEntryPath(e3, styler) == "r1:/");

  // Test styled formatEntryPath
  Styler coloredStyler;
  coloredStyler.enabled = true;
  assert(formatEntryPath(e1, coloredStyler) == "\033[1;35mr1\033[0m:/doc.txt");
  assert(
    formatEntryPath(e2, coloredStyler) ==
    "\033[1;35mr1\033[0m:/\033[1;34mphotos/\033[0m"
  );

  // Test printConsoleRoots without colors
  OutputOptions optsNoColor;
  optsNoColor.styler.enabled = false;

  Root r = Root(1, "main", "/mnt/data", 1000, 2000, 0, true, false);
  RootSummary[] roots = [RootSummary(r, 10, 2, 2048)];

  const rootsOut = captureOutput((File f) {
    printConsoleRoots(roots, optsNoColor, f);
  });
  import std.string : splitLines;
  const rootLines = rootsOut.splitLines();
  assert(rootLines.length >= 2);
  assert(rootLines[0].length > 0);
  assert(rootLines[1].length > 0);

  // Test printConsoleRoots with colors (verifying alignment not corrupted)
  OutputOptions optsColor;
  optsColor.styler.enabled = true;
  captureOutput((File f) {
    printConsoleRoots(roots, optsColor, f);
  });

  // Test printConsoleEntries (uncolored and colored)
  captureOutput((File f) {
    printConsoleEntries([e1, e2], optsNoColor, f);
  });
  captureOutput((File f) {
    printConsoleEntries([e1, e2], optsColor, f);
  });

  // Test printConsoleDuplicates (uncolored and colored)
  DuplicateGroup dg;
  dg.sha256 = "abc123456789";
  dg.size = 100;
  dg.isDir = false;
  dg.entries = [e1];
  captureOutput((File f) {
    printConsoleDuplicates([dg], optsNoColor, f);
  });
  captureOutput((File f) {
    printConsoleDuplicates([dg], optsColor, f);
  });

  // Test printConsoleUnique (uncolored and colored)
  captureOutput((File f) {
    printConsoleUnique([e1], optsNoColor, f);
  });
  captureOutput((File f) {
    printConsoleUnique([e1], optsColor, f);
  });

  // Test truncatePathLeft
  import std.utf : validate;
  assert(truncatePathLeft("short.txt", 20) == "short.txt");
  assert(truncatePathLeft("abcdefghij", 5) == "...ij");
  assert(truncatePathLeft("abcdefghij", 2) == "ij");
  assert(truncatePathLeft("abcdefghij", 0) == "");

  // Multibyte 2-byte characters (Cyrillic: 9 chars, 18 bytes)
  const string cyrillic = "документы";
  assert(truncatePathLeft(cyrillic, 10) == "документы");
  assert(truncatePathLeft(cyrillic, 5) == "...ты");
  assert(truncatePathLeft(cyrillic, 2) == "ты");
  validate(truncatePathLeft(cyrillic, 5));

  // Multibyte 3-byte characters (CJK: 7 chars, 21 bytes)
  const string japanese = "日本語テキスト";
  assert(truncatePathLeft(japanese, 8) == "日本語テキスト");
  assert(truncatePathLeft(japanese, 5) == "...スト");
  assert(truncatePathLeft(japanese, 2) == "スト");
  validate(truncatePathLeft(japanese, 5));

  // Test ConsoleProgressReporter with enableTtyForTest(true)
  File progOut = File.tmpfile();
  auto reporter = new ConsoleProgressReporter(optsNoColor, 1000, progOut);
  reporter.enableTtyForTest();

  SyncProgress sp1;
  sp1.phase = SyncPhase.scanning;
  sp1.currentPath = "dir/file.txt";
  sp1.fileCount = 5;
  sp1.dirCount = 2;
  sp1.totalBytes = 1024;
  reporter.update(sp1);
  assert(reporter.currentVisibleLength > 0);

  // Immediate update with same phase should be throttled by interval
  const lenAfterFirst = reporter.currentVisibleLength;
  sp1.fileCount = 6;
  reporter.update(sp1);
  assert(reporter.currentVisibleLength == lenAfterFirst);

  // Phase change bypasses throttling
  SyncProgress sp2;
  sp2.phase = SyncPhase.hashing;
  sp2.currentPath = "big.bin";
  sp2.fileCount = 6;
  sp2.dirCount = 2;
  sp2.totalBytes = 2048;
  sp2.fileBytesHashed = 500;
  sp2.fileBytesTotal = 1000;
  reporter.update(sp2);
  assert(reporter.currentVisibleLength > 0);

  // Saving phase
  SyncProgress sp3;
  sp3.phase = SyncPhase.saving;
  reporter.update(sp3);

  // Clear resets visible length to 0
  reporter.clear();
  assert(reporter.currentVisibleLength == 0);

  // Test ConsoleProgressReporter with enableTtyForTest(false) -> does not write
  File nonTtyOut = File.tmpfile();
  auto nonTtyReporter = new ConsoleProgressReporter(
    optsNoColor, 1000, nonTtyOut
  );
  nonTtyReporter.enableTtyForTest(false);
  nonTtyReporter.update(sp1);
  assert(nonTtyReporter.currentVisibleLength == 0);

  // Test ConsoleProgressReporter with optsColor: emits \033[K on line overwrite
  SyncProgress longSp;
  longSp.phase = SyncPhase.hashing;
  longSp.currentPath = "long_path_name.bin";
  longSp.fileCount = 1;
  longSp.dirCount = 0;
  longSp.totalBytes = 1000;
  longSp.fileBytesHashed = 230;
  longSp.fileBytesTotal = 1000;

  SyncProgress shortSp;
  shortSp.phase = SyncPhase.hashing;
  shortSp.currentPath = "short.bin";
  shortSp.fileCount = 1;
  shortSp.dirCount = 0;
  shortSp.totalBytes = 1000;
  shortSp.fileBytesHashed = 230;
  shortSp.fileBytesTotal = 1000;

  const colorProgOut = captureOutput((File f) {
    auto colorReporter = new ConsoleProgressReporter(optsColor, 0, f);
    colorReporter.enableTtyForTest();
    colorReporter.update(longSp);
    colorReporter.update(shortSp);
    colorReporter.clear();
    assert(colorReporter.currentVisibleLength == 0);
  });
  import std.algorithm.searching : canFind;
  assert(canFind(colorProgOut, "\033[K"));

  // Test ConsoleProgressReporter with optsNoColor emits spaces on shorter line
  const noColorProgOut = captureOutput((File f) {
    auto noColorReporter = new ConsoleProgressReporter(optsNoColor, 0, f);
    noColorReporter.enableTtyForTest();
    noColorReporter.update(longSp);
    noColorReporter.update(shortSp);
  });
  assert(canFind(noColorProgOut, "   "));
}
