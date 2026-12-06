#!/usr/bin/env python3
"""The boot splash: a picture (SVG, or PNG) centred on a plain ground, made for every HDMI mode
our eMMC U-Boot may pick, as what that U-Boot can show without being rebuilt.

That U-Boot (2026.10, libretech-cc config) drives the HDMI itself (meson_vpu + dw-hdmi, the
mode from the screen's EDID: its first detailed timing within 640x480..1920x1200, progressive)
but has no BMP code (CONFIG_CMD_BMP off: no splashimage, no `bmp`). Its framebuffer is plain
memory at the end of the RAM, x8r8g8b8 little-endian, stride = width * 4: board/splash.env finds
the mode in the OSD's registers and gunzips <width>x<height>.gz (both in hex, as U-Boot's setexpr
prints them: 780x438.gz is 1920x1080) straight into it. A mode without its file gets the ground
alone.

Out, in <out dir>:
  <w>x<h>.gz        per mode: the whole frame, raw x8r8g8b8 (B, G, R, 0), gzip
  preview.png       the 1920x1080 frame, to look at
  bmp/<w>x<h>.bmp   with --bmp: 24-bit BMPs, for a U-Boot rebuilt with CONFIG_CMD_BMP (splashimage)

The picture is drawn `--height` of the frame's height high (half of it by default),
rendered by rsvg-convert (a PNG is wrapped in an SVG to be scaled the same way).

usage: splash.py <picture.svg|.png> <out dir> [--ground #151a21] [--height 0.5] [--bmp]
"""
import base64
import gzip
import os
import shutil
import struct
import subprocess
import sys
import zlib

# What U-Boot's meson HDMI may pick (meson_venc_hdmi_supported_mode: 640..1920 x 480..1200,
# progressive): the usual first timings of TVs and monitors.
MODES = [
    (1920, 1080), (1280, 720), (1920, 1200), (1680, 1050), (1600, 900), (1440, 900),
    (1366, 768), (1360, 768), (1280, 1024), (1280, 800), (1024, 768), (800, 600), (640, 480),
]


def render(picture, height):
    """The picture `height` pixels high, as a PNG (rsvg-convert)."""
    if picture.endswith(".png"):
        with open(picture, "rb") as f:
            data = f.read()
        w, h = struct.unpack(">II", data[16:24])
        svg = (
            f'<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}">'
            f'<image width="{w}" height="{h}" href="data:image/png;base64,'
            f'{base64.b64encode(data).decode()}"/></svg>'
        ).encode()
    else:
        with open(picture, "rb") as f:
            svg = f.read()
    return subprocess.run(
        ["rsvg-convert", "-f", "png", "-h", str(height)],
        input=svg, stdout=subprocess.PIPE, check=True,
    ).stdout


