module orglistremo.profile;

import orglistremo.config : resolveProfilePath;
import std.json : JSONType, JSONValue, parseJSON;
import std.stdio : stderr, writefln;
import std.typecons : Nullable;

package(orglistremo):

/// Keys accepted in a profile. Keep in sync with
/// assets/orglistremo/default.json and the table in README.md.
immutable string[] profileKeys = [
  "db",
  "thumbs-db",
  "thumbs-data-dir",
  "thumb-size",
  "thumb-format",
  "format",
  "color",
  "full-hash",
  "busy-timeout"
];

/// Option values read from a JSON profile. Empty strings and null Nullables
/// mean the option is not set.
struct Profile {
  string db;
  string thumbsDb;
  string thumbsDataDir;
  string thumbSize;
  string thumbFormat;
  string format;
  string color;
  Nullable!bool fullHash;
  Nullable!uint busyTimeoutMs;
}

/// Removes --profile / -p from args and loads the named profile, if any.
bool extractProfile(ref string[] args, out Profile profile) {
  import std.getopt : config, getopt;

  string nameOrPath;
  bool isGiven;
  void onProfile(string option, string value) {
    nameOrPath = value;
    isGiven = true;
  }

  try {
    // keepEndOfOptions leaves "--" for the main option parsing pass.
    getopt(
      args,
      config.passThrough,
      config.caseSensitive,
      config.keepEndOfOptions,
      "profile|p", &onProfile
    );
  } catch (Exception e) {
    stderr.writefln("Error parsing global options: %s", e.msg);
    return false;
  }
  return !isGiven || loadProfile(nameOrPath, profile);
}

bool loadProfile(string nameOrPath, out Profile profile) {
  import std.exception : enforce;
  import std.file : exists, readText;
  import std.path : absolutePath, dirName;

  if (nameOrPath.length == 0) {
    stderr.writefln("Error: Profile name must not be empty.");
    return false;
  }
  const string path = resolveProfilePath(nameOrPath);
  try {
    enforce(exists(path), "file not found");
    const JSONValue json = parseJSON(readText(path));
    enforce(json.type == JSONType.object, "expected a JSON object");
    const string baseDir = dirName(absolutePath(path));
    foreach (string key, const JSONValue value; json.object) {
      applyKey(profile, key, value, baseDir);
    }
    return true;
  } catch (Exception e) {
    stderr.writefln("Error in profile '%s': %s", path, e.msg);
    return false;
  }
}

/// Returns the thumbnail data directory of the profile, or null when the
/// command line replaces the thumbnail database it belongs to.
string profileDataDir(in Profile profile, string cliThumbsDb) {
  const bool isDbReplaced =
    cliThumbsDb.length > 0 && profile.thumbsDb.length > 0;
  return isDbReplaced ? null : profile.thumbsDataDir;
}

private:

void applyKey(
  ref Profile profile,
  string key,
  in JSONValue value,
  string baseDir
) {
  import std.algorithm.searching : canFind;
  import std.exception : enforce;
  import std.format : format;

  enforce(
    profileKeys.canFind(key),
    format("unknown key '%s'. Supported keys: %-(%s, %)", key, profileKeys)
  );
  if (value.type == JSONType.null_) {
    return;
  }

  switch (key) {
    case "db":
      profile.db = readPath(key, value, baseDir);
      break;
    case "thumbs-db":
      profile.thumbsDb = readPath(key, value, baseDir);
      break;
    case "thumbs-data-dir":
      profile.thumbsDataDir = readPath(key, value, baseDir);
      break;
    case "thumb-size":
      profile.thumbSize = readSize(key, value);
      break;
    case "thumb-format":
      profile.thumbFormat = readString(key, value);
      break;
    case "format":
      profile.format = readString(key, value);
      break;
    case "color":
      profile.color = readString(key, value);
      break;
    case "full-hash":
      profile.fullHash = readBool(key, value);
      break;
    case "busy-timeout":
      profile.busyTimeoutMs = readUint(key, value);
      break;
    default:
      assert(false, "Unhandled profile key: " ~ key);
  }
}

string readString(string key, in JSONValue value) {
  import std.exception : enforce;

  enforce(
    value.type == JSONType.string && value.str.length > 0,
    "'" ~ key ~ "' must be a non-empty string or null"
  );
  return value.str;
}

