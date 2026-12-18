module orglistremo.output.html;

import orglistremo.internal.assets : reportCss, reportJs;
import orglistremo.model :
  countEntries, DuplicateGroup, DuplicateStats, Entry, EntryStats, RootSummary,
  summarizeDuplicates;
import orglistremo.output.options : OutputOptions;
import orglistremo.output.thumbs : ExportedThumb, HtmlThumbExporter;
import orglistremo.output.units :
  formatEntryType, formatFreeSpace, formatHash, formatLastSync,
  formatSizeHuman, formatSizeHumanBuf, formatUnixTimeBuf;
import std.format : format;
import std.stdio : File, stdout;

package(orglistremo):

void printHtmlRoots(
  in RootSummary[] summaries,
  in OutputOptions options,
  File outStream = stdout
) {
  writeHtmlDocHeader(outStream, "listremo - Roots");
  writePageHeader(
    outStream,
    PageHeader("Storage Roots", format("%d root(s)", summaries.length), false)
  );

  if (summaries.length == 0) {
    outStream.writeln(`  <p class="empty">No storage roots registered.</p>`);
  } else {
    renderRootsTable(summaries, outStream);
  }

  writeHtmlDocFooter(outStream);
}

/// `thumbExporter` may be null to render without thumbnails.
void printHtmlEntries(
  in Entry[] entries,
  in OutputOptions options,
  File outStream = stdout,
  HtmlThumbExporter thumbExporter = null
) {
  writeHtmlDocHeader(outStream, "listremo - Entries");

  const EntryStats stats = countEntries(entries);
  const string badgeText = format(
    "%d files, %d dirs (%s)",
    stats.fileCount,
    stats.dirCount,
    formatSizeHuman(stats.totalSize)
  );
  writePageHeader(
    outStream,
    PageHeader("Catalog Entries", badgeText, true)
  );

  if (entries.length == 0) {
    outStream.writeln(`  <p class="empty">No entries found.</p>`);
  } else {
    renderEntryTrees(entries, HtmlWriter(outStream, options, thumbExporter));
  }

  writeHtmlDocFooter(outStream);
}

/// `thumbExporter` may be null to render without thumbnails.
void printHtmlDuplicates(
  in DuplicateGroup[] groups,
  in OutputOptions options,
  File outStream = stdout,
  HtmlThumbExporter thumbExporter = null
) {
  writeHtmlDocHeader(outStream, "listremo - Duplicates");

  const DuplicateStats stats = summarizeDuplicates(groups);
  const string badgeText = format(
    "%d groups, %d duplicate copies (%s)",
    stats.groupCount,
    stats.duplicateCopies,
    formatSizeHuman(stats.duplicateBytes)
  );
  writePageHeader(
    outStream,
    PageHeader("Duplicate Entries", badgeText, true)
  );

  if (groups.length == 0) {
    outStream.writeln(`  <p class="empty">No duplicate entries found.</p>`);
  } else {
    HtmlWriter writer = HtmlWriter(outStream, options, thumbExporter);
    foreach (idx, ref const g; groups) {
      renderDuplicateGroup(g, idx + 1, writer);
    }
  }

  writeHtmlDocFooter(outStream);
}

/// `thumbExporter` may be null to render without thumbnails.
void printHtmlUnique(
  in Entry[] entries,
  in OutputOptions options,
  File outStream = stdout,
  HtmlThumbExporter thumbExporter = null
) {
  writeHtmlDocHeader(outStream, "listremo - Unique Entries");

  const EntryStats stats = countEntries(entries);
  const string badgeText = format(
    "%d unique (%d files, %d dirs, %s)",
    entries.length,
    stats.fileCount,
    stats.dirCount,
    formatSizeHuman(stats.totalSize)
  );
  writePageHeader(
    outStream,
    PageHeader("Unique Entries", badgeText, true)
  );

  if (entries.length == 0) {
    outStream.writeln(`  <p class="empty">No unique entries found.</p>`);
  } else {
    renderEntryTrees(entries, HtmlWriter(outStream, options, thumbExporter));
  }

  writeHtmlDocFooter(outStream);
}

