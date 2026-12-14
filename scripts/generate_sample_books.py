#!/usr/bin/env python3
"""
Generate 4 rich, standards-compliant sample books for K93Reader Gate 2 & HIL testing:
  1. sample-guide.epub  - EPUB3/EPUB2 with cover, inline PNG, NCX+nav TOC, entities, Polish UTF-8
  2. sample-margins.pdf - Multi-page PDF 1.4 with wide white margins, vector diagrams, PDF Outlines
  3. sample-comic.cbz   - 12-page ZIP CBZ (page1.png..page12.png, unpadded, scrambled ZIP order)
  4. sample-notes.md    - Technical Markdown with headings, lists, code blocks, quotes, Polish UTF-8

Pure Python standard library (zero external dependencies).
"""

import argparse
import html.entities
import io
import os
import re
import struct
import sys
import xml.etree.ElementTree as ET
import zipfile
import zlib
from pathlib import Path

DEFAULT_OUT_DIR = Path(__file__).resolve().parent.parent / "build" / "sample-books"

# Minimal 5x7 bitmap font for crisp pixel-rendered titles/numbers inside generated PNGs.
FONT_5X7 = {
    "0": ["01110", "10001", "10011", "10101", "11001", "10001", "01110"],
    "1": ["00100", "01100", "00100", "00100", "00100", "00100", "01110"],
    "2": ["01110", "10001", "00001", "00110", "01000", "10000", "11111"],
    "3": ["11110", "00001", "00001", "01110", "00001", "00001", "11110"],
    "4": ["00010", "00110", "01010", "10010", "11111", "00010", "00010"],
    "5": ["11111", "10000", "11110", "00001", "00001", "10001", "01110"],
    "6": ["00110", "01000", "10000", "11110", "10001", "10001", "01110"],
    "7": ["11111", "00001", "00010", "00100", "01000", "01000", "01000"],
    "8": ["01110", "10001", "10001", "01110", "10001", "10001", "01110"],
    "9": ["01110", "10001", "10001", "01111", "00001", "00010", "01100"],
    "A": ["01110", "10001", "10001", "11111", "10001", "10001", "10001"],
    "B": ["11110", "10001", "10001", "11110", "10001", "10001", "11110"],
    "C": ["01110", "10001", "10000", "10000", "10000", "10001", "01110"],
    "D": ["11100", "10010", "10001", "10001", "10001", "10010", "11100"],
    "E": ["11111", "10000", "10000", "11110", "10000", "10000", "11111"],
    "F": ["11111", "10000", "10000", "11110", "10000", "10000", "10000"],
    "G": ["01110", "10001", "10000", "10111", "10001", "10001", "01110"],
    "H": ["10001", "10001", "10001", "11111", "10001", "10001", "10001"],
    "I": ["01110", "00100", "00100", "00100", "00100", "00100", "01110"],
    "K": ["10001", "10010", "10100", "11000", "10100", "10010", "10001"],
    "L": ["10000", "10000", "10000", "10000", "10000", "10000", "11111"],
    "M": ["10001", "11011", "10101", "10101", "10001", "10001", "10001"],
    "N": ["10001", "11001", "10101", "10011", "10001", "10001", "10001"],
    "O": ["01110", "10001", "10001", "10001", "10001", "10001", "01110"],
    "P": ["11110", "10001", "10001", "11110", "10000", "10000", "10000"],
    "R": ["11110", "10001", "10001", "11110", "10100", "10010", "10001"],
    "S": ["01111", "10000", "10000", "01110", "00001", "00001", "11110"],
    "T": ["11111", "00100", "00100", "00100", "00100", "00100", "00100"],
    "U": ["10001", "10001", "10001", "10001", "10001", "10001", "01110"],
    "V": ["10001", "10001", "10001", "10001", "10001", "01010", "00100"],
    "W": ["10001", "10001", "10001", "10101", "10101", "11011", "10001"],
    "X": ["10001", "10001", "01010", "00100", "01010", "10001", "10001"],
    "Y": ["10001", "10001", "01010", "00100", "00100", "00100", "00100"],
    "Z": ["11111", "00001", "00010", "00100", "01000", "10000", "11111"],
    "-": ["00000", "00000", "00000", "11111", "00000", "00000", "00000"],
    "/": ["00001", "00010", "00010", "00100", "01000", "01000", "10000"],
    ":": ["00000", "00100", "00100", "00000", "00100", "00100", "00000"],
    ".": ["00000", "00000", "00000", "00000", "00000", "00100", "00100"],
    " ": ["00000", "00000", "00000", "00000", "00000", "00000", "00000"],
}


class Canvas:
    """Fast RGB24 software rasterizer exporting standards-compliant PNG bytes."""

    def __init__(self, width: int, height: int, bg=(255, 255, 255)):
        self.width = width
        self.height = height
        row = bytes(bg) * width
        self.buf = bytearray(row * height)

    def fill_rect(self, x: int, y: int, w: int, h: int, color):
        x0 = max(0, x)
        y0 = max(0, y)
        x1 = min(self.width, x + w)
        y1 = min(self.height, y + h)
        if x0 >= x1 or y0 >= y1:
            return
        span = bytes(color) * (x1 - x0)
        stride = self.width * 3
        for yy in range(y0, y1):
            off = yy * stride + x0 * 3
            self.buf[off : off + len(span)] = span

    def stroke_rect(self, x: int, y: int, w: int, h: int, thickness: int, color):
        self.fill_rect(x, y, w, thickness, color)
        self.fill_rect(x, y + h - thickness, w, thickness, color)
        self.fill_rect(x, y, thickness, h, color)
        self.fill_rect(x + w - thickness, y, thickness, h, color)

    def draw_text(self, x: int, y: int, text: str, scale: int, color):
        cx = x
        for ch in text.upper():
            glyph = FONT_5X7.get(ch, FONT_5X7[" "])
            for gy, row in enumerate(glyph):
                for gx, bit in enumerate(row):
                    if bit == "1":
                        self.fill_rect(cx + gx * scale, y + gy * scale, scale, scale, color)
            cx += 6 * scale

    def draw_text_centered(self, y: int, text: str, scale: int, color):
        text_w = max(0, len(text) * 6 * scale - scale)
        x = (self.width - text_w) // 2
        self.draw_text(x, y, text, scale, color)

    def to_png_bytes(self) -> bytes:
        def chunk(tag: bytes, data: bytes) -> bytes:
            crc = zlib.crc32(tag + data) & 0xFFFFFFFF
            return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", crc)

        stride = self.width * 3
        raw = bytearray()
        for yy in range(self.height):
            raw.append(0)  # Filter type 0 (None)
            start = yy * stride
            raw.extend(self.buf[start : start + stride])

        ihdr = struct.pack(">IIBBBBB", self.width, self.height, 8, 2, 0, 0, 0)
        idat = zlib.compress(bytes(raw), level=6)
        return (
            b"\x89PNG\r\n\x1a\n"
            + chunk(b"IHDR", ihdr)
            + chunk(b"IDAT", idat)
            + chunk(b"IEND", b"")
        )


