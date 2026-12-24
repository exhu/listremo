# listremo

A command-line tool to catalog and query offline files split across multiple
drives (referred to as storage roots, which may also be network or cloud
storage mounts).

Tested on Linux only.

`listremo` maintains a persistent SQLite catalog of indexed files and
directories, computes cryptographic hashes, detects duplicate and unique
entries across drives or within subtrees, and formats output as readable
console tables, RFC 4180 CSV streams, or standalone collapsible HTML trees.

The repository also includes `listremo-thumb`, a standalone companion CLI that
generates and manages image and video thumbnails in a separate SQLite database
(`thumbs.db`) without modifying the main catalog.

The application answers key questions about cataloged storage:
- What storage roots exist? (`listremo root list`)
- What files and directories live on a root or subtree, including their
  sizes and modification dates? (`listremo list <target>`)
- What duplicate files or directories exist within a specific root or subtree?
  (`listremo duplicates <target>`)
- What duplicate files or directories exist across all storage roots?
  (`listremo duplicates`)
- What files or directories are unique across all storage roots?
  (`listremo unique`)
- What files or directories are unique within a specific root?
  (`listremo unique <target>`)

## Features

- Storage root management:
  - Register storage roots with a unique name and mount path.
  - Update root mount paths (`set-path`).
  - Remove registered roots and their cataloged entries (`remove`).
  - List registered roots with total file count, directory count, and size.
  - Configure per-root ignore lists of glob patterns (`ignore`, `ignore-delete`)
    to skip matching files and directories during synchronization.
- Filesystem synchronization:
  - Recursive scanning of storage roots.
  - Incremental sync: detects unchanged files by size and modification
    timestamp to reuse existing hashes without re-reading file contents.
  - Detailed change reporting: lists added, modified, hash-mismatch,
    metadata-only, and removed files.
  - Atomic staged syncing with automatic backup prompt (`--no-backup`),
    cooperative lock protection (`--break-lock`), and an empty-root safety
    guard (`--force`).
  - Dry-run preview (`--dry-run`) to inspect which paths will be synced or
    ignored without calculating hashes or modifying the database.
  - Force re-hashing support with `--force-hash`.
  - Synchronize an individual root, a matching pattern, or all roots at once
    (`--all`), optionally in parallel (`-j`/`--jobs`).
- SHA-256 and Merkle directory hashing:
  - Streaming SHA-256 calculation for file contents (empty files hash as "0").
  - Deterministic Merkle tree hashing for directories based on sorted child
    entry names and hashes (empty directories hash as "0").
- Catalog browsing and filtering:
  - Query entries by root name (`root`) or scoped subtree (`root:/subpath`).
  - Filter entries by type: files, directories, or all entries.
  - Sort output by path, file size, or modification date.
  - Command alias `files` for `list`.
- Duplicate and unique detection:
  - Matches entries by type, size, and SHA-256 hash.
  - Find duplicate files or directories across all roots or scoped to a target.
  - Find unique files or directories across all roots or scoped to a target.
  - Filter by entry type: files, directories, or all (default: `file`).
  - Option to ignore empty files and empty directories (`--skip-empty`).
- Output formatting:
  - Colorized ANSI console table output with auto-detection for terminals.
  - Compact 8-character hashes by default, or full 64-character SHA-256
    hashes via `--full-hash`.
  - Write any formatted output directly to a file with `-o`/`--output`
    (creating parent directories as needed).
  - Machine-readable RFC 4180 compliant CSV export (`--csv` or `--format csv`).
  - Standalone HTML with collapsible directory trees (`--html` or
    `--format html`), plus optional inline clickable thumbnail previews via
    `--thumbs-db` when writing to a file with `-o`/`--output`.