def unpng(data):
    """A PNG's (width, height, rows of RGBA bytes): 8-bit RGBA or RGB, not interlaced."""
    assert data[:8] == b"\x89PNG\r\n\x1a\n", "not a PNG"
    pos, idat, head = 8, b"", None
    while pos < len(data):
        n, kind = struct.unpack(">I4s", data[pos:pos + 8])
        body = data[pos + 8:pos + 8 + n]
        if kind == b"IHDR":
            head = struct.unpack(">IIBBBBB", body)
        elif kind == b"IDAT":
            idat += body
        pos += 12 + n
    w, h, depth, colour, _, _, interlace = head
    assert depth == 8 and colour in (2, 6) and not interlace, f"PNG kind {head} not handled"
    bpp = 4 if colour == 6 else 3
    raw, stride = zlib.decompress(idat), w * bpp
    rows, prev = [], bytearray(stride)
    for y in range(h):
        kind = raw[y * (stride + 1)]
        line = bytearray(raw[y * (stride + 1) + 1:(y + 1) * (stride + 1)])
        for i in range(stride):
            a = line[i - bpp] if i >= bpp else 0
            b = prev[i]
            c = prev[i - bpp] if i >= bpp else 0
            if kind == 1:
                line[i] = (line[i] + a) & 255
            elif kind == 2:
                line[i] = (line[i] + b) & 255
            elif kind == 3:
                line[i] = (line[i] + (a + b) // 2) & 255
            elif kind == 4:
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                line[i] = (line[i] + (a if pa <= pb and pa <= pc else b if pb <= pc else c)) & 255
        prev = line
        if bpp == 3:
            line = bytearray(b"".join(bytes(line[i:i + 3]) + b"\xff" for i in range(0, stride, 3)))
        rows.append(bytes(line))
    return w, h, rows


def frame(width, height, ground, logo):
    """The frame's rows, RGB bytes: the ground, the logo blended over it in the middle."""
    gr, gg, gb = ground
    plain = bytes((gr, gg, gb)) * width
    lw, lh, lrows = logo
    lw_ = min(lw, width)
    x0, y0 = (width - lw_) // 2, (height - lh) // 2
    rows = [plain] * height
    for y in range(lh):
        if not 0 <= y0 + y < height:
            continue
        src = lrows[y]
        out = bytearray(plain)
        for x in range(lw_):
            r, g, b, a = src[4 * x:4 * x + 4]
            if a:
                o = 3 * (x0 + x)
                out[o] = (r * a + gr * (255 - a) + 127) // 255
                out[o + 1] = (g * a + gg * (255 - a) + 127) // 255
                out[o + 2] = (b * a + gb * (255 - a) + 127) // 255
        rows[y0 + y] = bytes(out)
    return rows


def xrgb(rows):
    """Rows of RGB as U-Boot's x8r8g8b8 framebuffer holds them: B, G, R, 0 per pixel."""
    out = bytearray()
    for row in rows:
        px = bytearray(len(row) // 3 * 4)
        px[0::4], px[1::4], px[2::4] = row[2::3], row[1::3], row[0::3]
        out += px
    return bytes(out)


def png(rows, width, height):
    def chunk(kind, body):
        return struct.pack(">I", len(body)) + kind + body + struct.pack(">I", zlib.crc32(kind + body))
    raw = b"".join(b"\0" + r for r in rows)
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b""))


def bmp(rows, width, height):
    """24-bit BMP, bottom-up, rows padded to 4 bytes (what U-Boot's video_bmp reads)."""
    pad = (-width * 3) % 4
    body = b"".join(bytes(px for i in range(0, len(r), 3) for px in (r[i + 2], r[i + 1], r[i])) + b"\0" * pad
                    for r in reversed(rows))
    head = struct.pack("<2sIHHI", b"BM", 54 + len(body), 0, 0, 54)
    info = struct.pack("<IiiHHIIiiII", 40, width, height, 1, 24, 0, len(body), 2835, 2835, 0, 0)
    return head + info + body


def main(argv):
    args = [a for a in argv if not a.startswith("--")]
    opts = dict(a[2:].split("=", 1) if "=" in a else (a[2:], "1") for a in argv if a.startswith("--"))
    if len(args) != 2:
        sys.exit(__doc__)
    picture, out = args
    ground = opts.get("ground", "#151a21").lstrip("#")
    ground = tuple(int(ground[i:i + 2], 16) for i in (0, 2, 4))
    share = float(opts.get("height", "0.5"))
    if not shutil.which("rsvg-convert"):
        sys.exit("rsvg-convert is missing (brew install librsvg)")
    shutil.rmtree(out, ignore_errors=True)
    os.makedirs(out)
    if "bmp" in opts:
        os.makedirs(os.path.join(out, "bmp"))
    logos = {}
    for width, height in MODES:
        lh = round(height * share)
        if lh not in logos:
            logos[lh] = unpng(render(picture, lh))
        rows = frame(width, height, ground, logos[lh])
        name = f"{width:x}x{height:x}"
        with open(os.path.join(out, name + ".gz"), "wb") as f:
            with gzip.GzipFile(filename="", mode="wb", fileobj=f, compresslevel=9, mtime=0) as z:
                z.write(xrgb(rows))
        if "bmp" in opts:
            with open(os.path.join(out, "bmp", f"{width}x{height}.bmp"), "wb") as f:
                f.write(bmp(rows, width, height))
        if (width, height) == (1920, 1080):
            with open(os.path.join(out, "preview.png"), "wb") as f:
                f.write(png(rows, width, height))
        size = os.path.getsize(os.path.join(out, name + ".gz"))
        print(f"{width}x{height}: {name}.gz {size // 1024} KiB, picture {logos[lh][0]}x{lh}")


if __name__ == "__main__":
    main(sys.argv[1:])
