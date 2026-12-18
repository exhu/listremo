#!/usr/bin/env rdmd
// Inspects version, release tags, commits, and changelog for prepare-release.
module check_release;

import std.algorithm.searching : startsWith;
import std.file : exists, readText;
import std.format : format;
import std.path : buildPath;
import std.process : execute;
import std.stdio : stderr, writefln, writeln;
import std.string : indexOf, split, splitLines, strip;

enum ReleaseStatus {
  ready,
  needsVersionBump,
  alreadyReleased,
  invalidVersionFormat
}

struct SemVer {
  int opCmp(in SemVer rhs) const @safe pure nothrow @nogc {
    if (major != rhs.major) {
      return major < rhs.major ? -1 : 1;
    }
    if (minor != rhs.minor) {
      return minor < rhs.minor ? -1 : 1;
    }
    if (patch != rhs.patch) {
      return patch < rhs.patch ? -1 : 1;
    }
    return 0;
  }

  bool opEquals(in SemVer rhs) const @safe pure nothrow @nogc {
    return major == rhs.major && minor == rhs.minor && patch == rhs.patch;
  }

  string formatThreePart() const {
    return format("%d.%d.%d", major, minor, patch);
  }

  SemVer nextPatch() const @safe pure nothrow @nogc {
    return SemVer(major, minor, patch + 1, true);
  }

  SemVer nextMinor() const @safe pure nothrow @nogc {
    return SemVer(major, minor + 1, 0, true);
  }

  int major;
  int minor;
  int patch;
  bool hasPatch;
}

struct ReleaseTag {
  string name;
  SemVer semver;
  bool isThreePart;
}

struct ReleaseInputs {
  string appVersion;
  const(ReleaseTag)[] tags;
  const(string)[] commits;
  const(string)[] trackedChanges;
  bool changelogHasVersion;
  bool headAtLatestTag;
}

struct ReleaseReport {
  ReleaseStatus status;
  string appVersion;
  string targetTag;
  bool targetTagExists;
  bool hasLatestTag;
  ReleaseTag latestTag;
  bool versionIncremented;
  const(string)[] commits;
  const(string)[] trackedChanges;
  bool changelogHasVersion;
  SemVer suggestedPatch;
  SemVer suggestedMinor;
}

int main(string[] args) {
  const string repoDir = (args.length > 1) ? args[1] : ".";
  const string versionPath = buildPath(
    repoDir, "source", "orglistremo", "app_version.d"
  );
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
    const ReleaseReport report = inspectRepository(repoDir, appVer);
    printReport(report);
    return statusExitCode(report.status);
  } catch (Exception ex) {
    stderr.writefln("Error: %s", ex.msg);
    return 1;
  }
}

private:

ReleaseReport inspectRepository(string repoDir, string appVer) {
  const ReleaseTag[] tags = collectReleaseTags(repoDir);
  ReleaseTag latestTag;
  const bool hasLatest = findLatestTag(tags, latestTag);

  const string[] commits = hasLatest
    ? runGitLines(repoDir, ["log", latestTag.name ~ "..HEAD", "--oneline"])
    : runGitLines(repoDir, ["log", "--oneline"]);
  const string[] tracked = collectTrackedChanges(repoDir);
  const bool headAtLatest = hasLatest && isHeadAtTag(repoDir, latestTag.name);

  const string changelogPath = buildPath(repoDir, "CHANGELOG.md");
  const bool hasEntry = exists(changelogPath)
    && hasChangelogSection(readText(changelogPath), appVer);

  const ReleaseInputs inputs = ReleaseInputs(
    appVer, tags, commits, tracked, hasEntry, headAtLatest
  );
  return evaluateRelease(inputs);
}

string extractAppVersion(string content) {
  foreach (string rawLine; content.splitLines()) {
    const string line = rawLine.strip();
    const ptrdiff_t keyIdx = line.indexOf("appVersion");
    if (keyIdx < 0) {
      continue;
    }
    const ptrdiff_t firstQuote = line.indexOf('"', keyIdx);
    if (firstQuote < 0) {
      continue;
    }
    const ptrdiff_t secondQuote = line.indexOf('"', firstQuote + 1);
    if (secondQuote > firstQuote + 1) {
      return line[firstQuote + 1 .. secondQuote];
    }
  }
  return "";
}

bool parseNonNegInt(string token, out int value) @safe pure nothrow @nogc {
  if (token.length == 0) {
    return false;
  }
  int acc = 0;
  foreach (char ch; token) {
    if (ch < '0' || ch > '9') {
      return false;
    }
    const int digit = ch - '0';
    if (acc > (int.max - digit) / 10) {
      return false;
    }
    acc = acc * 10 + digit;
  }
  value = acc;
  return true;
}

