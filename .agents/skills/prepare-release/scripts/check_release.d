#!/usr/bin/env rdmd
// Prints release state (version, tags, commits, tracked changes).
module check_release;

import std.algorithm.searching : canFind;
import std.file : exists, readText;
import std.process : execute;
import std.stdio : stderr, writefln;
import std.string : indexOf, splitLines, strip;

int main() {
  const string versionPath = "source/orglistremo/app_version.d";
  if (!exists(versionPath)) {
    stderr.writefln("Error: version file not found: %s", versionPath);
    return 1;
  }

  const string appVer = extractAppVersion(readText(versionPath));
  if (appVer.length == 0) {
    stderr.writefln("Error: could not parse appVersion in %s", versionPath);
    return 1;
  }

  try {
    const string targetTag = "v" ~ appVer;
    const string[] tags = runGitLines(
      ["tag", "--list", "v[0-9]*", "--sort=-v:refname"]
    );
    const string latestTag = tags.length > 0 ? tags[0] : "";
    const bool tagExists = tags.canFind(targetTag);
    const bool headAtLatest = latestTag.length > 0
      && runGitLines(["tag", "--points-at", "HEAD", "--list", latestTag])
        .length > 0;
    const string[] commits = latestTag.length > 0
      ? runGitLines(["log", latestTag ~ "..HEAD", "--oneline"])
      : runGitLines(["log", "--oneline"]);
    const string[] tracked = runGitLines(
      ["status", "--short", "--untracked-files=no"]
    );

    writefln("APP_VERSION: %s", appVer);
    writefln("TARGET_TAG: %s", targetTag);
    writefln("TARGET_TAG_EXISTS: %s", tagExists ? "yes" : "no");
    writefln("LATEST_TAG: %s", latestTag.length > 0 ? latestTag : "none");
    writefln("HEAD_AT_LATEST_TAG: %s", headAtLatest ? "yes" : "no");
    printList("COMMITS_SINCE_LATEST_TAG", commits);
    printList("TRACKED_CHANGES", tracked);
    return 0;
  } catch (Exception ex) {
    stderr.writefln("Error: %s", ex.msg);
    return 1;
  }
}

private:

string extractAppVersion(string content) {
  foreach (string rawLine; content.splitLines()) {
    const ptrdiff_t keyIdx = rawLine.indexOf("appVersion");
    if (keyIdx < 0) {
      continue;
    }
    const ptrdiff_t first = rawLine.indexOf('"', keyIdx);
    const ptrdiff_t second = first >= 0 ? rawLine.indexOf('"', first + 1) : -1;
    if (second > first + 1) {
      return rawLine[first + 1 .. second];
    }
  }
  return "";
}

string[] runGitLines(const(string)[] gitArgs) {
  const result = execute(["git"] ~ gitArgs);
  if (result.status != 0) {
    throw new Exception(
      "git " ~ gitArgs[0] ~ " failed: " ~ result.output.strip()
    );
  }
  string[] lines;
  foreach (string rawLine; result.output.splitLines()) {
    const string trimmed = rawLine.strip();
    if (trimmed.length > 0) {
      lines ~= trimmed;
    }
  }
  return lines;
}

void printList(string label, const(string)[] items) {
  writefln("%s: %d", label, items.length);
  foreach (string item; items) {
    writefln("  %s", item);
  }
}

unittest {
  assert(extractAppVersion(`enum appVersion = "0.18.4";`) == "0.18.4");
  assert(extractAppVersion(`// no version here`) == "");
}