def make_epub_cover_png() -> bytes:
    c = Canvas(600, 800, bg=(24, 38, 62))
    # Cream inner card
    c.fill_rect(36, 36, 528, 728, (248, 244, 234))
    c.stroke_rect(36, 36, 528, 728, 6, (201, 152, 74))
    c.stroke_rect(54, 54, 492, 692, 2, (24, 38, 62))
    # Header navy banner
    c.fill_rect(54, 90, 492, 130, (24, 38, 62))
    c.draw_text_centered(120, "K93READER", 7, (248, 244, 234))
    c.draw_text_centered(176, "FIELD GUIDE", 4, (224, 184, 108))
    # Stylized open-book geometric emblem
    c.fill_rect(140, 290, 150, 210, (42, 74, 114))
    c.fill_rect(310, 290, 150, 210, (56, 94, 140))
    c.fill_rect(290, 290, 20, 210, (201, 152, 74))
    for i in range(6):
        c.fill_rect(162, 322 + i * 26, 106, 8, (240, 236, 224))
        c.fill_rect(332, 322 + i * 26, 106, 8, (240, 236, 224))
    # Footer caption
    c.draw_text_centered(575, "EPUB PDF CBZ MD", 4, (24, 38, 62))
    c.draw_text_centered(630, "IPAD 2 IOS 8.4.1", 3, (96, 108, 124))
    c.draw_text_centered(676, "EDITION 0.1.0", 3, (140, 110, 62))
    return c.to_png_bytes()


def make_epub_diagram_png() -> bytes:
    c = Canvas(480, 240, bg=(250, 248, 242))
    c.stroke_rect(8, 8, 464, 224, 3, (40, 56, 78))
    # Left 25% tap zone
    c.fill_rect(16, 16, 110, 208, (226, 238, 248))
    c.stroke_rect(16, 16, 110, 208, 2, (74, 114, 158))
    c.draw_text(34, 104, "PREV", 3, (32, 64, 102))
    c.draw_text(38, 134, "25", 3, (74, 114, 158))
    # Center 50% HUD toggle zone
    c.fill_rect(134, 16, 212, 208, (244, 236, 216))
    c.stroke_rect(134, 16, 212, 208, 2, (164, 126, 62))
    c.draw_text(170, 96, "MENU HUD", 3, (112, 82, 34))
    c.draw_text(216, 134, "50", 3, (164, 126, 62))
    # Right 25% tap zone
    c.fill_rect(354, 16, 110, 208, (226, 244, 232))
    c.stroke_rect(354, 16, 110, 208, 2, (62, 134, 88))
    c.draw_text(374, 104, "NEXT", 3, (32, 92, 54))
    c.draw_text(386, 134, "25", 3, (62, 134, 88))
    return c.to_png_bytes()


def generate_epub(out_path: Path):
    cover_png = make_epub_cover_png()
    diagram_png = make_epub_diagram_png()

    container_xml = """<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>
"""

    content_opf = """<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="bookid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="bookid">urn:uuid:k93reader-sample-guide-010</dc:identifier>
    <dc:title>K93Reader Field Guide</dc:title>
    <dc:creator>K93Reader Authors</dc:creator>
    <dc:language>en</dc:language>
    <dc:description>Native iOS 8.4.1 reader reference guide with Polish UTF-8, entities, code blocks, and inline graphics.</dc:description>
    <meta property="dcterms:modified">2026-12-14T12:00:00Z</meta>
    <meta name="cover" content="cover-img"/>
  </metadata>
  <manifest>
    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
    <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
    <item id="css" href="styles/book.css" media-type="text/css"/>
    <item id="cover-img" href="images/cover.png" media-type="image/png" properties="cover-image"/>
    <item id="diagram-img" href="images/diagram.png" media-type="image/png"/>
    <item id="ch1" href="chapters/ch01.xhtml" media-type="application/xhtml+xml"/>
    <item id="ch2" href="chapters/ch02.xhtml" media-type="application/xhtml+xml"/>
    <item id="ch3" href="chapters/ch03.xhtml" media-type="application/xhtml+xml"/>
    <item id="ch4" href="chapters/ch04.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine toc="ncx">
    <itemref idref="ch1"/>
    <itemref idref="ch2"/>
    <itemref idref="ch3"/>
    <itemref idref="ch4"/>
  </spine>
</package>
"""

    toc_ncx = """<?xml version="1.0" encoding="UTF-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
  <head>
    <meta name="dtb:uid" content="urn:uuid:k93reader-sample-guide-010"/>
    <meta name="dtb:depth" content="1"/>
    <meta name="dtb:totalPageCount" content="0"/>
    <meta name="dtb:maxPageNumber" content="0"/>
  </head>
  <docTitle><text>K93Reader Field Guide</text></docTitle>
  <navMap>
    <navPoint id="navPoint-1" playOrder="1">
      <navLabel><text>1. Architecture &amp; Memory Discipline</text></navLabel>
      <content src="chapters/ch01.xhtml"/>
    </navPoint>
    <navPoint id="navPoint-2" playOrder="2">
      <navLabel><text>2. Reading Gestures &amp; Tap Zones</text></navLabel>
      <content src="chapters/ch02.xhtml"/>
    </navPoint>
    <navPoint id="navPoint-3" playOrder="3">
      <navLabel><text>3. Typography, Entities &amp; Polish UTF-8</text></navLabel>
      <content src="chapters/ch03.xhtml"/>
    </navPoint>
    <navPoint id="navPoint-4" playOrder="4">
      <navLabel><text>4. Wireless Transfer &amp; KOReader Sync</text></navLabel>
      <content src="chapters/ch04.xhtml"/>
    </navPoint>
  </navMap>
</ncx>
"""

    nav_xhtml = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" lang="en">
