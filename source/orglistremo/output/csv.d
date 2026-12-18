module orglistremo.output.csv;

import orglistremo.model : DuplicateGroup, Entry, RootSummary;
import orglistremo.output.units : formatEntryType, formatIso8601Buf;
import std.stdio : File, stdout;

package(orglistremo):

void printCsvRoots(in RootSummary[] summaries, File outStream = stdout) {
  outStream.writeln(
    "name,path,last_sync,file_count,dir_count,total_size,free_space"
  );
  char[32] tsBuf = void;
  foreach (ref s; summaries) {
    const char[] syncStr = s.root.hasLastSync
      ? formatIso8601Buf(s.root.lastSync, tsBuf)
      : "";
    writeCsvField(outStream, s.root.name);
    outStream.write(',');
    writeCsvField(outStream, s.root.path);
    outStream.writef(
      ",%s,%d,%d,%d,",
      syncStr,
      s.fileCount,
      s.dirCount,
      s.totalSize
    );
    if (s.root.hasFreeSpace) {
      outStream.writefln("%d", s.root.freeSpace);
    } else {
      outStream.writeln();
    }
  }
}

void printCsvEntries(in Entry[] entries, File outStream = stdout) {
  outStream.writeln("root,full_path,rel_path,type,size,mtime,sha256");
  char[32] tsBuf = void;
  foreach (ref e; entries) {
    writeCsvField(outStream, e.rootName);
    outStream.write(',');
    writeCsvFullPath(outStream, e);
    outStream.write(',');
    writeCsvField(outStream, e.relPath);
    outStream.writef(
      ",%s,%d,%s,",
      formatEntryType(e.isDir, true),
      e.size,
      formatIso8601Buf(e.mtime, tsBuf)
    );
    writeCsvField(outStream, e.sha256);
    outStream.writeln();
  }
}

void printCsvDuplicates(
  in DuplicateGroup[] groups,
  File outStream = stdout
) {
  writeHashQueryHeader(outStream);
  foreach (ref g; groups) {
    foreach (ref e; g.entries) {
      writeHashQueryRow(e, outStream);
    }
  }
}

void printCsvUnique(in Entry[] entries, File outStream = stdout) {
  writeHashQueryHeader(outStream);
  foreach (ref e; entries) {
    writeHashQueryRow(e, outStream);
  }
}

private:

void writeHashQueryHeader(File outStream) {
  outStream.writeln("sha256,size,type,root,full_path,rel_path,mtime");
}

void writeHashQueryRow(in Entry e, File outStream) {
  char[32] tsBuf = void;
  writeCsvField(outStream, e.sha256);
  outStream.writef(",%d,%s,", e.size, formatEntryType(e.isDir, true));
  writeCsvField(outStream, e.rootName);
  outStream.write(',');
  writeCsvFullPath(outStream, e);
  outStream.write(',');
  writeCsvField(outStream, e.relPath);
  outStream.writefln(",%s", formatIso8601Buf(e.mtime, tsBuf));
}

bool needsCsvQuoting(const(char)[] val) @safe pure nothrow @nogc {
  foreach (const char c; val) {
    if (c == ',' || c == '"' || c == '\n' || c == '\r') {
      return true;
    }
  }
  return false;
}

void writeCsvField(File outStream, const(char)[] val) {
  if (!needsCsvQuoting(val)) {
    outStream.write(val);
    return;
  }
  outStream.write('"');
  foreach (const char c; val) {
    if (c == '"') {
      outStream.write("\"\"");
    } else {
      outStream.write(c);
    }
  }
  outStream.write('"');
}

void writeCsvFullPath(File outStream, in Entry e) {
  if (!needsCsvQuoting(e.rootName) && !needsCsvQuoting(e.relPath)) {
    if (e.rootName.length == 0) {
      outStream.write(e.relPath == "." ? "/" : e.relPath);
    } else if (e.relPath == "." || e.relPath.length == 0) {
      outStream.write(e.rootName, ":/");
    } else {
      outStream.write(e.rootName, ":/", e.relPath);
    }
    return;
  }
  writeCsvField(outStream, e.fullPath());
}

string escapeCsvField(string val) {
  if (!needsCsvQuoting(val)) {
    return val;
  }

  import std.array : Appender, appender;
  Appender!string app = appender!string();
  app.reserve(val.length + 8);
  app.put('"');
  foreach (c; val) {
    if (c == '"') {
      app.put("\"\"");
    } else {
      app.put(c);
    }
  }
  app.put('"');
  return app.data;
}

unittest {
  import orglistremo.internal.testutil : captureOutput;
  import orglistremo.model : Root;
  import orglistremo.output.units : formatIso8601;

  assert(escapeCsvField("simple") == "simple");
  assert(escapeCsvField("simple").ptr is "simple".ptr);
  assert(escapeCsvField("with,comma") == "\"with,comma\"");
  assert(escapeCsvField("with\"quote") == "\"with\"\"quote\"");
  assert(escapeCsvField("line\nbreak") == "\"line\nbreak\"");

  assert(formatIso8601(0) == "");
  const iso = formatIso8601(1700000000);
  assert(iso.length == 19);
  assert(iso[10] == 'T');

  // Test printCsvRoots with and without lastSync and freeSpace
  Root r1 = Root(1, "r1", "/mnt/r1", 1000, 1700000000, 5000, true, true);
  Root r2 = Root(2, "r2", "/mnt/r2", 1000, 0, 0, false, false);
  RootSummary[] roots = [
    RootSummary(r1, 5, 1, 100),
    RootSummary(r2, 0, 0, 0)
  ];

  const rootsCsv = captureOutput((File f) {
    printCsvRoots(roots, f);
  });
  import std.string : endsWith, splitLines, strip;
  const rootLines = rootsCsv.splitLines();
  assert(rootLines.length >= 3);
  assert(
    rootLines[0] ==
    "name,path,last_sync,file_count,dir_count,total_size,free_space"
  );
  assert(rootLines[1].strip().endsWith(",5000"));
  assert(rootLines[2].strip().endsWith(","));

  // Test printCsvEntries (plain and quoted path)
  Entry e = Entry(
    1, 1, "r1", "doc.txt", ".", "doc.txt", false, 10, 1700000000, "abc"
  );
  Entry eQuoted = Entry(
    2, 1, "r1", "a,b\"c.txt", ".", "a,b\"c.txt", false, 20, 1700000000, "def"
  );
  const entriesCsv = captureOutput((File f) {
    printCsvEntries([e, eQuoted], f);
  });
  import std.algorithm.searching : canFind;
  assert(entriesCsv.canFind("r1,r1:/doc.txt,doc.txt,F,10,"));
  assert(entriesCsv.canFind(`r1,"r1:/a,b""c.txt","a,b""c.txt",F,20,`));

  // Test printCsvDuplicates
  DuplicateGroup dg;
  dg.sha256 = "abc";
  dg.size = 10;
  dg.isDir = false;
  dg.entries = [e];
  captureOutput((File f) {
    printCsvDuplicates([dg], f);
  });

  // Test printCsvUnique
  captureOutput((File f) {
    printCsvUnique([e], f);
  });
}