string escapeHtml(string s) {
  bool needsEscape = false;
  foreach (const char c; s) {
    if (c == '&' || c == '<' || c == '>' || c == '"' || c == '\'') {
      needsEscape = true;
      break;
    }
  }
  if (!needsEscape) {
    return s;
  }

  import std.array : Appender, appender;

  Appender!string app = appender!string();
  app.reserve(s.length + 16);
  foreach (const char c; s) {
    switch (c) {
      case '&':
        app.put("&amp;");
        break;
      case '<':
        app.put("&lt;");
        break;
      case '>':
        app.put("&gt;");
        break;
      case '"':
        app.put("&quot;");
        break;
      case '\'':
        app.put("&#39;");
        break;
      default:
        app.put(c);
        break;
    }
  }
  return app.data;
}

private:

struct HtmlWriter {
  File outStream;
  OutputOptions options;
  /// Nullable when rendering without thumbnail support.
  HtmlThumbExporter thumbExporter;
}

struct HtmlNodeMeta {
  ulong size;
  long mtime;
  string sha256;
  bool hasMeta;
}

struct HtmlFileLeaf {
  string name;
  HtmlNodeMeta meta;
}

final class HtmlDirNode {
  this(string name) {
    this.name = name;
  }

  void setMeta(in Entry e) {
    meta = HtmlNodeMeta(e.size, e.mtime, e.sha256, true);
  }

  HtmlDirNode getOrCreateDir(string dirName) {
    if (const idx = dirName in dirIndexByName) {
      return dirs[*idx];
    }
    HtmlDirNode newNode = new HtmlDirNode(dirName);
    const size_t newIdx = dirs.length;
    dirs ~= newNode;
    dirIndexByName[dirName] = newIdx;
    return newNode;
  }

  void addFile(in HtmlFileLeaf fileLeaf) {
    files ~= fileLeaf;
  }

  void sortChildren() {
    import std.algorithm.sorting : sort;

    dirs.sort!((a, b) => a.name < b.name);
    files.sort!(
      (ref const HtmlFileLeaf a, ref const HtmlFileLeaf b) => a.name < b.name
    );
    foreach (d; dirs) {
      d.sortChildren();
    }
  }

  string name;
  HtmlNodeMeta meta;
  HtmlDirNode[] dirs;
  HtmlFileLeaf[] files;

private:
  size_t[string] dirIndexByName;
}

struct HtmlTreeRoot {
  string rootName;
  HtmlDirNode rootNode;
}

struct PageHeader {
  string title;
  string badgeText;
  bool withTreeControls;
}

void writePageHeader(File outStream, in PageHeader header) {
  outStream.writeln(`  <div class="header">`);
  outStream.writefln(
    `    <h1 class="title">%s</h1>`, escapeHtml(header.title)
  );
  if (header.withTreeControls) {
    outStream.writeln(`    <div class="toolbar">`);
    outStream.writefln(
      `      <span class="badge">%s</span>`, escapeHtml(header.badgeText)
    );
    outStream.writeln(
      `      <button type="button" class="btn" ` ~
      `onclick="toggleAll(true)">Expand All</button>`
    );
    outStream.writeln(
      `      <button type="button" class="btn" ` ~
      `onclick="toggleAll(false)">Collapse All</button>`
    );
    outStream.writeln(`    </div>`);
  } else {
    outStream.writefln(
      `    <span class="badge">%s</span>`, escapeHtml(header.badgeText)
    );
  }
  outStream.writeln(`  </div>`);
}

void renderRootsTable(in RootSummary[] summaries, File outStream) {
  outStream.writeln(`  <table class="roots-table">`);
  outStream.writeln(`    <thead><tr>`);
  outStream.writeln(`      <th>NAME</th>`);
  outStream.writeln(`      <th>PATH</th>`);
  outStream.writeln(`      <th>LAST SYNC</th>`);
  outStream.writeln(`      <th style="text-align:right">FILES</th>`);
  outStream.writeln(`      <th style="text-align:right">DIRS</th>`);
  outStream.writeln(`      <th style="text-align:right">TOTAL SIZE</th>`);
  outStream.writeln(`      <th style="text-align:right">FREE SPACE</th>`);
  outStream.writeln(`    </tr></thead>`);
  outStream.writeln(`    <tbody>`);

  foreach (ref const s; summaries) {
    renderRootRow(s, outStream);
  }

  outStream.writeln(`    </tbody>`);
  outStream.writeln(`  </table>`);
}