<head>
  <meta charset="UTF-8"/>
  <title>Table of Contents</title>
</head>
<body>
  <nav epub:type="toc" id="toc">
    <h1>Table of Contents</h1>
    <ol>
      <li><a href="chapters/ch01.xhtml">1. Architecture &amp; Memory Discipline</a></li>
      <li><a href="chapters/ch02.xhtml">2. Reading Gestures &amp; Tap Zones</a></li>
      <li><a href="chapters/ch03.xhtml">3. Typography, Entities &amp; Polish UTF-8</a></li>
      <li><a href="chapters/ch04.xhtml">4. Wireless Transfer &amp; KOReader Sync</a></li>
    </ol>
  </nav>
</body>
</html>
"""

    book_css = """body { font-family: Georgia, serif; line-height: 1.5; margin: 1em; }
h1, h2, h3 { font-weight: bold; }
blockquote { margin: 1em 2em; font-style: italic; }
pre, code { font-family: Courier, monospace; }
"""

    ch1 = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" lang="en">
<head>
  <meta charset="UTF-8"/>
  <title>1. Architecture &amp; Memory Discipline</title>
  <link rel="stylesheet" type="text/css" href="../styles/book.css"/>
</head>
<body>
  <h1>1. Architecture &amp; Memory Discipline</h1>
  <p><strong>K93Reader</strong> is a native Objective-C and C99 reader engineered specifically for the <em>Apple iPad 2 (iPad2,4 / K93aAP)</em> running untethered iOS 8.4.1. With 512 MB of shared LPDDR2 RAM, every subsystem obeys strict memory ceilings.</p>
  <p>Instead of embedding heavy browser engines such as <code>UIWebView</code>, K93Reader parses EPUB, Markdown, and plain text directly into native <strong>CoreText</strong> frames. Page turns execute at a crisp 60 frames per second with instant reflow whenever you adjust font size, margins, or theme.</p>
  <h2>Core Design Principles</h2>
  <ul>
    <li><strong>Zero-dependency ZIP extraction:</strong> Powered by embedded single-file <code>miniz</code> for both EPUB and CBZ archives.</li>
    <li><strong>Bounded bitmap caches:</strong> PDF pre-rendering holds at most 2 pages (&lt; 25 MB), and CBZ downsamples via <code>CGImageSource</code> before full pixel decode.</li>
    <li><strong>Streaming Wi-Fi uploads:</strong> Multipart uploads write straight to <code>/var/mobile/Documents/K93Reader/</code> in 64 KB chunks.</li>
  </ul>
  <blockquote>
    <p>&#8220;Perfection is achieved, not when there is nothing more to add, but when there is nothing left to take away.&#8221; &mdash; Antoine de Saint-Exup&eacute;ry</p>
  </blockquote>
  <p>All reading progress, bookmarks, highlights, and per-book layout preferences live inside an atomic SQLite3 database so your exact character offset survives rotations, font changes, and app restarts.</p>
</body>
</html>
"""

    ch2 = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" lang="en">
<head>
  <meta charset="UTF-8"/>
  <title>2. Reading Gestures &amp; Tap Zones</title>
  <link rel="stylesheet" type="text/css" href="../styles/book.css"/>
</head>
<body>
  <h1>2. Reading Gestures &amp; Tap Zones</h1>
  <p>Inspired by KOReader, K93Reader replaces cluttered toolbars with intuitive full-screen gestures and clean tap zones across the 9.7-inch display.</p>
  <p><img src="../images/diagram.png" alt="K93Reader Tap Zones Diagram"/></p>
  <h2>Navigation &amp; Brightness Controls</h2>
  <ol>
    <li><strong>Left 25% tap:</strong> Turn to the previous page (reversed automatically in Manga RTL mode).</li>
    <li><strong>Right 25% tap:</strong> Advance to the next page smoothly.</li>
    <li><strong>Center 50% tap:</strong> Toggle the top navigation HUD and bottom reader settings bar.</li>
    <li><strong>Left-edge vertical drag:</strong> Slide your thumb up or down along the left bezel to adjust screen brightness in real time.</li>
  </ol>
  <h3>Footer Telemetry Bar</h3>
  <p>When enabled, the slim bottom status strip displays <code>Page X / Y (Z%) &middot; Chapter &middot; Clock &middot; Battery %</code> without distracting from long reading sessions.</p>
  <p>Four carefully calibrated color themes &mdash; <em>Day Paper</em>, <em>Warm Sepia</em>, <em>E-Ink High-Contrast</em>, and <em>Night Dark</em> &mdash; adapt typography and PDF LUT rendering to ambient lighting.</p>