- Thumbnail generation (`listremo-thumb`):
  - Opens `listremo.db` read-only and stores thumbnails in a separate
    `thumbs.db` (plus optional sharded `thumbs_data/` directory).
  - Supports images and videos (including animated `.gif`) via external
    `ffmpeg` and `ffprobe`.
  - Incremental, content-addressed by `(sha256, max_size, format)`; encodes to
    `webp` (default), `jpeg`, `png`, or `jxl` at multiple sizes or presets
    without upscaling.
  - Storage modes: `db` (inline SQLite BLOBs), `dir` (external sharded files),
    or `mixed` (default, inline up to 100 KiB).
  - Commands to `generate`, `delete`, `prune`, inspect `status`, `export`, and
    `migrate` thumbnails.
- Database and storage:
  - SQLite database backend with Write-Ahead Logging (WAL) and foreign keys.
  - Configurable catalog path via `--db <path>`, `LISTREMO_DB`, or default XDG
    data path (`$XDG_DATA_HOME/listremo/listremo.db`, falling back to
    `~/.local/share/listremo/listremo.db`).
  - Configurable thumbnail database and directory via `--thumbs-db` /
    `LISTREMO_THUMBS_DB` (default: `thumbs.db` in the same data directory) and
    `--data-dir` / `--thumbs-data-dir` / `LISTREMO_THUMBS_DIR` (default:
    sibling `thumbs_data/`).

## CLI Usage

### Global Options