void renderRootRow(in RootSummary s, File outStream) {
  const string syncStr = formatLastSync(s.root.lastSync, s.root.hasLastSync);
  const string freeStr = formatFreeSpace(
    s.root.freeSpace, s.root.hasFreeSpace
  );
  outStream.writeln(`      <tr>`);
  outStream.writefln(
    `        <td><strong>%s</strong></td>`, escapeHtml(s.root.name)
  );
  outStream.writefln(
    `        <td><code>%s</code></td>`, escapeHtml(s.root.path)
  );
  outStream.writefln(`        <td>%s</td>`, escapeHtml(syncStr));
  outStream.writefln(
    `        <td style="text-align:right">%d</td>`, s.fileCount
  );
  outStream.writefln(
    `        <td style="text-align:right">%d</td>`, s.dirCount
  );
  outStream.writefln(
    `        <td style="text-align:right">%s</td>`,
    escapeHtml(formatSizeHuman(s.totalSize))
  );
  outStream.writefln(
    `        <td style="text-align:right">%s</td>`, escapeHtml(freeStr)
  );
  outStream.writeln(`      </tr>`);
}

void renderDuplicateGroup(
  in DuplicateGroup g,
  size_t groupNum,
  HtmlWriter writer
) {
  const string typeStr = formatEntryType(g.isDir);
  const string hStr = formatHash(g.sha256, writer.options.fullHash);
  const string sizeStr = formatSizeHuman(g.size);
  File outStream = writer.outStream;

  outStream.writeln(`  <details class="tree-dir dup-group" open>`);
  outStream.writeln(`    <summary class="dir-summary">`);
  outStream.writeln(`      <span class="chevron">&#9654;</span>`);
  ExportedThumb thumb;
  if (!g.isDir && writer.thumbExporter !is null &&
      writer.thumbExporter.tryExport(g.sha256, thumb)) {
    renderThumbnail(thumb, format("Group %d", groupNum), outStream);
  }
  outStream.writefln(
    `      <span class="name">[%s] Group %d: ` ~
    `<span class="hash-text" title="%s">%s</span></span>`,
    typeStr, groupNum, escapeHtml(g.sha256), escapeHtml(hStr)
  );
  outStream.writeln(`      <span class="meta">`);
  outStream.writefln(
    `        <span class="meta-size">%s</span>`, escapeHtml(sizeStr)
  );
  outStream.writefln(
    `        <span class="meta-copies">%d copies</span>`, g.entries.length
  );
  outStream.writeln(`      </span>`);
  outStream.writeln(`    </summary>`);
  outStream.writeln(`    <div class="dup-content">`);
  renderEntryTrees(g.entries, writer);
  outStream.writeln(`    </div>`);
  outStream.writeln(`  </details>`);
}

void renderEntryTrees(in Entry[] entries, HtmlWriter writer) {
  HtmlTreeRoot[] trees = buildHtmlTree(entries);
  foreach (ref const tree; trees) {
    renderTreeRoot(tree, writer);
  }
}

HtmlTreeRoot[] buildHtmlTree(in Entry[] entries) {
  HtmlDirNode[string] rootMap;
  string[] rootOrder;

  foreach (ref const e; entries) {
    const string rName = e.rootName.length > 0 ? e.rootName : "/";
    if (rName !in rootMap) {
      rootMap[rName] = new HtmlDirNode(rName);
      rootOrder ~= rName;
    }
    HtmlDirNode rootNode = rootMap[rName];

    if (e.relPath == "." || e.relPath.length == 0) {
      rootNode.setMeta(e);
      continue;
    }

    insertEntry(rootNode, e);
  }

  HtmlTreeRoot[] result;
  result.reserve(rootOrder.length);
  foreach (rName; rootOrder) {
    HtmlDirNode rootNode = rootMap[rName];
    rootNode.sortChildren();
    result ~= HtmlTreeRoot(rName, rootNode);
  }
  return result;
}

void insertEntry(HtmlDirNode rootNode, in Entry e) {
  import std.algorithm.iteration : splitter;

  HtmlDirNode current = rootNode;
  string lastPart;
  foreach (string part; e.relPath.splitter('/')) {
    if (part.length == 0) {
      continue;
    }
    if (lastPart.length > 0) {
      current = current.getOrCreateDir(lastPart);
    }
    lastPart = part;
  }
  if (lastPart.length == 0) {
    return;
  }

  if (e.isDir) {
    HtmlDirNode dirNode = current.getOrCreateDir(lastPart);
    dirNode.setMeta(e);
  } else {
    const HtmlNodeMeta meta = HtmlNodeMeta(e.size, e.mtime, e.sha256, true);
    current.addFile(HtmlFileLeaf(lastPart, meta));
  }
}

