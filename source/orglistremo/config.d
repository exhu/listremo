module orglistremo.config;

import std.file : exists, mkdirRecurse;
import std.path : buildPath, dirName, expandTilde;
import std.process : environment;

string resolveDbPath(string cliDb = null) {
  return resolveDataFilePath(cliDb, "LISTREMO_DB", "listremo.db");
}

string resolveThumbsDbPath(string cliDb = null) {
  return resolveDataFilePath(cliDb, "LISTREMO_THUMBS_DB", "thumbs.db");
}

string resolveThumbsDataDir(string thumbsDbPath, string cliDir = null) {
  if (cliDir.length > 0) {
    return cliDir;
  }
  const string envDir = environment.get("LISTREMO_THUMBS_DIR", null);
  if (envDir.length > 0) {
    return envDir;
  }
  if (thumbsDbPath.length > 0 && thumbsDbPath != ":memory:") {
    const string dbDir = dirName(thumbsDbPath);
    if (dbDir.length > 0 && dbDir != ".") {
      return buildPath(dbDir, "thumbs_data");
    }
  }
  return buildPath(resolveDataDir(), "thumbs_data");
}

void ensureDbDirectory(string dbPath) {
  if (dbPath == ":memory:") {
    return;
  }
  const string dir = dirName(dbPath);
  if (dir.length > 0 && !exists(dir)) {
    mkdirRecurse(dir);
  }
}

private:

string resolveDataDir() {
  const string xdgData = environment.get("XDG_DATA_HOME", null);
  if (xdgData.length > 0) {
    return buildPath(xdgData, "listremo");
  }
  return buildPath(expandTilde("~/.local/share"), "listremo");
}

string resolveDataFilePath(string cliPath, string envVar, string fileName) {
  if (cliPath.length > 0) {
    return cliPath;
  }
  const string envPath = environment.get(envVar, null);
  if (envPath.length > 0) {
    return envPath;
  }
  return buildPath(resolveDataDir(), fileName);
}

unittest {
  // Test CLI override precedence
  assert(resolveDbPath("/custom/path.db") == "/custom/path.db");
  assert(resolveThumbsDbPath("/custom/thumbs.db") == "/custom/thumbs.db");
  assert(
    resolveThumbsDataDir("/custom/thumbs.db") == "/custom/thumbs_data"
  );
  assert(
    resolveThumbsDataDir("/custom/thumbs.db", "/override/dir") ==
      "/override/dir"
  );

  // In-memory does not create directories
  ensureDbDirectory(":memory:");
}
