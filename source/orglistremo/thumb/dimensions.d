module orglistremo.thumb.dimensions;

import orglistremo.thumb.model : ThumbFormat;

struct ImageDimensions {
  uint width;
  uint height;
}

ImageDimensions parseImageDimensions(
  const(ubyte)[] data,
  ThumbFormat fmt
) @safe pure nothrow @nogc {
  final switch (fmt) {
    case ThumbFormat.png:
      return parsePngDimensions(data);
    case ThumbFormat.jpeg:
      return parseJpegDimensions(data);
    case ThumbFormat.webp:
      return parseWebpDimensions(data);
    case ThumbFormat.jxl:
      return ImageDimensions(0, 0);
  }
}

private:

uint readBE16(const(ubyte)[] data, size_t off) @safe pure nothrow @nogc {
  return (cast(uint) data[off] << 8) | cast(uint) data[off + 1];
}

uint readBE32(const(ubyte)[] data, size_t off) @safe pure nothrow @nogc {
  return (cast(uint) data[off] << 24) |
    (cast(uint) data[off + 1] << 16) |
    (cast(uint) data[off + 2] << 8) |
    cast(uint) data[off + 3];
}

uint readLE16(const(ubyte)[] data, size_t off) @safe pure nothrow @nogc {
  return cast(uint) data[off] | (cast(uint) data[off + 1] << 8);
}

uint readLE24(const(ubyte)[] data, size_t off) @safe pure nothrow @nogc {
  return cast(uint) data[off] |
    (cast(uint) data[off + 1] << 8) |
    (cast(uint) data[off + 2] << 16);
}

ImageDimensions parsePngDimensions(
  const(ubyte)[] data
) @safe pure nothrow @nogc {
  if (data.length < 24) {
    return ImageDimensions(0, 0);
  }
  const bool sigOk = data[0] == 0x89 && data[1] == 'P' &&
    data[2] == 'N' && data[3] == 'G';
  const bool ihdrOk = data[12] == 'I' && data[13] == 'H' &&
    data[14] == 'D' && data[15] == 'R';
  if (!sigOk || !ihdrOk) {
    return ImageDimensions(0, 0);
  }
  return ImageDimensions(readBE32(data, 16), readBE32(data, 20));
}

bool isJpegSofMarker(ubyte m) @safe pure nothrow @nogc {
  return (m >= 0xC0 && m <= 0xC3) ||
    (m >= 0xC5 && m <= 0xC7) ||
    (m >= 0xC9 && m <= 0xCB) ||
    (m >= 0xCD && m <= 0xCF);
}

ImageDimensions parseJpegDimensions(
  const(ubyte)[] data
) @safe pure nothrow @nogc {
  if (data.length < 4 || data[0] != 0xFF || data[1] != 0xD8) {
    return ImageDimensions(0, 0);
  }
  size_t i = 2;
  while (i + 3 < data.length) {
    if (data[i] != 0xFF) {
      return ImageDimensions(0, 0);
    }
    while (i < data.length && data[i] == 0xFF) {
      i++;
    }
    if (i >= data.length || data[i] == 0xD9 || data[i] == 0xDA) {
      break;
    }
    const ubyte marker = data[i++];
    if (marker == 0x01 || (marker >= 0xD0 && marker <= 0xD8)) {
      continue;
    }
    if (i + 1 >= data.length) {
      break;
    }
    const uint segLen = readBE16(data, i);
    if (segLen < 2 || i + segLen > data.length) {
      break;
    }
    if (isJpegSofMarker(marker) && segLen >= 7) {
      return ImageDimensions(readBE16(data, i + 5), readBE16(data, i + 3));
    }
    i += segLen;
  }
  return ImageDimensions(0, 0);
}

ImageDimensions parseWebpDimensions(
  const(ubyte)[] data
) @safe pure nothrow @nogc {
  if (data.length < 30) {
    return ImageDimensions(0, 0);
  }
  const bool riffOk = data[0] == 'R' && data[1] == 'I' &&
    data[2] == 'F' && data[3] == 'F';
  const bool webpOk = data[8] == 'W' && data[9] == 'E' &&
    data[10] == 'B' && data[11] == 'P';
  if (!riffOk || !webpOk) {
    return ImageDimensions(0, 0);
  }
  const ubyte[4] chunk = data[12 .. 16];
  if (chunk == ['V', 'P', '8', ' ']) {
    const uint w = readLE16(data, 26) & 0x3FFF;
    const uint h = readLE16(data, 28) & 0x3FFF;
    return ImageDimensions(w, h);
  }
  if (chunk == ['V', 'P', '8', 'L'] && data[20] == 0x2F) {
    const uint b0 = data[21];
    const uint b1 = data[22];
    const uint b2 = data[23];
    const uint b3 = data[24];
    const uint w = (b0 | ((b1 & 0x3F) << 8)) + 1;
    const uint h = ((b1 >> 6) | (b2 << 2) | ((b3 & 0x0F) << 10)) + 1;
    return ImageDimensions(w, h);
  }
  if (chunk == ['V', 'P', '8', 'X']) {
    return ImageDimensions(readLE24(data, 24) + 1, readLE24(data, 27) + 1);
  }
  return ImageDimensions(0, 0);
}

unittest {
  const ubyte[24] png = [
    0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A,
    0, 0, 0, 13, 'I', 'H', 'D', 'R',
    0, 0, 0x01, 0x00, 0, 0, 0x00, 0x80
  ];
  const ImageDimensions pd = parseImageDimensions(png, ThumbFormat.png);
  assert(pd.width == 256 && pd.height == 128);

  const ubyte[11] jpg = [
    0xFF, 0xD8, 0xFF, 0xC0, 0x00, 0x07, 0x08,
    0x00, 0xC8, 0x01, 0x2C
  ];
  const ImageDimensions jd = parseImageDimensions(jpg, ThumbFormat.jpeg);
  assert(jd.width == 300 && jd.height == 200);

  ubyte[30] vp8;
  vp8[0 .. 4] = cast(ubyte[]) "RIFF";
  vp8[8 .. 12] = cast(ubyte[]) "WEBP";
  vp8[12 .. 16] = cast(ubyte[]) "VP8 ";
  vp8[26] = 64;
  vp8[28] = 48;
  const ImageDimensions wd = parseImageDimensions(vp8, ThumbFormat.webp);
  assert(wd.width == 64 && wd.height == 48);

  assert(parseImageDimensions([], ThumbFormat.png) == ImageDimensions(0, 0));
  assert(parseImageDimensions(png, ThumbFormat.jxl) == ImageDimensions(0, 0));
}
