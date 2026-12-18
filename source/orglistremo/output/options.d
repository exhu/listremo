module orglistremo.output.options;

import orglistremo.thumb.model : defaultThumbSize, ThumbFormat;
import std.stdio : writeln;

enum OutputFormat {
  console,
  csv,
  html
}

enum ColorMode {
  autoMode,
  always,
  never
}

enum AnsiCode : string {
  bold = "1",
  header = "1;36",
  root = "1;35",
  dir = "1;34",
  size = "33",
  hash = "2;37",
  date = "32"
}

struct Styler {
  string wrap(string text, string code) const @safe pure nothrow {
    return enabled ? "\033[" ~ code ~ "m" ~ text ~ "\033[0m" : text;
  }

  string bold(string s) const @safe pure nothrow {
    return wrap(s, AnsiCode.bold);
  }

  string header(string s) const @safe pure nothrow {
    return wrap(s, AnsiCode.header);
  }

  string root(string s) const @safe pure nothrow {
    return wrap(s, AnsiCode.root);
  }

  string dir(string s) const @safe pure nothrow {
    return wrap(s, AnsiCode.dir);
  }

  string size(string s) const @safe pure nothrow {
    return wrap(s, AnsiCode.size);
  }

  string hash(string s) const @safe pure nothrow {
    return wrap(s, AnsiCode.hash);
  }

  string date(string s) const @safe pure nothrow {
    return wrap(s, AnsiCode.date);
  }

  bool enabled;
}

struct OutputThumbOptions {
  string thumbsDbPath;
  string dataDir;
  uint size = defaultThumbSize;
  bool hasSize;
  ThumbFormat format = ThumbFormat.webp;
  bool hasFormat;
  uint busyTimeoutMs = 60_000;
}

struct OutputOptions {
  OutputFormat format = OutputFormat.console;
  Styler styler;
  bool fullHash = false;
  string outputPath;
  OutputThumbOptions thumbs;
}

void info(in OutputOptions opts, string msg) {
  if (opts.format == OutputFormat.console) {
    writeln(msg);
  }
}

unittest {
  Styler styler;
  styler.enabled = false;
  assert(styler.bold("abc") == "abc");
  assert(styler.root("r1") == "r1");

  styler.enabled = true;
  assert(styler.bold("abc") == "\033[1mabc\033[0m");
  assert(styler.root("r1") == "\033[1;35mr1\033[0m");

  OutputOptions opts;
  assert(opts.format == OutputFormat.console);
  assert(!opts.styler.enabled);
  assert(!opts.fullHash);
}
