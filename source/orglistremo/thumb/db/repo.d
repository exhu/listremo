module orglistremo.thumb.db.repo;

import d2sqlite3 : Database, PeekMode, ResultRange, Row, Statement;
import orglistremo.db.transaction : withTransaction;
import orglistremo.thumb.model :
  defaultThumbSize, parseStorageKind, parseThumbFormat, StorageKind,
  ThumbExisting, ThumbFormat, ThumbKey, ThumbRecord, ThumbStats, ThumbStatsRow;
import std.array : Appender;

struct ThumbQuery {
  string sha256;
  uint maxSize;
  bool hasSize;
  ThumbFormat format;
  bool hasFormat;
}

struct ThumbVariant {
  uint maxSize;
  ThumbFormat format;
}

int thumbFormatRank(ThumbFormat fmt) @safe pure nothrow @nogc {
  final switch (fmt) {
    case ThumbFormat.webp:
      return 0;
    case ThumbFormat.jpeg:
      return 1;
    case ThumbFormat.png:
      return 2;
    case ThumbFormat.jxl:
      return 3;
  }
}

ThumbVariant pickBestThumbVariant(
  in ThumbVariant[] variants,
  uint targetSize = defaultThumbSize
) @safe pure nothrow @nogc {
  assert(variants.length > 0, "variants cannot be empty");
  ThumbVariant best = variants[0];
  foreach (ref const ThumbVariant cand; variants[1 .. $]) {
    if (isBetterVariant(cand, best, targetSize)) {
      best = cand;
    }
  }
  return best;
}

struct ThumbRepository {
  this(ref Database db) {
    this.db = db;
  }

  bool getThumbnail(in ThumbKey key, out ThumbRecord record) {
    Statement stmt = db.prepare(`
      SELECT sha256, max_size, format, width, height, byte_size,
             quality, storage_kind, rel_path, data, created_at
      FROM thumbnails
      WHERE sha256 = ? AND max_size = ? AND format = ?
      LIMIT 1;
    `);
    stmt.bind(1, key.sha256);
    stmt.bind(2, cast(long) key.maxSize);
    stmt.bind(3, cast(string) key.format);
    ResultRange res = stmt.execute();
    if (res.empty) {
      return false;
    }
    Row row = res.front;
    record.sha256 = row.peek!string(0);
    record.maxSize = cast(uint) row.peek!long(1);
    parseThumbFormat(row.peek!(string, PeekMode.slice)(2), record.format);
    record.width = cast(uint) row.peek!long(3);
    record.height = cast(uint) row.peek!long(4);
    record.byteSize = cast(ulong) row.peek!long(5);
    record.quality = cast(uint) row.peek!long(6);
    parseStorageKind(row.peek!(string, PeekMode.slice)(7), record.storageKind);
    if (record.storageKind == StorageKind.dir) {
      record.relPath = row.peek!string(8);
    } else {
      const(ubyte)[] blob = row.peek!(const(ubyte)[], PeekMode.slice)(9);
      record.data = blob.dup;
    }
    record.createdAt = row.peek!long(10);
    return true;
  }

  bool[string] loadMatchingHashes(in ThumbQuery filter) {
    bool[string] hashes;
    string sql = "SELECT DISTINCT sha256 FROM thumbnails WHERE 1 = 1";
    if (filter.hasSize) {
      sql ~= " AND max_size = ?";
    }
    if (filter.hasFormat) {
      sql ~= " AND format = ?";
    }
    sql ~= ";";
    Statement stmt = db.prepare(sql);
    int bindIdx = 1;
    if (filter.hasSize) {
      stmt.bind(bindIdx++, cast(long) filter.maxSize);
    }
    if (filter.hasFormat) {
      stmt.bind(bindIdx++, cast(string) filter.format);
    }
    foreach (Row row; stmt.execute()) {
      hashes[row.peek!string(0)] = true;
    }
    return hashes;
  }

  bool findBestThumbnail(in ThumbQuery query, out ThumbRecord record) {
    if (query.hasSize && query.hasFormat) {
      const ThumbKey key = ThumbKey(query.sha256, query.maxSize, query.format);
      return getThumbnail(key, record);
    }
    const ThumbVariant[] variants = listVariants(query);
    if (variants.length == 0) {
      return false;
    }
    const uint target = query.hasSize ? query.maxSize : defaultThumbSize;
    const ThumbVariant best = pickBestThumbVariant(variants, target);
    const ThumbKey key = ThumbKey(query.sha256, best.maxSize, best.format);
    return getThumbnail(key, record);
  }

  ThumbExisting[ThumbKey] loadAllExisting() {
    ThumbExisting[ThumbKey] result;
    Statement stmt = db.prepare(`
      SELECT sha256, max_size, format, storage_kind, rel_path
      FROM thumbnails;
    `);
    foreach (Row row; stmt.execute()) {
      ThumbExisting ex;
      ex.key.sha256 = row.peek!string(0);
      ex.key.maxSize = cast(uint) row.peek!long(1);
      if (!parseThumbFormat(
            row.peek!(string, PeekMode.slice)(2), ex.key.format
          )) {
        continue;
      }
      if (!parseStorageKind(
            row.peek!(string, PeekMode.slice)(3), ex.storageKind
          )) {
        continue;
      }
      if (ex.storageKind == StorageKind.dir) {
        ex.relPath = row.peek!string(4);
      }
      result[ex.key] = ex;
    }
    return result;
  }