</body>
</html>
"""

    ch3 = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" lang="en">
<head>
  <meta charset="UTF-8"/>
  <title>3. Typography, Entities &amp; Polish UTF-8</title>
  <link rel="stylesheet" type="text/css" href="../styles/book.css"/>
</head>
<body>
  <h1>3. Typography, Entities &amp; Polish UTF-8</h1>
  <p>A real e-book reader must handle international typography, UTF-8 multibyte glyphs, and named/numeric HTML entities flawlessly.</p>
  <h2>Polish Pangram Verification</h2>
  <p>Lowercase Polish pangram: <strong>zażółć gęślą jaźń</strong>.<br/>Uppercase Polish pangram: <em>ZAŻÓŁĆ GĘŚLĄ JAŹŃ</em>.</p>
  <p>Additional European diacritics: &uuml;ber, caf&eacute;, na&iuml;ve, El Ni&ntilde;o, p&#345;&#237;li&#353; &#382;lu&#357;ou&#269;k&#253; k&#367;&#328; &uacute;p&#283;l &#271;&aacute;belsk&eacute; &oacute;dy.</p>
  <h2>HTML Entities &amp; Escaping</h2>
  <p>Standard XML entities: <code>&lt;tag attr=&quot;val&quot;&gt;A &amp; B&#x2019;s&lt;/tag&gt;</code>.<br/>Typographic entities: em-dash (&mdash;), en-dash (&ndash;), ellipsis (&hellip;), copyright (&copy; 2026), non-breaking space (100&nbsp;%), numeric Polish &#261; (&#x0105;).</p>
  <h2>Code Block Example</h2>
  <pre><code>/* KOReader partialMD5 sampling offsets: 0, 1024, 4096, 16384, ... */
for (int i = -1; i &lt;= 10; i++) {
    uint64_t offset = (i &lt; 0) ? 0 : (1024ULL &lt;&lt; (2 * i));
    read_chunk_1024(fp, offset, &amp;md5_ctx);
}</code></pre>
</body>
</html>
"""

    ch4 = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" lang="en">
<head>
  <meta charset="UTF-8"/>
  <title>4. Wireless Transfer &amp; KOReader Sync</title>
  <link rel="stylesheet" type="text/css" href="../styles/book.css"/>
</head>
<body>
  <h1>4. Wireless Transfer &amp; KOReader Sync</h1>
  <p>Once installed, K93Reader never requires a USB cable. Tap the <strong>Wi-Fi Transfer</strong> button in the library toolbar to launch the built-in POSIX HTTP server on port <code>8080</code>.</p>
  <h2>Supported Wireless Workflows</h2>
  <ul>
    <li><strong>Web Upload UI:</strong> Open <code>http://&lt;iPad-IP&gt;:8080</code> from any desktop or phone browser to drag-and-drop EPUB, PDF, CBZ, Markdown, or TXT files directly onto the iPad.</li>
    <li><strong>OPDS 1.2 Catalogs:</strong> Browse Calibre-Web or local LAN OPDS Atom feeds and download books with one tap.</li>
    <li><strong>KOReader Progress Sync (kosync):</strong> Sync reading progress across devices using the exact partial-MD5 document hash algorithm.</li>
  </ul>
  <blockquote>
    <p>Tip: On PDFs with wide academic margins, enable <strong>Smart Auto-Margin-Crop</strong> or <strong>Odd/Even Crop</strong> to reclaim up to 40% more readable width on the 4:3 iPad 2 screen.</p>
  </blockquote>
  <p>Thank you for testing K93Reader. Happy reading &mdash; <em>zażółć gęślą jaźń</em>!</p>