void renderTreeRoot(in HtmlTreeRoot tree, HtmlWriter writer) {
  writer.outStream.writeln(`  <div class="root-tree">`);
  const string labelHtml =
    "<strong>" ~ escapeHtml(tree.rootName) ~ ":/</strong>";
  renderDirDetails(tree.rootNode, labelHtml, writer);
  writer.outStream.writeln(`  </div>`);
}

void renderDirectoryNode(in HtmlDirNode node, HtmlWriter writer) {
  writer.outStream.writeln(`        <li class="tree-node">`);
  renderDirDetails(node, escapeHtml(node.name), writer);
  writer.outStream.writeln(`        </li>`);
}

void renderDirDetails(
  in HtmlDirNode node,
  string labelHtml,
  HtmlWriter writer
) {
  File outStream = writer.outStream;
  outStream.writeln(`    <details class="tree-dir" open>`);
  outStream.writeln(`      <summary class="dir-summary">`);
  outStream.writeln(`        <span class="chevron">&#9654;</span>`);
  outStream.writeln(`        <span class="icon">&#128193;</span>`);
  outStream.writefln(`        <span class="name">%s</span>`, labelHtml);
  renderNodeMeta(node.meta, writer.options, outStream);
  outStream.writeln(`      </summary>`);
  outStream.writeln(`      <ul class="tree-children">`);

  foreach (d; node.dirs) {
    renderDirectoryNode(d, writer);
  }
  foreach (ref const f; node.files) {
    renderFileLeaf(f, writer);
  }

  outStream.writeln(`      </ul>`);
  outStream.writeln(`    </details>`);
}

void renderFileLeaf(in HtmlFileLeaf leaf, HtmlWriter writer) {
  File outStream = writer.outStream;
  outStream.writeln(`        <li class="tree-leaf">`);
  outStream.writeln(`          <div class="tree-file">`);
  outStream.writeln(`            <span class="spacer"></span>`);
  ExportedThumb thumb;
  if (leaf.meta.hasMeta && writer.thumbExporter !is null &&
      writer.thumbExporter.tryExport(leaf.meta.sha256, thumb)) {
    renderThumbnail(thumb, leaf.name, outStream);
  } else {
    outStream.writeln(`            <span class="icon">&#128196;</span>`);
  }
  outStream.writefln(
    `            <span class="name">%s</span>`,
    escapeHtml(leaf.name)
  );

  renderNodeMeta(leaf.meta, writer.options, outStream);

  outStream.writeln(`          </div>`);
  outStream.writeln(`        </li>`);
}

void renderThumbnail(
  in ExportedThumb thumb,
  string altText,
  File outStream
) {
  const string escHref = escapeHtml(thumb.href);
  const string escAlt = escapeHtml(altText);
  if (thumb.width > 0 && thumb.height > 0) {
    outStream.writefln(
      `            <a class="thumb-link" href="%s" target="_blank" ` ~
      `rel="noopener"><img class="thumb-img" src="%s" alt="%s" ` ~
      `loading="lazy" width="%d" height="%d"></a>`,
      escHref, escHref, escAlt, thumb.width, thumb.height
    );
  } else {
    outStream.writefln(
      `            <a class="thumb-link" href="%s" target="_blank" ` ~
      `rel="noopener"><img class="thumb-img" src="%s" alt="%s" ` ~
      `loading="lazy"></a>`,
      escHref, escHref, escAlt
    );
  }
}

void renderNodeMeta(
  in HtmlNodeMeta meta,
  in OutputOptions options,
  File outStream
) {
  outStream.writeln(`            <span class="meta">`);
  if (meta.hasMeta) {
    char[32] sizeBuf = void;
    char[32] mtimeBuf = void;
    const char[] sizeStr = formatSizeHumanBuf(meta.size, sizeBuf);
    const char[] mtimeStr = formatUnixTimeBuf(meta.mtime, mtimeBuf);
    const string hStr = formatHash(meta.sha256, options.fullHash);
    outStream.writefln(
      `              <span class="meta-size">%s</span>`, sizeStr
    );
    outStream.writefln(
      `              <span class="meta-mtime">%s</span>`, mtimeStr
    );
    outStream.writefln(
      `              <span class="meta-hash" title="%s">%s</span>`,
      escapeHtml(meta.sha256), escapeHtml(hStr)
    );
  } else {
    outStream.writeln(`              <span class="meta-size">-</span>`);
    outStream.writeln(`              <span class="meta-mtime">-</span>`);
    outStream.writeln(`              <span class="meta-hash">-</span>`);
  }
  outStream.writeln(`            </span>`);
}