  void upsertBatch(in ThumbRecord[] records) {
    if (records.length == 0) {
      return;
    }
    withTransaction(db, {
      Statement stmt = db.prepare(`
        INSERT INTO thumbnails (
          sha256, max_size, format, width, height, byte_size,
          quality, storage_kind, rel_path, data, created_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(sha256, max_size, format) DO UPDATE SET
          width = excluded.width,
          height = excluded.height,
          byte_size = excluded.byte_size,
          quality = excluded.quality,
          storage_kind = excluded.storage_kind,
          rel_path = excluded.rel_path,
          data = excluded.data,
          created_at = excluded.created_at;
      `);
      foreach (ref const ThumbRecord rec; records) {
        stmt.reset();
        stmt.bind(1, rec.sha256);
        stmt.bind(2, cast(long) rec.maxSize);
        stmt.bind(3, cast(string) rec.format);
        stmt.bind(4, cast(long) rec.width);
        stmt.bind(5, cast(long) rec.height);
        stmt.bind(6, cast(long) rec.byteSize);
        stmt.bind(7, cast(long) rec.quality);
        stmt.bind(8, cast(string) rec.storageKind);
        if (rec.storageKind == StorageKind.dir) {
          stmt.bind(9, rec.relPath);
          stmt.bind(10, null);
        } else {
          stmt.bind(9, null);
          stmt.bind(10, rec.data);
        }
        stmt.bind(11, rec.createdAt);
        stmt.execute();
      }
    });
  }

  void deleteByKeys(in ThumbKey[] keys) {
    if (keys.length == 0) {
      return;
    }
    withTransaction(db, {
      Statement stmt = db.prepare(`
        DELETE FROM thumbnails
        WHERE sha256 = ? AND max_size = ? AND format = ?;
      `);
      foreach (ref const ThumbKey key; keys) {
        stmt.reset();
        stmt.bind(1, key.sha256);
        stmt.bind(2, cast(long) key.maxSize);
        stmt.bind(3, cast(string) key.format);
        stmt.execute();
      }
    });
  }

  bool[string] listAllExternalPaths() {
    bool[string] paths;
    Statement stmt = db.prepare(`
      SELECT rel_path FROM thumbnails WHERE storage_kind = 'dir';
    `);
    foreach (Row row; stmt.execute()) {
      paths[row.peek!string(0)] = true;
    }
    return paths;
  }

  ThumbStats collectStats() {
    ThumbStats stats;
    Appender!(ThumbStatsRow[]) rows;
    Statement stmt = db.prepare(`
      SELECT max_size, format, storage_kind, COUNT(*), SUM(byte_size)
      FROM thumbnails
      GROUP BY max_size, format, storage_kind
      ORDER BY max_size ASC, format ASC, storage_kind ASC;
    `);
    foreach (Row row; stmt.execute()) {
      ThumbStatsRow r;
      r.maxSize = cast(uint) row.peek!long(0);
      if (!parseThumbFormat(row.peek!(string, PeekMode.slice)(1), r.format)) {
        continue;
      }
      if (!parseStorageKind(
            row.peek!(string, PeekMode.slice)(2), r.storageKind
          )) {
        continue;
      }
      r.count = cast(ulong) row.peek!long(3);
      r.totalBytes = cast(ulong) row.peek!long(4);
      rows.put(r);
      stats.totalCount += r.count;
      if (r.storageKind == StorageKind.db) {
        stats.dbCount += r.count;
        stats.dbBytes += r.totalBytes;
      } else {
        stats.dirCount += r.count;
        stats.dirBytes += r.totalBytes;
      }
    }
    stats.rows = rows.data;
    return stats;
  }

  void vacuum() {
    db.execute("VACUUM;");
  }

private:
  ThumbVariant[] listVariants(in ThumbQuery query) {
    Appender!(ThumbVariant[]) buf;
    string sql = "SELECT max_size, format FROM thumbnails WHERE sha256 = ?";
    if (query.hasSize) {
      sql ~= " AND max_size = ?";
    }
    if (query.hasFormat) {
      sql ~= " AND format = ?";
    }
    sql ~= ";";
    Statement stmt = db.prepare(sql);
    int bindIdx = 1;
    stmt.bind(bindIdx++, query.sha256);
    if (query.hasSize) {
      stmt.bind(bindIdx++, cast(long) query.maxSize);
    }
    if (query.hasFormat) {
      stmt.bind(bindIdx++, cast(string) query.format);
    }
    foreach (Row row; stmt.execute()) {
      ThumbVariant v;
      v.maxSize = cast(uint) row.peek!long(0);
      if (parseThumbFormat(row.peek!(string, PeekMode.slice)(1), v.format)) {
        buf.put(v);
      }
    }
    return buf.data;
  }