</body>
</html>
"""

    out_path.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(out_path, "w") as zf:
        # OCF Spec: mimetype MUST be first, uncompressed, with no extra field
        mi = zipfile.ZipInfo("mimetype")
        mi.compress_type = zipfile.ZIP_STORED
        mi.extra = b""
        zf.writestr(mi, b"application/epub+zip")

        entries = [
            ("META-INF/container.xml", container_xml.encode("utf-8")),
            ("OEBPS/content.opf", content_opf.encode("utf-8")),
            ("OEBPS/toc.ncx", toc_ncx.encode("utf-8")),
            ("OEBPS/nav.xhtml", nav_xhtml.encode("utf-8")),
            ("OEBPS/styles/book.css", book_css.encode("utf-8")),
            ("OEBPS/images/cover.png", cover_png),
            ("OEBPS/images/diagram.png", diagram_png),
            ("OEBPS/chapters/ch01.xhtml", ch1.encode("utf-8")),
            ("OEBPS/chapters/ch02.xhtml", ch2.encode("utf-8")),
            ("OEBPS/chapters/ch03.xhtml", ch3.encode("utf-8")),
            ("OEBPS/chapters/ch04.xhtml", ch4.encode("utf-8")),
        ]
        for name, data in entries:
            zi = zipfile.ZipInfo(name, date_time=(2026, 12, 14, 12, 0, 0))
            zi.compress_type = zipfile.ZIP_DEFLATED
            zf.writestr(zi, data)


def pdf_escape(text: str) -> str:
    return text.replace("\\", "\\\\").replace("(", "\\(").replace(")", "\\)")


def generate_pdf(out_path: Path):
    """
    Generate a standards-compliant 4-page PDF 1.4 with:
      - MediaBox [0 0 612 792] (US Letter)
      - Wide white margins (>= 112pt left/right, 130pt top/bottom; odd/even alternating shift)
      - Crisp Type1 text + vector geometric diagrams inside the content box
      - Valid PDF Outlines (/Outlines TOC) pointing to all 4 pages
    """
    objects = []  # 1-indexed list of bytes

    def add_obj(body: bytes) -> int:
        objects.append(body)
        return len(objects)

    # Reserve object IDs:
    # 1: Catalog, 2: Pages, 3: Font Helv, 4: Font HelvBold, 5: Font Courier, 6: Outlines root
    for _ in range(6):
        objects.append(b"")

    page_specs = [
        (
            "1. Wide Margin Typography Test",
            140,  # left margin (odd page)
            500,  # right edge (112pt right margin)
            [
                "K93Reader Smart Auto-Margin-Crop Verification",
                "Page 1 (Odd Layout: 140pt left, 112pt right, 130pt top/bottom)",
                "",
                "Academic papers and scanned monographs frequently waste 40% to",
                "55% of every page on empty white margins. On a 9.7-inch 4:3",
                "iPad 2 display, cropping those margins enlarges body text",
                "dramatically without requiring awkward horizontal panning.",
                "",
                "Bounding Box Target: x in [140..500], y in [130..662].",
                "Outside this rectangle the page is 100% pure white.",
            ],
            "bars",
        ),
        (
            "2. Vector Geometry & Diagrams",
            112,  # left margin (even page - alternating gutter!)
            472,  # right edge (140pt right margin)
            [
                "Even-Page Alternating Gutter & Vector Crispness",
                "Page 2 (Even Layout: 112pt left, 140pt right, 130pt top/bottom)",
                "",
                "Books printed for binding shift text away from the spine.",
                "Odd/Even consistent auto-crop detects separate bounding boxes",
                "for odd and even spreads so consecutive pages stay visually",
                "aligned while filling the screen edge-to-edge.",
                "",
                "Below: crisp vector Bezier arcs, axes, and nested frames.",
            ],
            "geometry",
        ),
        (
            "3. Memory & Night LUT Pipeline",
            140,
            500,
            [
                "Strict 512 MB RAM Discipline & Night/Sepia LUT",
                "Page 3 (Odd Layout: 140pt left, 112pt right, 130pt top/bottom)",
                "",
                "CGPDFDocument renders vector paths cleanly at any zoom level.",
                "K93Reader pairs a 2-page LRU pre-render cache (< 25 MB peak)",
                "with a fast 8-bit RGBA lookup table for Warm Sepia and Night",
                "Dark inverted rendering during late-night reading.",
                "",
                "Below: schematic cache pipeline diagram.",
            ],
            "pipeline",
        ),
        (
            "4. Technical Specification Table",
            112,
            472,
            [
                "Target Hardware: Apple iPad 2 (iPad2,4 / K93aAP)",
                "Page 4 (Even Layout: 112pt left, 140pt right, 130pt top/bottom)",
                "",
                "CPU: Apple A5 (32nm dual-core Cortex-A9 armv7, 1.0 GHz)",
                "RAM: 512 MB LPDDR2 (Reader target peak RSS < 45 MB)",
                "Display: 9.7-inch IPS 1024x768 (132 ppi, 4:3 aspect ratio)",
                "OS: Untethered jailbroken iOS 8.4.1 (build 12H321)",
                "",
                "End of Smart Auto-Margin-Crop validation PDF.",
            ],
            "grid",
        ),
    ]

    page_obj_ids = []
    for idx, (title, x0, x1, lines, diagram_kind) in enumerate(page_specs, start=1):
        y0, y1 = 130, 662
        w = x1 - x0
        cmds = []
        # Subtle border framing the exact content box (makes visual crop check unmistakable!)
        cmds.append("q")
        cmds.append("0.18 0.25 0.36 RG 1.2 w")
        cmds.append(f"{x0} {y0} {w} {y1 - y0} re S")
        # Header bar inside content box
        cmds.append("0.14 0.24 0.38 rg")
        cmds.append(f"{x0} {y1 - 36} {w} 36 re f")
        cmds.append("1 1 1 rg")
        cmds.append(f"BT /F2 13 Tf {x0 + 14} {y1 - 23} Td ({pdf_escape(title)}) Tj ET")
        # Body text
        cmds.append("0.08 0.08 0.10 rg")
        ty = y1 - 62
        for line_i, line in enumerate(lines):
            font = "/F2 11 Tf" if line_i == 0 else "/F1 10 Tf"
            if line:
                cmds.append(f"BT {font} {x0 + 16} {ty} Td ({pdf_escape(line)}) Tj ET")
            ty -= 16

        # Vector diagram area inside [x0+18 .. x1-18, y0+40 .. y0+240]
        dx0 = x0 + 20
        dy0 = y0 + 48
        dw = w - 40
        dh = 190
        cmds.append("0.96 0.97 0.99 rg 0.55 0.62 0.72 RG 0.8 w")
        cmds.append(f"{dx0} {dy0} {dw} {dh} re B")

        if diagram_kind == "bars":
            # Vector bar chart comparing uncropped vs cropped width efficiency
            bars = [
                ("Raw Width", 0.58, (0.65, 0.72, 0.80)),
                ("Auto-Crop", 0.94, (0.16, 0.44, 0.72)),
                ("Odd/Even", 0.96, (0.18, 0.56, 0.42)),
                ("Fit-Width", 0.88, (0.78, 0.52, 0.18)),
            ]
            bw = 46
            gap = 24
            bx = dx0 + 30
            cmds.append("0.2 0.2 0.2 RG 1 w")
            cmds.append(f"{dx0 + 20} {dy0 + 32} m {dx0 + dw - 20} {dy0 + 32} l S")
            for label, frac, (r, g, b) in bars:
                bh = int(frac * 120)
                cmds.append(f"{r:.2f} {g:.2f} {b:.2f} rg")
                cmds.append(f"{bx} {dy0 + 32} {bw} {bh} re f")
                cmds.append("0.1 0.1 0.1 rg")
                cmds.append(f"BT /F3 8 Tf {bx} {dy0 + 18} Td ({pdf_escape(label)}) Tj ET")
                bx += bw + gap
        elif diagram_kind == "geometry":
            # Concentric Bezier circle + inscribed triangles + axes
            cx = dx0 + dw / 2.0
            cy = dy0 + dh / 2.0
            cmds.append("0.75 0.78 0.82 RG 0.6 w")
            cmds.append(f"{dx0 + 16} {cy:.1f} m {dx0 + dw - 16} {cy:.1f} l S")
            cmds.append(f"{cx:.1f} {dy0 + 14} m {cx:.1f} {dy0 + dh - 14} l S")
            for rad, col in [(68.0, "0.14 0.34 0.64"), (44.0, "0.76 0.42 0.14")]:
                k = rad * 0.55228475
                cmds.append(f"{col} RG 1.6 w")
                cmds.append(
                    f"{cx + rad:.1f} {cy:.1f} m "
                    f"{cx + rad:.1f} {cy + k:.1f} {cx + k:.1f} {cy + rad:.1f} {cx:.1f} {cy + rad:.1f} c "
                    f"{cx - k:.1f} {cy + rad:.1f} {cx - rad:.1f} {cy + k:.1f} {cx - rad:.1f} {cy:.1f} c "
                    f"{cx - rad:.1f} {cy - k:.1f} {cx - k:.1f} {cy - rad:.1f} {cx:.1f} {cy - rad:.1f} c "
                    f"{cx + k:.1f} {cy - rad:.1f} {cx + rad:.1f} {cy - k:.1f} {cx + rad:.1f} {cy:.1f} c S"
                )
            cmds.append("0.18 0.52 0.36 RG 1.2 w")
            cmds.append(
                f"{cx:.1f} {cy + 68:.1f} m {cx - 59:.1f} {cy - 34:.1f} l "
                f"{cx + 59:.1f} {cy - 34:.1f} l h S"
            )
        elif diagram_kind == "pipeline":
            boxes = [("CGPDF", dx0 + 16), ("CropBox", dx0 + 112), ("2-Pg LRU", dx0 + 208)]
            for label, bx in boxes:
                cmds.append("0.18 0.36 0.58 rg 0.10 0.20 0.35 RG 1.2 w")
                cmds.append(f"{bx} {dy0 + 68} 76 52 re B")
                cmds.append("1 1 1 rg")
                cmds.append(f"BT /F2 10 Tf {bx + 12} {dy0 + 90} Td ({label}) Tj ET")
            cmds.append("0.20 0.20 0.20 RG 1.5 w")
            cmds.append(f"{dx0 + 92} {dy0 + 94} m {dx0 + 112} {dy0 + 94} l S")
            cmds.append(f"{dx0 + 188} {dy0 + 94} m {dx0 + 208} {dy0 + 94} l S")
            cmds.append("0.12 0.12 0.15 rg")
            cmds.append(f"BT /F3 9 Tf {dx0 + 28} {dy0 + 30} Td (Peak PDF Cache Budget: < 25 MB) Tj ET")
        else:
            # Specification matrix grid
            cols = [dx0 + 14, dx0 + 110, dx0 + dw - 14]
            rows = [dy0 + 162, dy0 + 126, dy0 + 90, dy0 + 54, dy0 + 18]
            cmds.append("0.35 0.42 0.52 RG 0.8 w")
            for ry in rows:
                cmds.append(f"{cols[0]} {ry} m {cols[-1]} {ry} l S")
            for cx in cols:
                cmds.append(f"{cx} {rows[-1]} m {cx} {rows[0]} l S")
            specs = [
                ("Target", "armv7-apple-ios8.0 (32-bit Mach-O)"),
                ("Memory", "< 45 MB Peak RSS on 512 MB iPad 2"),
                ("Formats", "EPUB2/3, PDF, CBZ, Markdown, TXT"),
                ("Sync", "Wi-Fi HTTP 8080, OPDS 1.2, kosync"),
            ]
            cmds.append("0.10 0.12 0.16 rg")
            for i, (k, v) in enumerate(specs):
                ry = rows[i + 1] + 12
                cmds.append(f"BT /F2 9 Tf {cols[0] + 8} {ry} Td ({pdf_escape(k)}) Tj ET")
                cmds.append(f"BT /F1 9 Tf {cols[1] + 8} {ry} Td ({pdf_escape(v)}) Tj ET")

        # Footer inside content box
        cmds.append("0.35 0.38 0.44 rg")
        cmds.append(
            f"BT /F3 8 Tf {x0 + 16} {y0 + 16} Td (K93Reader Sample PDF  |  Page {idx} of {len(page_specs)}) Tj ET"
        )
        cmds.append("Q")

        stream_data = "\n".join(cmds).encode("ascii")
        content_id = add_obj(
            f"<< /Length {len(stream_data)} >>\nstream\n".encode("ascii")
            + stream_data
            + b"\nendstream"
        )
        page_id = add_obj(
            f"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] "
            f"/Resources << /Font << /F1 3 0 R /F2 4 0 R /F3 5 0 R >> >> "
            f"/Contents {content_id} 0 R >>".encode("ascii")
        )
        page_obj_ids.append((page_id, title))

    # Build Outline items
    outline_ids = [len(objects) + 1 + i for i in range(len(page_obj_ids))]
    for i, (page_id, title) in enumerate(page_obj_ids):
        parts = [
            f"/Title ({pdf_escape(title)})",
            "/Parent 6 0 R",
            f"/Dest [{page_id} 0 R /Fit]",
        ]
        if i > 0:
            parts.append(f"/Prev {outline_ids[i - 1]} 0 R")
        if i + 1 < len(page_obj_ids):
            parts.append(f"/Next {outline_ids[i + 1]} 0 R")
        oid = add_obj(("<< " + " ".join(parts) + " >>").encode("ascii"))
        assert oid == outline_ids[i]

    # Fill reserved objects 1..6
    objects[0] = b"<< /Type /Catalog /Pages 2 0 R /Outlines 6 0 R /PageMode /UseOutlines >>"
    kids = " ".join(f"{pid} 0 R" for pid, _ in page_obj_ids)
    objects[1] = f"<< /Type /Pages /Kids [{kids}] /Count {len(page_obj_ids)} >>".encode("ascii")
    objects[2] = b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"
    objects[3] = b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold >>"
    objects[4] = b"<< /Type /Font /Subtype /Type1 /BaseFont /Courier >>"
    objects[5] = (
        f"<< /Type /Outlines /First {outline_ids[0]} 0 R "
        f"/Last {outline_ids[-1]} 0 R /Count {len(outline_ids)} >>"
    ).encode("ascii")

    # Serialize PDF with exact xref byte offsets
    buf = io.BytesIO()
    buf.write(b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n")
    offsets = [0]
    for i, body in enumerate(objects, start=1):
        offsets.append(buf.tell())
        buf.write(f"{i} 0 obj\n".encode("ascii"))
        buf.write(body)
        buf.write(b"\nendobj\n")

    xref_pos = buf.tell()
    buf.write(f"xref\n0 {len(objects) + 1}\n".encode("ascii"))
    buf.write(b"0000000000 65535 f \n")
    for off in offsets[1:]:
        buf.write(f"{off:010d} 00000 n \n".encode("ascii"))

    buf.write(
        f"trailer\n<< /Size {len(objects) + 1} /Root 1 0 R >>\n"
        f"startxref\n{xref_pos}\n%%EOF\n".encode("ascii")
    )

    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_bytes(buf.getvalue())


def make_comic_page_png(page_num: int, total_pages: int = 12) -> bytes:
    """
    800x1100 comic page PNG with:
      - 80px pure white outer margins (tests CBZ auto-margin-crop!)
      - Crisp black panel borders & 3-panel comic layout
      - Distinct page color accent and HUGE crisp page number (1..12)
    """
    palettes = [
        ((232, 240, 250), (36, 76, 128)),
        ((250, 238, 224), (156, 78, 32)),
        ((232, 246, 236), (34, 108, 66)),
        ((246, 234, 246), (112, 46, 118)),
        ((248, 244, 224), (134, 102, 24)),
        ((232, 244, 246), (26, 98, 112)),
    ]
    tint, accent = palettes[(page_num - 1) % len(palettes)]

    c = Canvas(800, 1100, bg=(255, 255, 255))
    # Outer comic frame inside 80px white margin: x in [80..720], y in [80..1020]
    mx, my = 80, 80
    fw, fh = 640, 940
    c.fill_rect(mx, my, fw, fh, (248, 248, 246))
    c.stroke_rect(mx, my, fw, fh, 6, (20, 20, 24))

    # Top header panel
    c.fill_rect(mx + 18, my + 18, fw - 36, 110, accent)
    c.stroke_rect(mx + 18, my + 18, fw - 36, 110, 4, (20, 20, 24))
    c.draw_text_centered(my + 44, f"K93 COMIC  PAGE {page_num}", 5, (255, 255, 255))
    c.draw_text_centered(my + 92, f"NATURAL ORDER {page_num} / {total_pages}", 3, (236, 236, 240))

    # Middle hero panel with huge centered page numeral
    py1 = my + 146
    ph1 = 460
    c.fill_rect(mx + 18, py1, fw - 36, ph1, tint)
    c.stroke_rect(mx + 18, py1, fw - 36, ph1, 5, (20, 20, 24))
    # Subtle geometric sunburst stripes
    for s in range(0, fw - 44, 40):
        c.fill_rect(mx + 22 + s, py1 + 6, 12, ph1 - 12, (255, 255, 255))
    # Center badge
    c.fill_rect(mx + 170, py1 + 95, 300, 270, (255, 255, 255))
    c.stroke_rect(mx + 170, py1 + 95, 300, 270, 6, accent)
    num_str = str(page_num)
    scale = 24 if len(num_str) == 1 else 18
    c.draw_text_centered(py1 + 145, num_str, scale, accent)

    # Bottom 2-column comic panels
    py2 = py1 + ph1 + 18
    ph2 = my + fh - py2 - 18
    half_w = (fw - 36 - 16) // 2
    # Left panel (LTR marker)
    c.fill_rect(mx + 18, py2, half_w, ph2, (244, 242, 234))
    c.stroke_rect(mx + 18, py2, half_w, ph2, 4, (20, 20, 24))
    c.draw_text(mx + 42, py2 + 40, "PANEL A", 4, (28, 32, 40))
    c.draw_text(mx + 42, py2 + 100, f"FILE PAGE{page_num}", 3, accent)
    c.fill_rect(mx + 42, py2 + 155, half_w - 48, 22, accent)
    c.fill_rect(mx + 42, py2 + 195, half_w - 96, 16, (120, 128, 140))

    # Right panel (RTL manga indicator)
    rx = mx + 18 + half_w + 16
    c.fill_rect(rx, py2, half_w, ph2, tint)
    c.stroke_rect(rx, py2, half_w, ph2, 4, (20, 20, 24))
    c.draw_text(rx + 24, py2 + 40, "PANEL B", 4, (28, 32, 40))
    c.draw_text(rx + 24, py2 + 100, "LTR / RTL", 3, (64, 72, 84))
    # Progress bar along bottom right panel
    bar_w = half_w - 48
    fill_w = max(12, int(bar_w * page_num / total_pages))
    c.stroke_rect(rx + 24, py2 + 160, bar_w, 28, 3, (20, 20, 24))
    c.fill_rect(rx + 27, py2 + 163, fill_w - 6, 22, accent)

    return c.to_png_bytes()


def generate_cbz(out_path: Path):
    """
    Generate 12-page CBZ (`page1.png` .. `page12.png`), intentionally stored in
    scrambled ZIP order so natural numeric sorting (`page2.png` < `page10.png`)
    is genuinely exercised.
    """
    scrambled_order = [10, 2, 12, 1, 11, 3, 9, 4, 8, 5, 7, 6]
    out_path.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(out_path, "w") as zf:
        for page_num in scrambled_order:
            png_bytes = make_comic_page_png(page_num, total_pages=12)
            zi = zipfile.ZipInfo(f"page{page_num}.png", date_time=(2026, 12, 14, 12, 0, 0))
            zi.compress_type = zipfile.ZIP_DEFLATED
            zf.writestr(zi, png_bytes)


def generate_markdown(out_path: Path):
    md_content = """# K93Reader Technical Notes

