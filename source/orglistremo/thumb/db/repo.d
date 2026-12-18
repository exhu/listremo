module orglistremo.thumb.db.repo;

import d2sqlite3 : Database, PeekMode, ResultRange, Row, Statement;
import orglistremo.db.transaction : withTransaction;
import orglistremo.thumb.model :
  parseStorageKind, parseThumbFormat, StorageKind, ThumbExisting, ThumbFormat,
  ThumbKey, ThumbRecord, ThumbStats, ThumbStatsRow;
import std.array : Appender;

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
  Database db;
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
}