bool parseSemVer(string text, out SemVer result) {
  const string[] parts = text.split(".");
  if (parts.length != 2 && parts.length != 3) {
    return false;
  }
  int major = 0;
  int minor = 0;
  int patch = 0;
  if (!parseNonNegInt(parts[0], major) || !parseNonNegInt(parts[1], minor)) {
    return false;
  }
  const bool hasPatch = (parts.length == 3);
  if (hasPatch && !parseNonNegInt(parts[2], patch)) {
    return false;
  }
  result = SemVer(major, minor, patch, hasPatch);
  return true;
}

bool parseReleaseTag(string tagName, out ReleaseTag result) {
  if (tagName.length < 4 || tagName[0] != 'v') {
    return false;
  }
  SemVer parsed;
  if (!parseSemVer(tagName[1 .. $], parsed)) {
    return false;
  }
  result = ReleaseTag(tagName, parsed, parsed.hasPatch);
  return true;
}

bool findLatestTag(const(ReleaseTag)[] tags, out ReleaseTag latest) {
  if (tags.length == 0) {
    return false;
  }
  latest = tags[0];
  foreach (const ReleaseTag tag; tags[1 .. $]) {
    if (tag.semver > latest.semver
        || (tag.semver == latest.semver && tag.isThreePart
            && !latest.isThreePart)) {
      latest = tag;
    }
  }
  return true;
}

bool hasChangelogSection(string content, string appVer) {
  const string expected = "## " ~ appVer;
  foreach (string rawLine; content.splitLines()) {
    if (rawLine.strip() == expected) {
      return true;
    }
  }
  return false;
}