  Database db;
}

private:

uint sizeDistance(uint a, uint b) @safe pure nothrow @nogc {
  return a > b ? a - b : b - a;
}

bool isBetterVariant(
  in ThumbVariant cand,
  in ThumbVariant best,
  uint targetSize
) @safe pure nothrow @nogc {
  const uint candDist = sizeDistance(cand.maxSize, targetSize);
  const uint bestDist = sizeDistance(best.maxSize, targetSize);
  if (candDist != bestDist) {
    return candDist < bestDist;
  }
  if (cand.maxSize != best.maxSize) {
    return cand.maxSize > best.maxSize;
  }
  return thumbFormatRank(cand.format) < thumbFormatRank(best.format);
}

unittest {
  import orglistremo.thumb.db.connection : openThumbsDatabaseChecked;

  Database db = openThumbsDatabaseChecked(":memory:").db;
  ThumbRepository repo = ThumbRepository(db);

  ThumbRecord r1;
  r1.sha256 = "aaaa0000";
  r1.maxSize = 256;
  r1.format = ThumbFormat.webp;
  r1.width = 256;
  r1.height = 128;
  r1.byteSize = 3;
  r1.quality = 80;
  r1.storageKind = StorageKind.db;
  r1.data = [10, 20, 30];
  r1.createdAt = 1000;

  ThumbRecord r2;
  r2.sha256 = "bbbb0000";
  r2.maxSize = 512;
  r2.format = ThumbFormat.jxl;
  r2.width = 512;
  r2.height = 512;
  r2.byteSize = 200_000;
  r2.quality = 80;
  r2.storageKind = StorageKind.dir;
  r2.relPath = "512/jxl/bb/bb/bbbb0000.jxl";
  r2.createdAt = 1001;

  repo.upsertBatch([r1, r2]);

  ThumbRecord fetched;
  const ThumbKey k1 = ThumbKey("aaaa0000", 256, ThumbFormat.webp);
  const ThumbKey k2 = ThumbKey("bbbb0000", 512, ThumbFormat.jxl);
  assert(repo.getThumbnail(k1, fetched));
  assert(fetched.data == [10, 20, 30]);
  assert(repo.getThumbnail(k2, fetched));
  assert(fetched.relPath == "512/jxl/bb/bb/bbbb0000.jxl");

  const ThumbStats stats = repo.collectStats();
  assert(stats.totalCount == 2);
  assert(stats.dbCount == 1 && stats.dbBytes == 3);
  assert(stats.dirCount == 1 && stats.dirBytes == 200_000);

  repo.deleteByKeys([k1]);
  assert(!repo.getThumbnail(k1, fetched));

  // Test best-variant selection and filtered hash loading
  const ThumbVariant[] vs = [
    ThumbVariant(128, ThumbFormat.webp),
    ThumbVariant(384, ThumbFormat.jpeg),
    ThumbVariant(512, ThumbFormat.jxl)
  ];
  // 128 and 384 are equidistant from 256; tie breaks to larger (384)
  assert(pickBestThumbVariant(vs, 256) == ThumbVariant(384, ThumbFormat.jpeg));
  // Equal size prefers webp > jpeg > png > jxl
  const ThumbVariant[] sameSize = [
    ThumbVariant(256, ThumbFormat.jxl),
    ThumbVariant(256, ThumbFormat.png),
    ThumbVariant(256, ThumbFormat.jpeg),
    ThumbVariant(256, ThumbFormat.webp)
  ];
  assert(
    pickBestThumbVariant(sameSize, 256) == ThumbVariant(256, ThumbFormat.webp)
  );
  assert(
    pickBestThumbVariant(sameSize[0 .. 3], 256) ==
      ThumbVariant(256, ThumbFormat.jpeg)
  );

  ThumbRecord r3 = r1;
  r3.sha256 = "cccc0000";
  r3.maxSize = 128;
  r3.format = ThumbFormat.jpeg;
  ThumbRecord r4 = r3;
  r4.maxSize = 256;
  r4.format = ThumbFormat.png;
  repo.upsertBatch([r3, r4]);

  ThumbQuery q;
  q.sha256 = "cccc0000";
  assert(repo.findBestThumbnail(q, fetched));
  assert(fetched.maxSize == 256 && fetched.format == ThumbFormat.png);

  q.hasFormat = true;
  q.format = ThumbFormat.jpeg;
  assert(repo.findBestThumbnail(q, fetched));
  assert(fetched.maxSize == 128 && fetched.format == ThumbFormat.jpeg);

  const bool[string] allHashes = repo.loadMatchingHashes(ThumbQuery());
  assert(("bbbb0000" in allHashes) !is null);
  assert(("cccc0000" in allHashes) !is null);
  ThumbQuery sizeFilter;
  sizeFilter.hasSize = true;
  sizeFilter.maxSize = 128;
  const bool[string] h128 = repo.loadMatchingHashes(sizeFilter);
  assert(("bbbb0000" in h128) is null);
  assert(("cccc0000" in h128) !is null);
}