> Lightweight, KOReader-inspired native reader for **Apple iPad 2 (`iPad2,4` / `K93aAP`)** on untethered iOS 8.4.1 (`12H321`).

---

## 1. Hardware & Memory Constraints

The iPad 2 ships with an Apple A5 dual-core 32-bit `armv7` SoC and **512 MB LPDDR2 RAM** shared across iOS daemons, SpringBoard, and the foreground app. K93Reader is built in pure Objective-C (ARC) and C99 with zero `UIWebView` overhead and targets **< 45 MB peak RSS**.

- **CoreText Pagination:** Direct `CTFramesetter` layout with instant reflow on font, margin, and orientation changes.
- **Smart PDF Auto-Margin-Crop:** Fast grayscale thumbnail scan trims blank academic margins (per-page and odd/even modes).
- **CBZ Downsampling:** `CGImageSource` thumbnail decoding prevents 20 MP comic bitmaps from spiking memory.
- **Streaming Wi-Fi Uploads:** POSIX C HTTP server streams `multipart/form-data` straight to disk in 64 KB chunks.

## 2. Supported Formats & Storage

All user books, cover thumbnails, and the SQLite3 library database reside on the spacious `/private/var` volume:

1. **Books root:** `/var/mobile/Documents/K93Reader/`
2. **Database:** `/var/mobile/Documents/K93Reader/library.sqlite`
3. **App bundle:** `/Applications/K93Reader.app` (kept well under 10 MB to preserve `/` free space)