string readPath(string key, in JSONValue value, string baseDir) {
  import std.path : buildPath, expandTilde;

  const string raw = readString(key, value);
  // buildPath returns the last argument as is when it is absolute.
  return raw == ":memory:" ? raw : buildPath(baseDir, expandTilde(raw));
}

string readSize(string key, in JSONValue value) {
  import std.conv : to;

  return value.type == JSONType.integer
    ? value.integer.to!string
    : readString(key, value);
}

bool readBool(string key, in JSONValue value) {
  import std.exception : enforce;

  enforce(
    value.type == JSONType.true_ || value.type == JSONType.false_,
    "'" ~ key ~ "' must be true, false or null"
  );
  return value.boolean;
}

uint readUint(string key, in JSONValue value) {
  import std.exception : enforce;
  import std.format : format;

  enforce(
    value.type == JSONType.integer &&
      value.integer >= 0 && value.integer <= uint.max,
    format("'%s' must be an integer from 0 to %d, or null", key, uint.max)
  );
  return cast(uint) value.integer;
}

unittest {
  import orglistremo.internal.testutil : TempDir;
  import std.file : write;
  import std.path : expandTilde;

  TempDir tmp = TempDir("profile");
  const string path = tmp.subPath("my.json");

  // Values, relative paths and tilde expansion
  write(path, `{"db": "cat.db", "thumbs-db": "~/t.db", "thumb-size": 128,
    "thumbs-data-dir": "/abs/data", "full-hash": true, "busy-timeout": 5,
    "color": null}`);
  Profile p;
  assert(loadProfile(path, p));
  assert(p.db == tmp.subPath("cat.db"));
  assert(p.thumbsDb == expandTilde("~/t.db"));
  assert(p.thumbsDataDir == "/abs/data");
  assert(p.thumbSize == "128");
  assert(p.fullHash.get);
  assert(p.busyTimeoutMs.get == 5);
  assert(p.color.length == 0);

  assert(profileDataDir(p, null) == "/abs/data");
  assert(profileDataDir(p, "/other/thumbs.db") is null);
  p.thumbsDb = null;
  assert(profileDataDir(p, "/other/thumbs.db") == "/abs/data");

  // Extraction keeps other arguments and "--"
  string[] args = ["listremo", "list", "-p", path, "--db", "x", "--", "-p"];
  assert(extractProfile(args, p));
  assert(args == ["listremo", "list", "--db", "x", "--", "-p"]);
  assert(p.db == tmp.subPath("cat.db"));

  write(path, `{"db": ":memory:", "thumb-size": "large"}`);
  assert(loadProfile(path, p));
  assert(p.db == ":memory:");
  assert(p.thumbSize == "large");
  assert(p.fullHash.isNull && p.busyTimeoutMs.isNull);

  foreach (string bad; [
    `{"bogus": 1}`, `{"output": "x.html"}`, `{"db": 1}`, `{"db": ""}`,
    `{"full-hash": "yes"}`, `{"busy-timeout": -1}`,
    `{"busy-timeout": 4294967296}`, `{"thumb-size": 1.5}`, `[]`, `{"db"`
  ]) {
    write(path, bad);
    assert(!loadProfile(path, p), bad);
  }
  assert(!loadProfile(tmp.subPath("missing.json"), p));
  assert(!loadProfile("", p));
  string[] noValue = ["listremo", "-p"];
  assert(!extractProfile(noValue, p));
}

// The sample profile must list exactly the supported keys.
unittest {
  import orglistremo.internal.testutil : TempDir;
  import std.algorithm.sorting : sort;
  import std.array : array;
  import std.file : write;

  enum string sample = import("orglistremo/default.json");
  string[] keys = parseJSON(sample).object.keys;
  assert(keys.sort.array == profileKeys.dup.sort.array);

  TempDir tmp = TempDir("profile_sample");
  write(tmp.subPath("default.json"), sample);
  Profile p;
  assert(loadProfile(tmp.subPath("default.json"), p));
  assert(p.format == "console" && p.color == "auto");
  assert(p.busyTimeoutMs.get == 60_000);

  // Every key has a handler that accepts or rejects a value cleanly
  foreach (string key; profileKeys) {
    try {
      applyKey(p, key, JSONValue("x"), "/");
    } catch (Exception e) {
      assert(e.msg.length > 0);
    }
  }
}