void writeHtmlDocHeader(File outStream, string pageTitle) {
  outStream.writeln(`<!DOCTYPE html>`);
  outStream.writeln(`<html lang="en">`);
  outStream.writeln(`<head>`);
  outStream.writeln(`  <meta charset="utf-8">`);
  outStream.writeln(
    `  <meta name="viewport" content="width=device-width, initial-scale=1">`
  );
  outStream.writefln(`  <title>%s</title>`, escapeHtml(pageTitle));
  outStream.writeln(`  <style>`);
  writeHtmlStyles(outStream);
  outStream.writeln(`  </style>`);
  outStream.writeln(`</head>`);
  outStream.writeln(`<body>`);
  outStream.writeln(`  <div class="container">`);
}

void writeHtmlDocFooter(File outStream) {
  outStream.writeln(`  </div>`);
  outStream.writeln(`  <script>`);
  writeHtmlScript(outStream);
  outStream.writeln(`  </script>`);
  outStream.writeln(`</body>`);
  outStream.writeln(`</html>`);
}

void writeHtmlStyles(File outStream) {
  outStream.write(reportCss);
}

void writeHtmlScript(File outStream) {
  outStream.write(reportJs);
}

unittest {
  // Test escapeHtml
  assert(escapeHtml("hello") == "hello");
  assert(escapeHtml("<b>\"one\" & 'two'</b>") ==
    "&lt;b&gt;&quot;one&quot; &amp; &#39;two&#39;&lt;/b&gt;");

  // Test buildHtmlTree (including leading/trailing slashes)
  Entry[] entries = [
    Entry(1, 1, "r1", ".", null, "r1", true, 1000, 100, "dir_hash"),
    Entry(2, 1, "r1", "/docs/", ".", "docs", true, 600, 100, "docs_hash"),
    Entry(
      3, 1, "r1", "docs/a.txt", "docs", "a.txt", false, 300, 100, "a_hash"
    ),
    Entry(
      4, 1, "r1", "docs/b.txt", "docs", "b.txt", false, 300, 100, "b_hash"
    ),
    Entry(
      5, 1, "r1", "root_file.txt", ".", "root_file.txt", false, 400, 100, "rf"
    )
  ];

  HtmlTreeRoot[] trees = buildHtmlTree(entries);
  assert(trees.length == 1);
  assert(trees[0].rootName == "r1");
  assert(trees[0].rootNode.dirs.length == 1);
  assert(trees[0].rootNode.dirs[0].name == "docs");
  assert(trees[0].rootNode.dirs[0].files.length == 2);
  assert(trees[0].rootNode.dirs[0].files[0].name == "a.txt");
  assert(trees[0].rootNode.dirs[0].files[1].name == "b.txt");
  assert(trees[0].rootNode.files.length == 1);
  assert(trees[0].rootNode.files[0].name == "root_file.txt");

  // Test rendering functions with captureOutput
  import orglistremo.internal.testutil : captureOutput;
  import orglistremo.model : Root;
  import std.string : indexOf;

  OutputOptions opts;
  opts.fullHash = false;

  const entriesContent = captureOutput((File f) {
    printHtmlEntries(entries, opts, f);
  });
  assert(entriesContent.indexOf("<!DOCTYPE html>") != -1);
  assert(entriesContent.indexOf("class=\"tree-dir\"") != -1);
  assert(entriesContent.indexOf("class=\"tree-file\"") != -1);
  assert(entriesContent.indexOf("a.txt") != -1);
  assert(entriesContent.indexOf("docs") != -1);

  // Test printHtmlRoots
  Root r;
  r.name = "backup";
  r.path = "/mnt/backup";
  r.hasLastSync = true;
  r.lastSync = 1700000000;
  r.hasFreeSpace = true;
  r.freeSpace = 1024 * 1024 * 500;
  RootSummary[] roots = [RootSummary(r, 10, 2, 1024 * 1024 * 50)];

  const rootsContent = captureOutput((File f) {
    printHtmlRoots(roots, opts, f);
  });
  assert(rootsContent.indexOf("roots-table") != -1);
  assert(rootsContent.indexOf("backup") != -1);

  // Test printHtmlDuplicates
  DuplicateGroup dg;
  dg.sha256 = "dup_hash_123456789";
  dg.size = 300;
  dg.isDir = false;
  dg.entries = [entries[2], entries[3]];
  DuplicateGroup[] dups = [dg];

  const dupsContent = captureOutput((File f) {
    printHtmlDuplicates(dups, opts, f);
  });
  assert(dupsContent.indexOf("dup-group") != -1);
  assert(dupsContent.indexOf("dup_hash_123456789") != -1);

  // Test printHtmlUnique
  const uniqContent = captureOutput((File f) {
    printHtmlUnique(entries[2 .. 4], opts, f);
  });
  assert(uniqContent.indexOf("Unique Entries") != -1);

  // Fast path (no special chars)
  assert(escapeHtml("plain_name.txt") == "plain_name.txt");

  // ASCII special characters
  assert(escapeHtml("<b>\"one\" & 'two'</b>") ==
    "&lt;b&gt;&quot;one&quot; &amp; &#39;two&#39;&lt;/b&gt;");

  // Multibyte UTF-8 characters preserved intact
  assert(escapeHtml("<тест> & '日本語'") ==
    "&lt;тест&gt; &amp; &#39;日本語&#39;");

  // Invalid non-UTF-8 bytes do not throw UnicodeException
  const string invalidBytes = cast(string) [
    cast(char) 0xFF, '<', cast(char) 0xFE, '&', cast(char) 0x80
  ];
  const string escapedInvalid = escapeHtml(invalidBytes);
  assert(escapedInvalid == cast(string) [cast(char) 0xFF] ~ "&lt;" ~
    cast(string) [cast(char) 0xFE] ~ "&amp;" ~ cast(string) [cast(char) 0x80]);

  // Test thumbnail rendering in entries and duplicates
  import d2sqlite3 : Database;
  import orglistremo.internal.testutil : TempDir;
  import orglistremo.output.options : OutputThumbOptions;
  import orglistremo.thumb.db.connection : openThumbsDatabaseChecked;
  import orglistremo.thumb.db.repo : ThumbRepository;
  import orglistremo.thumb.model : StorageKind, ThumbFormat, ThumbRecord;

  TempDir tmp = TempDir("html_thumbs");
  const string tdbPath = tmp.subPath("thumbs.db");
  const string htmlPath = tmp.subPath("report.html");
  Database tdb = openThumbsDatabaseChecked(tdbPath).db;
  ThumbRecord rec;
  rec.sha256 = "a_hash";
  rec.maxSize = 256;
  rec.format = ThumbFormat.webp;
  rec.width = 120;
  rec.height = 80;
  rec.byteSize = 2;
  rec.quality = 80;
  rec.storageKind = StorageKind.db;
  rec.data = [1, 2];
  rec.createdAt = 1;

  ThumbRecord recZeroDim = rec;
  recZeroDim.sha256 = "rf";
  recZeroDim.format = ThumbFormat.jxl;
  recZeroDim.width = 0;
  recZeroDim.height = 0;
  ThumbRepository(tdb).upsertBatch([rec, recZeroDim]);
  tdb.close();

  OutputThumbOptions tOpts;
  tOpts.thumbsDbPath = tdbPath;
  HtmlThumbExporter exp;
  string errMsg;
  assert(HtmlThumbExporter.open(tOpts, htmlPath, exp, errMsg));
  scope (exit) {
    exp.close();
  }

  const string withThumbs = captureOutput((File f) {
    printHtmlEntries(entries, opts, f, exp);
  });
  assert(withThumbs.indexOf(`href="report_img/a_hash.webp"`) != -1);
  assert(withThumbs.indexOf(`width="120" height="80"`) != -1);
  assert(withThumbs.indexOf(`src="report_img/rf.jxl"`) != -1);
  assert(withThumbs.indexOf(`width="0"`) == -1);
  // b.txt has no thumbnail -> keeps document icon
  assert(withThumbs.indexOf("&#128196;") != -1);

  DuplicateGroup dgThumb;
  dgThumb.sha256 = "a_hash";
  dgThumb.size = 300;
  dgThumb.isDir = false;
  dgThumb.entries = [entries[2]];
  const string dupThumbs = captureOutput((File f) {
    printHtmlDuplicates([dgThumb], opts, f, exp);
  });
  assert(dupThumbs.indexOf(`alt="Group 1"`) != -1);
  assert(dupThumbs.indexOf(`alt="a.txt"`) != -1);
  assert(exp.exportedCount() == 2);
}
