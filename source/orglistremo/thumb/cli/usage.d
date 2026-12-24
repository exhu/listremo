module orglistremo.thumb.cli.usage;

import orglistremo.app_version : appVersion;
import std.stdio : writefln, writeln;

void printThumbUsage() {
  writefln("listremo-thumb %s - Thumbnail generator for listremo", appVersion);
  writeln();
  writeln("Usage: listremo-thumb [global options] <command> [command options]");
  writeln();
  writeln("Global options:");
  writeln("  -p, --profile <name|path>");
  writeln("                         Load options from a JSON profile");
  writeln("                         (~/.config/listremo/<name>.json)");
  writeln("  --db <path>            Path to listremo catalog DB (read-only)");
  writeln("  --thumbs-db <path>     Path to thumbnails SQLite DB");
  writeln("  --data-dir <path>      Directory for external thumbnails");
  writeln("  --busy-timeout <ms>    SQLite busy timeout in ms (default 60000)");
  writeln("  -h, --help             Show this help message");
  writeln();
  writeln("Commands:");
  writeln("  generate [target...]   Generate missing thumbnails incrementally");
  writeln("    --all                Process all cataloged roots");
  writeln("    --glob               Interpret target patterns as globs");
  writeln("    --sizes <list>       Comma-separated sizes or presets");
  writeln("                         (tiny=64, normal=128, large=256,");
  writeln("                          xlarge=512, xxlarge=1024; default 256)");
  writeln("    --format <fmt>       webp (default), jpeg, png, jxl");
  writeln("    --quality <1-100>    Encoding quality (default 80)");
  writeln("    --storage <mode>     db, dir, mixed (default mixed)");
  writeln(
    "    --inline-threshold   Max bytes stored inline in mixed mode"
  );
  writeln("                         (default 102400)");
  writeln("    --backend <name>     auto (default), ffmpeg");
  writeln("    --media <type>       all (default), image, video");
  writeln(
    "    -j, --jobs <N>       Parallel workers (default 1, 0 = CPUs)"
  );
  writeln("    --force              Regenerate existing thumbnails");
  writeln("    --dry-run            Show planned work without writing");
  writeln("    --no-progress        Disable progress output");
  writeln();
  writeln(
    "  delete                 Delete thumbnails by size, format, or storage"
  );
  writeln("    --size, --sizes <l>  Comma-separated sizes or presets");
  writeln(
    "    --format, --formats  Comma-separated formats (webp, jpeg, png, jxl)"
  );
  writeln("    --storage <kind>     all (default), db, dir");
  writeln(
    "    --all                Required if neither --sizes nor --formats is set"
  );
  writeln(
    "    --dry-run            Report matching thumbnails without deleting"
  );
  writeln("    --vacuum             Run VACUUM on thumbs.db after deletion");
  writeln("    --no-backup          Skip backup prompt before deleting");
  writeln();
  writeln(
    "  prune                  Remove unreferenced thumbs and orphans"
  );
  writeln("    --dry-run            Report removals without deleting");
  writeln("    --orphans-only       Only delete orphan files in --data-dir");
  writeln("    --vacuum             Run VACUUM on thumbs.db after deletion");
  writeln("    --no-backup          Skip backup prompt before pruning");
  writeln();
  writeln(
    "  status                 Show thumbnail DB stats and coverage"
  );
  writeln("    --paths              List catalog paths that have thumbnails");
  writeln("  export <sha256>        Export a thumbnail or print its file path");
  writeln("    --size <N>           Thumbnail size (default 256)");
  writeln("    --format <fmt>       webp (default), jpeg, png, jxl");
  writeln("    -o, --output <path>  Write thumbnail bytes to file");
  writeln("    --print-path         Print external file path (dir storage)");
  writeln(
    "  migrate [--no-backup]  Upgrade thumbs.db schema to latest"
  );
  writeln("  help                   Show this help message");
}