### Example: KOReader `kosync` Partial-MD5

```c
/* Sample 1024-byte blocks at offsets 0, 1024, 4096, 16384, ... up to 4 MiB */
for (int i = -1; i <= 10; i++) {
    uint64_t off = (i < 0) ? 0 : (1024ULL << (2 * i));
    if (off >= file_size) break;
    /* feed min(1024, file_size - off) bytes into MD5 */
}
```

### Example: Wi-Fi Upload via `curl`

```sh
curl -F "file=@sample-guide.epub" http://<ipad-ip>:8080/upload
curl http://<ipad-ip>:8080/books
```

---

## 3. International & Polish UTF-8 Verification

K93Reader supports full UTF-8 rendering (with automatic Windows-1250 fallback for legacy plain-text files):

- Polish lowercase pangram: **zażółć gęślą jaźń**
- Polish uppercase pangram: *ZAŻÓŁĆ GĘŚLĄ JAŹŃ*
- European accents: über, café, naïve, résumé, příliš žluťoučký kůň

> "Good typography is invisible until it fails — clean kerning, generous leading, and crisp contrast make an old 1024x768 IPS tablet a joy to read for hours."

For additional documentation, visit [K93Reader Local Guide](http://127.0.0.1:8080/).
"""
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(md_content, encoding="utf-8")


def validate_outputs(out_dir: Path):
    # 1. Validate EPUB
    epub_path = out_dir / "sample-guide.epub"
    with zipfile.ZipFile(epub_path, "r") as zf:
        infos = zf.infolist()
        assert infos[0].filename == "mimetype", "EPUB first entry must be mimetype"
        assert infos[0].compress_type == zipfile.ZIP_STORED, "mimetype must be uncompressed"
        assert zf.read("mimetype") == b"application/epub+zip"
        # Parse core OCF/OPF/NCX/nav XML files strictly
        for xml_name in [
            "META-INF/container.xml",
            "OEBPS/content.opf",
            "OEBPS/toc.ncx",
            "OEBPS/nav.xhtml",
        ]:
            ET.fromstring(zf.read(xml_name))

        # Parse XHTML chapters strictly after resolving valid HTML4/5 named entities
        xml_predef = {"amp", "lt", "gt", "quot", "apos"}

        def resolve_html_named_entity(match):
            name = match.group(1)
            if name in xml_predef:
                return match.group(0)
            cp = html.entities.name2codepoint.get(name)
            assert cp is not None, f"Unknown HTML named entity: &{name};"
            return f"&#{cp};"

        for ch_name in [
            "OEBPS/chapters/ch01.xhtml",
            "OEBPS/chapters/ch02.xhtml",
            "OEBPS/chapters/ch03.xhtml",
            "OEBPS/chapters/ch04.xhtml",
        ]:
            raw_xhtml = zf.read(ch_name).decode("utf-8")
            xml_norm = re.sub(r"&([A-Za-z][A-Za-z0-9]+);", resolve_html_named_entity, raw_xhtml)
            ET.fromstring(xml_norm.encode("utf-8"))

        ch3_text = zf.read("OEBPS/chapters/ch03.xhtml").decode("utf-8")
        assert "zażółć gęślą jaźń" in ch3_text
        assert "&mdash;" in ch3_text and "&#x2019;" in ch3_text and "&#261;" in ch3_text
        assert zf.read("OEBPS/images/cover.png").startswith(b"\x89PNG\r\n\x1a\n")
        assert zf.read("OEBPS/images/diagram.png").startswith(b"\x89PNG\r\n\x1a\n")

    # 2. Validate PDF
    pdf_path = out_dir / "sample-margins.pdf"
    pdf_bytes = pdf_path.read_bytes()
    assert pdf_bytes.startswith(b"%PDF-1.4\n")
    assert b"/Outlines 6 0 R" in pdf_bytes
    assert b"/Count 4" in pdf_bytes
    assert b"%%EOF\n" in pdf_bytes
    # Verify xref offsets point to actual "N 0 obj"
    xref_idx = pdf_bytes.rindex(b"\nxref\n") + 1
    xref_lines = pdf_bytes[xref_idx:].splitlines()[2:]
    for obj_num, line in enumerate(xref_lines, start=0):
        if line.startswith(b"trailer"):
            break
        parts = line.split()
        if parts[2] == b"n":
            off = int(parts[0])
            expected_hdr = f"{obj_num} 0 obj".encode("ascii")
            assert pdf_bytes[off : off + len(expected_hdr)] == expected_hdr, (
                f"Bad xref offset for obj {obj_num}"
            )

    # 3. Validate CBZ
    cbz_path = out_dir / "sample-comic.cbz"
    with zipfile.ZipFile(cbz_path, "r") as zf:
        names = zf.namelist()
        assert len(names) == 12
        assert set(names) == {f"page{i}.png" for i in range(1, 13)}
        assert names[0] != "page1.png", "CBZ should be scrambled to verify natural sort"
        for name in names:
            data = zf.read(name)
            assert data.startswith(b"\x89PNG\r\n\x1a\n")

    # 4. Validate Markdown
    md_path = out_dir / "sample-notes.md"
    md_text = md_path.read_text(encoding="utf-8")
    assert "zażółć gęślą jaźń" in md_text
    assert "```c" in md_text

    print(f"All 4 sample books generated and validated in {out_dir}:")
    for p in sorted(out_dir.iterdir()):
        print(f"  {p.name:24s} {p.stat().st_size:>10,d} bytes")


def main():
    parser = argparse.ArgumentParser(description="Generate K93Reader sample books")
    parser.add_argument("--out-dir", type=Path, default=DEFAULT_OUT_DIR)
    args = parser.parse_args()

    out_dir: Path = args.out_dir
    out_dir.mkdir(parents=True, exist_ok=True)

    generate_epub(out_dir / "sample-guide.epub")
    generate_pdf(out_dir / "sample-margins.pdf")
    generate_cbz(out_dir / "sample-comic.cbz")
    generate_markdown(out_dir / "sample-notes.md")
    validate_outputs(out_dir)


if __name__ == "__main__":
    main()