string[] runGitLines(string repoDir, string[] gitArgs) {
  const string[] cmd = ["git", "-C", repoDir] ~ gitArgs;
  const result = execute(cmd);
  if (result.status != 0) {
    throw new Exception(
      format("git %s failed: %s", gitArgs[0], result.output.strip())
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

bool isHeadAtTag(string repoDir, string tagName) {
  const string[] headRef = runGitLines(repoDir, ["rev-parse", "HEAD"]);
  const string[] tagRef = runGitLines(
    repoDir, ["rev-parse", tagName ~ "^{commit}"]
  );
  return headRef.length > 0 && tagRef.length > 0 && headRef[0] == tagRef[0];
}

ReleaseTag[] collectReleaseTags(string repoDir) {
  const string[] rawTags = runGitLines(repoDir, ["tag", "--list"]);
  ReleaseTag[] tags;
  foreach (string tagName; rawTags) {
    ReleaseTag parsed;
    if (parseReleaseTag(tagName, parsed)) {
      tags ~= parsed;
    }
  }
  return tags;
}

string[] collectTrackedChanges(string repoDir) {
  const string[] cmd = ["git", "-C", repoDir, "status", "--porcelain"];
  const result = execute(cmd);
  if (result.status != 0) {
    throw new Exception("git status failed: " ~ result.output.strip());
  }
  string[] tracked;
  foreach (string rawLine; result.output.splitLines()) {
    if (rawLine.length < 3 || rawLine.startsWith("??")) {
      continue;
    }
    tracked ~= rawLine;
  }
  return tracked;
}

void assignSuggestions(ref ReleaseReport report, in SemVer baseVer) {
  report.suggestedPatch = baseVer.nextPatch();
  report.suggestedMinor = baseVer.nextMinor();
}

ReleaseReport evaluateRelease(in ReleaseInputs input) {
  ReleaseReport report;
  report.appVersion = input.appVersion;
  report.commits = input.commits;
  report.trackedChanges = input.trackedChanges;
  report.changelogHasVersion = input.changelogHasVersion;
  report.hasLatestTag = findLatestTag(input.tags, report.latestTag);

  SemVer currentVer;
  const bool parsedAny = parseSemVer(input.appVersion, currentVer);
  if (!parsedAny || !currentVer.hasPatch) {
    report.status = ReleaseStatus.invalidVersionFormat;
    const SemVer baseVer = report.hasLatestTag
      ? report.latestTag.semver
      : (parsedAny ? currentVer : SemVer(0, 0, 0, true));
    assignSuggestions(report, baseVer);
    return report;
  }

  report.targetTag = "v" ~ currentVer.formatThreePart();
  foreach (const ReleaseTag tag; input.tags) {
    if (tag.isThreePart && tag.name == report.targetTag) {
      report.targetTagExists = true;
      break;
    }
  }

  report.versionIncremented = !report.hasLatestTag
    || currentVer > report.latestTag.semver;
  const SemVer baseVer = (report.hasLatestTag
      && report.latestTag.semver > currentVer)
    ? report.latestTag.semver
    : currentVer;
  assignSuggestions(report, baseVer);

  if (!report.targetTagExists && report.versionIncremented) {
    report.status = ReleaseStatus.ready;
    return report;
  }

  const bool hasNewWork = input.commits.length > 0
    || input.trackedChanges.length > 0;
  const bool behindLatest = report.hasLatestTag
    && currentVer < report.latestTag.semver;
  report.status = (hasNewWork || behindLatest || !input.headAtLatestTag)
    ? ReleaseStatus.needsVersionBump
    : ReleaseStatus.alreadyReleased;
  return report;
}

string statusLabel(ReleaseStatus status) {
  final switch (status) {
    case ReleaseStatus.ready:
      return "READY";
    case ReleaseStatus.needsVersionBump:
      return "NEEDS_VERSION_BUMP";
    case ReleaseStatus.alreadyReleased:
      return "ALREADY_RELEASED";
    case ReleaseStatus.invalidVersionFormat:
      return "INVALID_VERSION_FORMAT";
  }
}

int statusExitCode(ReleaseStatus status) {
  final switch (status) {
    case ReleaseStatus.ready:
      return 0;
    case ReleaseStatus.needsVersionBump:
      return 2;
    case ReleaseStatus.alreadyReleased:
      return 3;
    case ReleaseStatus.invalidVersionFormat:
      return 4;
  }
}

void printReport(in ReleaseReport report) {
  writefln("STATUS: %s", statusLabel(report.status));
  writefln("APP_VERSION: %s", report.appVersion);
  writefln(
    "TARGET_TAG: %s",
    report.targetTag.length > 0 ? report.targetTag : "invalid"
  );
  writefln("TARGET_TAG_EXISTS: %s", report.targetTagExists ? "yes" : "no");
  writefln(
    "LATEST_RELEASE_TAG: %s",
    report.hasLatestTag ? report.latestTag.name : "none"
  );
  writefln(
    "VERSION_INCREMENTED: %s", report.versionIncremented ? "yes" : "no"
  );
  writefln("COMMITS_SINCE_LATEST_TAG: %d", report.commits.length);
  writefln("TRACKED_CHANGES: %d", report.trackedChanges.length);
  writefln(
    "CHANGELOG_HAS_VERSION: %s", report.changelogHasVersion ? "yes" : "no"
  );

  if (report.status == ReleaseStatus.needsVersionBump
      || report.status == ReleaseStatus.invalidVersionFormat) {
    writefln("SUGGESTED_PATCH: %s", report.suggestedPatch.formatThreePart());
    writefln("SUGGESTED_MINOR: %s", report.suggestedMinor.formatThreePart());
  }

  if (report.commits.length > 0) {
    writeln("COMMITS:");
    foreach (string commitLine; report.commits) {
      writefln("  %s", commitLine);
    }
  }

  if (report.trackedChanges.length > 0) {
    writeln("TRACKED_CHANGES_LIST:");
    foreach (string changeLine; report.trackedChanges) {
      writefln("  %s", changeLine);
    }
  }
}

unittest {
  assert(extractAppVersion(`enum appVersion = "0.18.4";`) == "0.18.4");

  SemVer v;
  assert(parseSemVer("0.18.4", v) && v == SemVer(0, 18, 4, true) && v.hasPatch);
  assert(parseSemVer("0.18", v) && v == SemVer(0, 18, 0, false) && !v.hasPatch);
  assert(!parseSemVer("0.18.4.1", v));
  assert(!parseSemVer("abc", v));

  ReleaseTag tag;
  assert(parseReleaseTag("v0.18.4", tag) && tag.isThreePart);
  assert(parseReleaseTag("v0.18", tag) && !tag.isThreePart);
  assert(!parseReleaseTag("initial-working-app", tag));

  assert(hasChangelogSection("# Changelog\n\n## 0.18.4\n- fix\n", "0.18.4"));
  assert(!hasChangelogSection("# Changelog\n\n## 0.18.3\n", "0.18.4"));

  const ReleaseTag[] tags = [
    ReleaseTag("v0.14", SemVer(0, 14, 0, false), false),
    ReleaseTag("v0.18", SemVer(0, 18, 0, false), false)
  ];

  const ReleaseReport readyRep = evaluateRelease(
    ReleaseInputs("0.18.4", tags, ["abc1234 feat"], [], true, false)
  );
  assert(readyRep.status == ReleaseStatus.ready);
  assert(readyRep.targetTag == "v0.18.4");

  const ReleaseTag[] tagged = tags ~ ReleaseTag(
    "v0.18.4", SemVer(0, 18, 4, true), true
  );
  const ReleaseReport bumpRep = evaluateRelease(
    ReleaseInputs("0.18.4", tagged, ["def5678 fix"], [], true, false)
  );
  assert(bumpRep.status == ReleaseStatus.needsVersionBump);
  assert(bumpRep.suggestedPatch.formatThreePart() == "0.18.5");
  assert(bumpRep.suggestedMinor.formatThreePart() == "0.19.0");

  const ReleaseReport doneRep = evaluateRelease(
    ReleaseInputs("0.18.4", tagged, [], [], true, true)
  );
  assert(doneRep.status == ReleaseStatus.alreadyReleased);

  const ReleaseReport badFmt = evaluateRelease(
    ReleaseInputs("0.18", tags, ["abc1234 feat"], [], false, false)
  );
  assert(badFmt.status == ReleaseStatus.invalidVersionFormat);
}