- `-p, --profile <name|path>`: Load options from a JSON profile (see
  [Profiles](#profiles)).
- `--db <path>`: Path to SQLite database file.
- `--format <console|csv|html>`: Output format (default: `console`).
- `--csv`: Shorthand for `--format csv`.
- `--html`: Shorthand for `--format html`.
- `-o, --output <path>`: Write formatted output to a file instead of `stdout`.
- `--thumbs-db <path>`: Path to `thumbs.db` (read-only) to export thumbnails
  into `<output-without-ext>_img/` for HTML reports. Requires `--html` and
  `-o`/`--output`.
- `--thumb-size <size>`: Optional exact thumbnail size filter (`tiny`=64,
  `normal`=128, `large`=256, `xlarge`=512, `xxlarge`=1024, or pixels 1-16384).
  When omitted, selects the closest available size to `256` (preferring larger
  on ties).
- `--thumb-format <fmt>`: Optional exact thumbnail format filter (`webp`,
  `jpeg`/`jpg`, `png`, `jxl`). When omitted, prefers `webp` > `jpeg` > `png` >
  `jxl`.
- `--thumbs-data-dir <path>`: Optional directory override for external
  thumbnail files (defaults to `LISTREMO_THUMBS_DIR` or sibling `thumbs_data/`).
- `--color <auto|always|never>`: Control ANSI color rendering (default: `auto`).
- `--full-hash`: Display full 64-character SHA-256 hashes in console output.
- `--busy-timeout <ms>`: SQLite busy timeout in milliseconds (default: `60000`).
- `-h, --help`: Display the help message and exit.

### Profiles

A profile is a JSON file with options you would otherwise repeat on every call.
Both `listremo` and `listremo-thumb` can use the same profile:

```bash
listremo -p my list 'tux%'
listremo-thumb -p my status
```

A bare name such as `my` loads `$XDG_CONFIG_HOME/listremo/my.json` (default
`~/.config/listremo/my.json`). A value containing `/` or ending in `.json` is
used as a file path.

[`assets/orglistremo/default.json`](assets/orglistremo/default.json) lists all
supported keys. It is never loaded automatically; copy it, then edit the values
and remove the keys you do not need:

```bash
mkdir -p ~/.config/listremo
cp assets/orglistremo/default.json ~/.config/listremo/my.json
```

| Key               | Value                              | Used by  |
|-------------------|------------------------------------|----------|
| `db`              | path                               | both     |
| `thumbs-db`       | path                               | both     |
| `thumbs-data-dir` | path (`--data-dir` in thumbnailer) | both     |
| `thumb-size`      | pixels or preset name              | listremo |
| `thumb-format`    | `webp`, `jpeg`, `png`, `jxl`       | listremo |
| `format`          | `console`, `csv`, `html`           | listremo |
| `color`           | `auto`, `always`, `never`          | listremo |
| `full-hash`       | `true`, `false`                    | listremo |
| `busy-timeout`    | milliseconds                       | both     |

- Command line options override the profile, and the profile overrides
  environment variables.
- `null` leaves an option unset. Unknown keys are errors.
- `~` is expanded in paths. Relative paths start at the profile's directory.
- `listremo` uses the thumbnail keys only for HTML output with `-o`/`--output`
  and ignores them otherwise.
- `thumbs-data-dir` is ignored when `--thumbs-db` on the command line replaces
  the profile's `thumbs-db`.
- `thumb-size` and `thumb-format` only select thumbnails for HTML reports. They
  do not change what `listremo-thumb generate` creates.

### Commands

- `listremo root add <name> <path>`: Register a new storage root.
- `listremo root remove <name>`: Remove a root and its entries.
- `listremo root set-path <name> <path>`: Update the mount path of a root.
- `listremo root list [pattern]`: List registered storage roots matching an
  optional SQLite `LIKE` pattern, along with summary stats.
- `listremo ignore <root-name-pattern> [ignore-list-file]`: Display current
  ignore glob patterns for matching roots, or add unique glob patterns from a
  newline-separated file to all matching roots and display the added patterns.
- `listremo ignore-delete <root-name-pattern>`: Clear ignore glob lists for all
  matching roots and display the removed patterns.
- `listremo sync <name|pattern> [opts]`: Synchronize a single storage root
  (errors if a pattern matches multiple roots; use `--all` for multiple).
- `listremo sync --all [pattern] [opts]`: Synchronize all matching storage
  roots.
  - `--dry-run`: Preview paths to sync without modifying the database.
  - `--no-backup`: Skip saving a database backup before syncing.
  - `--force`: Sync when the root directory is empty but the catalog is not.
  - `--force-hash`: Recompute SHA-256 hashes for all files.
  - `--no-progress`: Disable in-place progress display.
  - `--break-lock`: Break an active sync lock if present.
  - `-j, --jobs <N>`: Parallel sync jobs for `--all` (default: `1`).
  - `--progress-interval <ms>`: Progress refresh interval (default: `1000`).
- `listremo list [<target>...] [--hash <pattern>] [--glob]`
  `[--type all|file|dir] [--sort path|size|mtime]`:
  List cataloged entries (alias: `files`). Target format is `<root>`,
  `<root>:/<subpath>`, or `:/<subpath>` (multiple targets are listed in order).
  Wildcards use `%` (`LIKE`) or `*`, `?`, `[...]` with `--glob`. Target is
  optional when `--hash` is specified. Defaults: `--type all`, `--sort path`.
- `listremo duplicates [<target>...] [opts]` (options: `--glob`,
  `--type all|file|dir`, `--skip-empty`; default `--type file`):
  Find duplicate files or directories across all roots or across the specified
  `<target>` patterns (`LIKE` or `GLOB`).
- `listremo unique [<target>...] [opts]` (options: `--glob`,
  `--type all|file|dir`, `--skip-empty`; default `--type file`):
  Find unique files or directories across all roots or across the specified
  `<target>` patterns (`LIKE` or `GLOB`).
- `listremo import <db_file> [<root_pattern>...] [--no-backup] [--no-update]`:
  Import new storage roots and update existing roots (when the imported root
  has a more recent synchronization date) from another database of the same
  schema version.
- `listremo migrate [--no-backup]`:
  Migrate database schema to the current application version (prompts to save a
  backup file unless `--no-backup` is specified).
- `listremo help`: Display the help message and exit.

## Thumbnailer CLI (`listremo-thumb`)

`listremo-thumb` is a standalone companion binary for generating, inspecting,
exporting, and cleaning up thumbnails for media cataloged by `listremo`. It
opens the main catalog database read-only and stores thumbnails in a separate
`thumbs.db` keyed by `(sha256, max_size, format)`.

### Runtime Requirements and Formats

- Requires `ffmpeg` in `PATH` to decode and encode thumbnails.
- Uses `ffprobe` to probe video duration for representative frame selection
  (falls back to frame 0 with a warning if `ffprobe` is missing).
- Supported image inputs: `.jpg`, `.jpeg`, `.jpe`, `.png`, `.webp`, `.jxl`.
- Supported video inputs (including animated GIF): `.mp4`, `.m4v`, `.mov`,
  `.webm`, `.mkv`, `.avi`, `.mpg`, `.mpeg`, `.wmv`, `.flv`, `.ts`, `.m2ts`,
  `.mts`, `.3gp`, `.ogv`, `.vob`, `.gif`.
- Output formats: `webp` (default), `jpeg`, `png`, `jxl`.
- External files (in `dir` or `mixed` storage) are stored under
  `<data-dir>/<size>/<format>/ab/cd/<sha256>.<ext>`.

### Global Options

- `-p, --profile <name|path>`: Load options from a JSON profile (see
  [Profiles](#profiles)).
- `--db <path>`: Path to `listremo` catalog DB, opened read-only (default:
  `LISTREMO_DB` or `$XDG_DATA_HOME/listremo/listremo.db`).
- `--thumbs-db <path>`: Path to thumbnails SQLite DB (default:
  `LISTREMO_THUMBS_DB` or `thumbs.db` in the data directory).
- `--data-dir <path>`: Directory for external thumbnails (default:
  `LISTREMO_THUMBS_DIR` or sibling `thumbs_data/`).
- `--busy-timeout <ms>`: SQLite busy timeout in milliseconds (default: `60000`).
- `-h, --help`: Display the help message and exit.

### Commands

- `listremo-thumb generate [<target>...] [opts]`: Generate missing thumbnails
  incrementally for mounted files matching `<target>` (same target syntax as
  `listremo list`) or `--all`.
  - `--all`: Process all cataloged roots.
  - `--glob`: Interpret target patterns as SQLite `GLOB` patterns.
  - `--sizes <list>`: Comma-separated pixel sizes (1-16384) or presets
    (`tiny`=64, `normal`=128, `large`=256, `xlarge`=512, `xxlarge`=1024;
    default: `256`).
  - `--format <fmt>`: Output format: `webp` (default), `jpeg`, `png`, `jxl`.
  - `--quality <1-100>`: Encoding quality (default: `80`).
  - `--storage <mode>`: `db`, `dir`, or `mixed` (default: `mixed`).
  - `--inline-threshold <bytes>`: Maximum bytes stored inline in `mixed` mode
    (default: `102400`).
  - `--backend <name>`: Encoder backend: `auto` (default), `ffmpeg`.
  - `--media <type>`: Media filter: `all` (default), `image`, `video`.
  - `-j, --jobs <N>`: Parallel worker threads (default: `1`, `0` = all CPUs).
  - `--force`: Regenerate thumbnails that already exist.
  - `--dry-run`: Print planned files and counts without writing.
  - `--no-progress`: Disable progress output.
- `listremo-thumb delete [opts]`: Delete thumbnails by size, format, or storage
  location without requiring `listremo.db`. Removes external files and emptied
  parent shard directories for `dir` entries.
  - `--size, --sizes <list>`: Comma-separated sizes or presets (repeatable).
  - `--format, --formats <list>`: Comma-separated formats (repeatable).
  - `--storage <kind>`: `all` (default), `db`, or `dir`.
  - `--all`: Required if neither `--sizes` nor `--formats` is set.
  - `--dry-run`: Report matching thumbnails without deleting.
  - `--vacuum`: Run `VACUUM` on `thumbs.db` after deletion.
  - `--no-backup`: Skip backup prompt before deleting.
- `listremo-thumb prune [opts]`: Remove thumbnails whose SHA-256 is no longer
  referenced anywhere in `listremo.db` (preserving thumbnails for offline
  roots), plus orphan files and empty directories in `--data-dir`.
  - `--dry-run`: Report removals without deleting.
  - `--orphans-only`: Only delete orphan files in `--data-dir`.
  - `--vacuum`: Run `VACUUM` on `thumbs.db` after pruning.
  - `--no-backup`: Skip backup prompt before pruning.
- `listremo-thumb status [--paths]`: Show thumbnail database statistics and
  media coverage. Pass `--paths` to also list cataloged file paths
  (`root:/rel/path`) that have at least one thumbnail (requires `listremo.db`).
- `listremo-thumb export <sha256> [opts]`: Export a single thumbnail or print
  its external file path.
  - `--size <N>`: Thumbnail size or preset (default: `256`).
  - `--format <fmt>`: Format: `webp` (default), `jpeg`, `png`, `jxl`.
  - `-o, --output <path>`: Write thumbnail bytes to a file.
  - `--print-path`: Print external file path (`dir` storage only).
- `listremo-thumb migrate [--no-backup]`: Upgrade `thumbs.db` schema to latest.
- `listremo-thumb help`: Display the help message and exit.

## Example Use Case

Here is a step-by-step walkthrough showing how to register a storage root,
synchronize its contents, inspect cataloged subtrees, find duplicate files and
directory trees, and generate an HTML report with thumbnail previews.

### 1. Adding a Directory to Roots

Register a storage directory under a descriptive root name:

```bash
listremo root add backup1 ./disks/backup1
```

You can view all registered roots and their current sync status:

```bash
listremo root list
```

### 2. Synchronizing the Root

**Is synchronization required at once after adding a new root?**

Yes. Registering a root (`root add`) only records its name and path mapping in
the SQLite database. It does not scan the filesystem, index files, or calculate
hashes. Until you synchronize, the root contains zero cataloged entries, and
queries on it will return empty results.

Run `sync` to scan the filesystem and populate the catalog:

```bash
# Synchronize the newly added root
listremo sync backup1

# Or synchronize all registered roots at once
listremo sync --all
```

During synchronization, `listremo` scans files recursively, computes streaming
SHA-256 hashes for files, computes Merkle hashes for directories, and saves the
metadata to the catalog. Subsequent syncs run incrementally, reusing hashes for
unchanged files based on size and modification timestamps.

To exclude specific files or directories (such as backup files `*~` or build
folders) from being scanned and cataloged on a root:

```bash
# Create a file with one glob pattern per line (relative to root path)
printf "*~\nbuild/\n" > .listremo-ignore

# Apply the ignore patterns to root backup1 (or use % wildcard for multiple)
listremo ignore backup1 .listremo-ignore

# View active ignore patterns for backup1
listremo ignore backup1

# Clear ignore patterns for backup1
listremo ignore-delete backup1
```

When `sync` runs on a root with ignore patterns, matching directories and files
are skipped and listed in the sync completion output.

### 3. Listing Entries and Subtrees

Once synchronized, browse cataloged contents without needing the original drive
mounted or accessible:

```bash
# List all files and directories in the root
listremo list backup1

# List contents scoped to a specific subtree
listremo list backup1:/photos/2023

# Filter entries by type (files only or directories only) and sort by size
listremo list backup1:/photos --type file --sort size
```

### 4. Detecting Duplicate Files and Subtrees

Find duplicates across all roots or scoped to a specific root or subtree:

```bash
# Find duplicate files across all registered roots
listremo duplicates

# Find duplicate files within a specific subtree, ignoring empty files
listremo duplicates backup1:/photos --skip-empty

# Find identical directory subtrees across all roots
listremo duplicates --type dir

# Find identical directory subtrees within a specific root
listremo duplicates backup1 --type dir
```

Because `listremo` computes deterministic Merkle hashes for directories,
`--type dir` identifies identical folder hierarchies whose contents and names
match, making it easy to spot redundant backup folders and subtrees.

### 5. Generating Thumbnails and an HTML Report

While the storage drive is mounted, generate thumbnails into `thumbs.db` (stored
in `~/.local/share/listremo/thumbs.db` by default):

```bash
# Preview which files need thumbnails
listremo-thumb generate backup1:/photos --sizes 256 --dry-run

# Generate 256px WebP thumbnails using all CPU cores
listremo-thumb generate backup1:/photos --sizes 256 -j 0

# Or generate two sizes across all mounted roots (images and videos)
listremo-thumb generate --all --sizes normal,large -j 0

# Check thumbnail storage statistics and coverage
listremo-thumb status
```

Once thumbnails are generated, you can build HTML reports even when the original
drive is offline. Pass `--html`, `-o`/`--output`, and `--thumbs-db` (works with
`list`, `duplicates`, and `unique`):

```bash
# Generate a browsable HTML report for backup1:/photos
listremo --html -o photos.html \
  --thumbs-db ~/.local/share/listremo/thumbs.db \
  list backup1:/photos

# Generate a duplicate-files HTML report pinning size and format
listremo --html -o dupes.html \
  --thumbs-db ~/.local/share/listremo/thumbs.db \
  --thumb-size large --thumb-format webp \
  duplicates --skip-empty
```

For `photos.html`, `listremo` writes the HTML file alongside a `photos_img/`
directory containing deduplicated `<sha256>.<ext>` images (from inline BLOBs or
`thumbs_data/`). Keep `photos.html` and `photos_img/` together when moving the
report or opening it in a browser.

If you later remove old roots or no longer need a thumbnail variant, clean up
with `prune` or `delete`:

```bash
# Preview and remove thumbnails no longer referenced in listremo.db
listremo-thumb prune --dry-run
listremo-thumb prune --vacuum

# Delete only 128px thumbnails while keeping other sizes
listremo-thumb delete --sizes normal --dry-run
listremo-thumb delete --sizes normal
```

## Building from Source

### Prerequisites

Building `listremo` requires:

- D compiler: LDC (LLVM D Compiler) version 1.42.0 (current version).
- D package manager: DUB (bundled with official LDC releases).
- C linker: `gcc` or `clang` (invoked by `ldc2` as the system linker driver).
- SQLite 3 development library and headers: `libsqlite3-dev`.
- Optional (runtime for `listremo-thumb`): `ffmpeg` (includes `ffprobe` on
  Debian/Ubuntu).

Note: `curl`, `tar`, and `xz-utils` are helper tools for downloading and
unpacking the pre-built LDC release archive. `make` is not used by `dub`,
though Debian's `build-essential` package includes it alongside `gcc`.

### Where to Download Fresh LDC2

Official binary releases of LDC for Linux are available at:

- GitHub Releases: https://github.com/ldc-developers/ldc/releases
- Official D Downloads: https://dlang.org/download.html

The current version of LDC used by this project is `1.42.0`.

### Debian / Ubuntu Build Instructions

1. Install required system packages:

   ```bash
   sudo apt update
   sudo apt install -y build-essential libsqlite3-dev curl tar xz-utils
   ```

2. Download and unpack LDC 1.42.0:

   ```bash
   LDC_URL="https://github.com/ldc-developers/ldc/releases/download"
   LDC_PKG="v1.42.0/ldc2-1.42.0-linux-x86_64.tar.xz"
   curl -LO "$LDC_URL/$LDC_PKG"
   tar -xf ldc2-1.42.0-linux-x86_64.tar.xz
   export PATH="$PWD/ldc2-1.42.0-linux-x86_64/bin:$PATH"
   ```

   Verify compiler and package manager availability:

   ```bash
   ldc2 --version
   dub --version
   ```

3. Compile `listremo` and `listremo-thumb`:

   From the project root directory, run:

   ```bash
   # Build listremo
   dub build -b release --compiler=ldc2

   # Build listremo-thumb
   dub build -c thumb -b release --compiler=ldc2
   ```

   This produces the executables `./listremo` and `./listremo-thumb`.

4. Run tests (optional):

   ```bash
   dub test --compiler=ldc2
   ```

## License

This project is licensed under the GNU General Public License v3.0 or later.
See the [LICENSE](LICENSE) file for full license terms.
