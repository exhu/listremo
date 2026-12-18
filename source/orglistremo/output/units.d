module orglistremo.output.units;

import core.time : Duration;
import orglistremo.model : emptyHash;
import std.format : format, sformat;

package(orglistremo):

string formatHash(string h, bool fullHash) @safe pure nothrow @nogc {
  if (fullHash || h == emptyHash || h.length <= 12) {
    return h;
  }
  return h[0 .. 12];
}

string formatEntryType(
  bool isDir,
  bool shortForm = false
) @safe pure nothrow @nogc {
  if (shortForm) {
    return isDir ? "D" : "F";
  }
  return isDir ? "DIR" : "FILE";
}

string formatFreeSpace(ulong bytes, bool hasFreeSpace) {
  return hasFreeSpace ? formatSizeHuman(bytes) : "-";
}

char[] formatSizeHumanBuf(ulong bytes, ref char[32] buf) {
  if (bytes < 1024) {
    return sformat(buf[], "%d B", bytes);
  }
  static immutable string[] units = ["KiB", "MiB", "GiB", "TiB", "PiB"];
  double d = (cast(double) bytes) / 1024.0;
  size_t u = 0;
  while (d >= 1024.0 && u + 1 < units.length) {
    d /= 1024.0;
    u++;
  }
  return sformat(buf[], "%.2f %s", d, units[u]);
}

string formatSizeHuman(ulong bytes) {
  char[32] buf = void;
  return formatSizeHumanBuf(bytes, buf).idup;
}

char[] formatUnixTimeBuf(long ts, ref char[32] buf) {
  return formatTimestampBuf(ts, ' ', buf);
}

string formatUnixTime(long ts) {
  char[32] buf = void;
  return formatUnixTimeBuf(ts, buf).idup;
}

string formatLastSync(long ts, bool hasLastSync) {
  if (!hasLastSync) {
    return "never";
  }
  return formatUnixTime(ts);
}

char[] formatIso8601Buf(long unixTs, ref char[32] buf) {
  if (unixTs <= 0) {
    return buf[0 .. 0];
  }
  return formatTimestampBuf(unixTs, 'T', buf);
}

string formatIso8601(long unixTs) {
  if (unixTs <= 0) {
    return "";
  }
  char[32] buf = void;
  return formatIso8601Buf(unixTs, buf).idup;
}

string formatDuration(Duration d) {
  const totalMsecs = d.total!"msecs"();
  if (totalMsecs < 1000) {
    return format("%d ms", totalMsecs);
  }
  const totalSeconds = d.total!"seconds"();
  if (totalSeconds < 60) {
    const fractionSec = (cast(double) totalMsecs) / 1000.0;
    return format("%.2f s", fractionSec);
  }
  const minutes = totalSeconds / 60;
  const secs = totalSeconds % 60;
  if (minutes < 60) {
    return format("%dm %02ds", minutes, secs);
  }
  const hours = minutes / 60;
  const remMinutes = minutes % 60;
  return format("%dh %02dm %02ds", hours, remMinutes, secs);
}

private:

char[] formatTimestampBuf(long ts, char dateTimeSeparator, ref char[32] buf) {
  import std.datetime.systime : SysTime;

  const SysTime st = SysTime.fromUnixTime(ts);
  return sformat(
    buf[],
    "%04d-%02d-%02d%c%02d:%02d:%02d",
    st.year,
    cast(int) st.month,
    st.day,
    dateTimeSeparator,
    st.hour,
    st.minute,
    st.second
  );
}

unittest {
  import core.time : dur;

  assert(formatSizeHuman(500) == "500 B");
  assert(formatSizeHuman(1024) == "1.00 KiB");
  assert(formatSizeHuman(1048576) == "1.00 MiB");

  assert(formatUnixTime(0).length == 19);
  assert(formatUnixTime(0)[0 .. 4] == "1970");
  assert(formatUnixTime(1700000000).length == 19);

  assert(formatLastSync(0, false) == "never");
  assert(formatLastSync(1700000000, false) == "never");
  assert(formatLastSync(0, true).length == 19);
  assert(formatLastSync(0, true)[0 .. 4] == "1970");
  assert(formatLastSync(1700000000, true).length == 19);

  assert(formatIso8601(0) == "");
  const iso = formatIso8601(1700000000);
  assert(iso.length == 19);
  assert(iso[10] == 'T');

  assert(formatDuration(dur!"msecs"(450)) == "450 ms");
  assert(formatDuration(dur!"msecs"(1500)) == "1.50 s");
  assert(formatDuration(dur!"seconds"(65)) == "1m 05s");
  assert(formatDuration(dur!"seconds"(3665)) == "1h 01m 05s");

  assert(formatHash("0", false) == "0");
  assert(formatHash("e3b0c44298fc1c149afbf4c8996fb924", false)
    == "e3b0c44298fc");
  assert(formatHash("e3b0c44298fc1c149afbf4c8996fb924", true)
    == "e3b0c44298fc1c149afbf4c8996fb924");
  assert(formatEntryType(true) == "DIR");
  assert(formatEntryType(false) == "FILE");
  assert(formatEntryType(true, true) == "D");
  assert(formatEntryType(false, true) == "F");
  assert(formatFreeSpace(0, false) == "-");
  assert(formatFreeSpace(1024, true) == "1.00 KiB");
}
