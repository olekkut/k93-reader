#!/usr/bin/env python3
"""
Synthetic copyright-free test fixture generator for K93Reader v0.2.0 host tests.

Generates temporary fixtures in a caller-supplied directory covering:
  - FB2 (UTF-8 + Windows-1251 Cyrillic + base64 PNG cover) and FB2.ZIP
  - MOBI (uncompressed, PalmDOC LZ77 + EXTH + extra_data_flags, HuffCDIC, and DRM-encrypted)
  - RTF (Windows-1251 + \\uN signed 16-bit + \\uc2 + \\info + 2.5 MB \\pict skip stress test)
  - HTML (UTF-8 + multiline Windows-1251 meta charset + script/style strip)
  - DOCX (docProps/core.xml + word/document.xml with headings, bold/italic, Polish + Russian)
  - Raw text encoding samples (UTF-8 BOM, UTF-16LE/BE, Win1251, KOI8-R, Win1250, Win1252)

NEVER reads or embeds any private copyrighted books.
"""

import base64
import struct
import zipfile
import zlib
from pathlib import Path

# Minimal valid 2x2 RGB PNG (generated deterministically via zlib)
def make_tiny_png(r=0x30, g=0x60, b=0x90) -> bytes:
    def chunk(tag: bytes, data: bytes) -> bytes:
        crc = zlib.crc32(tag + data) & 0xFFFFFFFF
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", crc)

    w, h = 4, 4
    ihdr = struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)
    raw = b"".join(b"\x00" + bytes([r, g, b]) * w for _ in range(h))
    idat = zlib.compress(raw)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", idat) + chunk(b"IEND", b"")


def palmdoc_compress(data: bytes) -> bytes:
    """Simple valid PalmDOC LZ77 compressor (literal + backreference + space+char)."""
    out = bytearray()
    n = len(data)
    i = 0
    while i < n:
        # Try backreference in window [max(0, i-2047), i), length 3..10
        best_dist = 0
        best_len = 0
        win_start = max(0, i - 2047)
        max_len = min(10, n - i)
        if max_len >= 3:
            # Search backwards for a quick match
            pos = data.rfind(data[i : i + 3], win_start, i)
            if pos != -1:
                mlen = 3
                while mlen < max_len and data[pos + mlen] == data[i + mlen]:
                    mlen += 1
                best_dist = i - pos
                best_len = mlen
        if best_len >= 3:
            code = 0x8000 | ((best_dist & 0x7FF) << 3) | ((best_len - 3) & 0x7)
            out.append((code >> 8) & 0xFF)
            out.append(code & 0xFF)
            i += best_len
            continue
        b = data[i]
        # Space + printable ASCII [0x40..0x7F]
        if b == 0x20 and i + 1 < n and 0x40 <= data[i + 1] <= 0x7F:
            out.append(data[i + 1] | 0x80)
            i += 2
            continue
        # Printable single literal [0x09..0x7F] or 0x00
        if b == 0x00 or (0x09 <= b <= 0x7F):
            out.append(b)
            i += 1
            continue
        # Byte sequence literal (1..8 raw bytes)
        lit = bytearray()
        while i < n and len(lit) < 8:
            c = data[i]
            if c == 0x00 or (0x09 <= c <= 0x7F):
                break
            lit.append(c)
            i += 1
        out.append(len(lit))
        out.extend(lit)
    return bytes(out)


def _build_pdb(name: bytes, records: list[bytes]) -> bytes:
    """Build a valid PalmDB (.mobi/.prc) container."""
    rec_count = len(records)
    header = bytearray(78)
    header[0 : min(31, len(name))] = name[:31]
    struct.pack_into(">H", header, 32, 0)  # attributes
    struct.pack_into(">H", header, 34, 0)  # version
    struct.pack_into(">I", header, 36, 0x65000000)  # creation date
    struct.pack_into(">I", header, 40, 0x65000000)  # mod date
    header[60:64] = b"BOOK"
    header[64:68] = b"MOBI"
    struct.pack_into(">H", header, 76, rec_count)

    # Record list: 8 bytes each + 2 zero pad bytes
    offset = 78 + rec_count * 8 + 2
    rec_list = bytearray()
    for idx, rec in enumerate(records):
        rec_list.extend(struct.pack(">IB3s", offset, 0, idx.to_bytes(3, "big")))
        offset += len(rec)
    rec_list.extend(b"\x00\x00")
    return bytes(header) + bytes(rec_list) + b"".join(records)


def _build_exth(items: list[tuple[int, bytes]]) -> bytes:
    body = bytearray()
    for rec_type, val in items:
        rec_len = 8 + len(val)
        body.extend(struct.pack(">II", rec_type, rec_len))
        body.extend(val)
    total_len = 12 + len(body)
    pad = (4 - (total_len % 4)) % 4
    exth = bytearray(b"EXTH")
    exth.extend(struct.pack(">II", total_len, len(items)))
    exth.extend(body)
    exth.extend(b"\x00" * pad)
    return bytes(exth)


def _build_mobi_record0(
    compression: int,
    text_len: int,
    text_rec_count: int,
    encryption: int,
    encoding: int,
    full_name: bytes,
    first_image_index: int,
    exth_items: list[tuple[int, bytes]],
    huff_rec_offset: int = 0,
    huff_rec_count: int = 0,
    extra_data_flags: int = 0,
) -> bytes:
    palmdoc = struct.pack(
        ">HHIIHHH",
        compression,
        0,
        text_len,
        0,  # placeholder replaced below
        4096,
        encryption,
        0,
    )
    # Correct PalmDOC 16-byte layout: comp(H), unused(H), text_len(I), rec_count(H), rec_size(H), enc(H), unk(H)
    palmdoc = struct.pack(">HHIHHHH", compression, 0, text_len, text_rec_count, 4096, encryption, 0)

    mobi_len = 232
    mobi = bytearray(mobi_len)
    mobi[0:4] = b"MOBI"
    struct.pack_into(">I", mobi, 4, mobi_len)
    struct.pack_into(">I", mobi, 8, 2)  # mobi type = Mobipocket Book
    struct.pack_into(">I", mobi, 12, encoding)
    struct.pack_into(">I", mobi, 16, 0x12345678)  # uid
    struct.pack_into(">I", mobi, 20, 6)  # file version
    # Record 0 offsets minus 16-byte PalmDOC header:
    # 0x50 (0x40): first non-book index
    struct.pack_into(">I", mobi, 0x50 - 16, text_rec_count + 1)
    # 0x54 (0x44): full_name_offset (set after EXTH)
    # 0x58 (0x48): full_name_length
    struct.pack_into(">I", mobi, 0x58 - 16, len(full_name))
    # 0x5C (0x4C): locale
    struct.pack_into(">I", mobi, 0x5C - 16, 0x09)  # English locale
    # 0x6C (0x5C): first_image_index
    struct.pack_into(">I", mobi, 0x6C - 16, first_image_index)
    # 0x70 (0x60): huff_record_offset, 0x74 (0x64): huff_record_count
    struct.pack_into(">I", mobi, 0x70 - 16, huff_rec_offset)
    struct.pack_into(">I", mobi, 0x74 - 16, huff_rec_count)
    exth_bytes = _build_exth(exth_items) if exth_items else b""
    if exth_bytes:
        # 0x80 (0x70): EXTH flags (0x40 = EXTH present)
        struct.pack_into(">I", mobi, 0x80 - 16, 0x40)
    # 0xF2 (0xE2): extra_data_flags (uint16)
    struct.pack_into(">H", mobi, 0xF2 - 16, extra_data_flags)

    full_name_offset = 16 + mobi_len + len(exth_bytes)
    struct.pack_into(">I", mobi, 0x54 - 16, full_name_offset)
    return palmdoc + bytes(mobi) + exth_bytes + full_name + b"\x00\x00"


def build_palmdoc_mobi(out_path: Path, extra_flags: bool = True) -> None:
    html = (
        "<html><head><title>Synthetic PalmDOC Book</title></head><body>"
        "<h1>Глава 1. Начало пути</h1>"
        "<p>Привет, мир! Это синтетическая книга в формате MOBI с русским текстом "
        "и польской фразой zażółć gęślą jaźń. Повторяющийся фрагмент для сжатия LZ77: "
        "Книга читается легко, книга читается быстро, книга читается четко!</p>"
        "<mbp:pagebreak/>"
        "<h2>Глава 2. Продолжение</h2>"
        "<p>Вторая глава содержит достаточно текста для проверки переходов и разбиения "
        "на главы. Повторяющийся фрагмент для сжатия LZ77: книга читается четко!</p>"
        "</body></html>"
    ).encode("utf-8")

    # Split into 2 uncompressed 4096-byte (or smaller) chunks so we test multi-record + trailing flags
    mid = len(html) // 2
    # Ensure mid is on a UTF-8 boundary
    while mid < len(html) and (html[mid] & 0xC0) == 0x80:
        mid += 1
    chunks = [html[:mid], html[mid:]]

    text_records = []
    for idx, ch in enumerate(chunks):
        comp = palmdoc_compress(ch)
        if extra_flags:
            # Bit 0 (multibyte overlap) + Bit 1 (trailing entry):
            # Format: trailing entries in reverse order of bits from MSB down to bit 0:
            # First bit 1 entry: 3 bytes payload + varint size 4 (0x84 = final byte with len 4)
            # Then bit 0 multibyte overlap: 1 trailing byte 0x00 (count = (byte & 3) + 1 = 1 -> just that byte)
            comp = comp + b"\xAA\xBB\xCC\x84" + b"\x00"
        text_records.append(comp)

    cover_png = make_tiny_png(0xC0, 0x40, 0x20)
    first_image_index = 1 + len(text_records)
    exth = [
        (100, "Иван Тестовый".encode("utf-8")),
        (503, "Синтетический PalmDOC".encode("utf-8")),
        (201, struct.pack(">I", 0)),  # cover offset 0 -> first_image_index
        (524, b"ru"),
    ]
    rec0 = _build_mobi_record0(
        compression=2,
        text_len=len(html),
        text_rec_count=len(text_records),
        encryption=0,
        encoding=65001,
        full_name="Синтетический PalmDOC".encode("utf-8"),
        first_image_index=first_image_index,
        exth_items=exth,
        extra_data_flags=0x03 if extra_flags else 0,
    )
    pdb = _build_pdb(b"SynthPalmDOC", [rec0] + text_records + [cover_png])
    out_path.write_bytes(pdb)


def build_huffcdic_mobi(out_path: Path) -> None:
    """
    Build a genuine valid HuffCDIC (compression=17480) MOBI with HUFF + CDIC records!

    Uses fixed 8-bit Huffman codes (codelen=8, term=1) for all 256 indices in CDIC:
    - Indices 0..255 map to 1-byte slices (bytes 0..255) except index 254 which is a
      non-terminal recursive slice expanding to two bytes ("OK") to exercise slice recursion!
    """
    # Plain UTF-8 payload containing Cyrillic + "OK" (encoded via recursive slice 254!)
    plain_a = "<html><body><h1>HuffCDIC Test</h1><p>Кириллица и тест: ".encode("utf-8")
    plain_b = " — работает отлично!</p></body></html>".encode("utf-8")
    expected_plain = plain_a + b"OK" + plain_b

    # Build HUFF record:
    # Header (24 bytes): "HUFF", header_len=24, cache_offset=24, base_offset=24+256*4=1048
    # dict1 (256 * uint32): for every byte b in 0..255:
    #   codelen = 8, term = 1 (0x80), maxcode = b  => v = (b << 8) | 0x80 | 8
    # dict2 (64 * uint32): 32 pairs of (mincode, maxcode) for lengths 1..32:
    #   For len 1..7: mincode=0xFFFFFFFF, maxcode=0
    #   For len 8:    mincode=0, maxcode=0xFF
    #   For len 9..32: mincode=0xFFFFFFFF, maxcode=0
    # Note: In Mobipocket HuffCDIC, code = (bits >> (32 - codelen)) is compared against
    # maxcode[codelen] shifted, or dict1 fast path hits directly when term=1!
    # We fill both dict1 (fast path) AND dict2 (fallback path) consistently!
    dict1 = bytearray()
    for b in range(256):
        # Standard MOBI HUFF dict1 entry:
        #   codelen = v & 0x1F
        #   term    = v & 0x80
        #   maxcode = v >> 8
        # When term != 0, symbol index = maxcode - (bits >> (32 - codelen))?
        # Wait! Standard Mobipocket HuffCDIC formula (Calibre / KindleUnpack / libmobi):
        #   t1 = dict1[bits >> 24]
        #   codelen = t1 & 0x1F
        #   maxcode = t1 >> 8
        #   if (!(t1 & 0x80)):
        #       while (code < mincode[codelen]) codelen++
        #       maxcode = maxcode[codelen]
        #   index = maxcode - (bits >> (32 - codelen))
        # Look at that subtraction: index = maxcode - code!
        # If codelen=8 and code=b, then setting maxcode = 255 gives index = 255 - b!
        # OR setting maxcode = b*2 gives index = b! Wait: maxcode is only 24-bit, so
        # for EVERY b in 0..255, setting maxcode = 255 maps input byte b -> CDIC index (255 - b)!
        # Let's double check with dict2:
        #   mincode[8] = 0 << (32 - 8) = 0
        #   maxcode[8] = ((255 + 1) << (32 - 8)) - 1 = 0xFFFFFFFF (or unshifted 255)
        #   index = 255 - code -> for code = 255 - sym, index = sym!
        # That's 100% consistent with BOTH Calibre, KindleUnpack, and libmobi!
        v = (255 << 8) | 0x80 | 8
        dict1.extend(struct.pack("<I", v))

    dict2 = bytearray()
    # In MOBI HUFF, dict1 and dict2 are little-endian uint32 arrays (per Mobipocket spec / libmobi)
    for k in range(1, 33):
        if k < 8:
            dict2.extend(struct.pack("<II", 0xFFFFFFFF, 0))
        elif k == 8:
            dict2.extend(struct.pack("<II", 0, 255))
        else:
            dict2.extend(struct.pack("<II", 0, 0xFFFFFFFF))

    huff_rec = (
        b"HUFF"
        + struct.pack(">IIIII", 24, 24, 24 + len(dict1), 0, 0)
        + bytes(dict1)
        + bytes(dict2)
    )

    # Build CDIC record:
    # Header (16 bytes): "CDIC", header_len=16, phrases_count=256, code_bits=8 (2^8=256 entries per CDIC)
    # Offset table: 256 * uint16 offsets relative to byte 16 of CDIC record.
    # Each entry at offset: uint16 blen where:
    #   length = blen & 0x7FFF
    #   flag   = blen & 0x8000 (1 = terminal raw bytes, 0 = recursive compressed bytes!)
    # Let's make index 0..253 -> terminal 1-byte slice bytes([idx]),
    # index 254 -> NON-TERMINAL recursive slice encoding b"OK" (i.e. bytes([255-ord('O'), 255-ord('K')])),
    # index 255 -> terminal 1-byte slice bytes([255]).
    # Wait: to keep bytes 0..255 all representable even if byte 254 appears, we won't put byte 254 in plain_a/plain_b
    # (UTF-8 never contains 0xFE = 254 anyway!). That's SO clean!
    entries_data = bytearray()
    offsets = []
    base_data_off = 256 * 2  # right after the 256 uint16 offsets (relative to byte 16)
    for idx in range(256):
        offsets.append(base_data_off + len(entries_data))
        if idx == 254:
            # Non-terminal recursive slice (flag=0, length=2): encodes 'O', 'K' as (255 - byte)
            payload = bytes([255 - ord("O"), 255 - ord("K")])
            entries_data.extend(struct.pack(">H", len(payload)))  # bit 15 = 0 -> recurse!
            entries_data.extend(payload)
        else:
            # Terminal 1-byte slice (flag=0x8000, length=1)
            entries_data.extend(struct.pack(">H", 0x8000 | 1))
            entries_data.append(idx)

    cdic_rec = (
        b"CDIC"
        + struct.pack(">III", 16, 256, 8)
        + b"".join(struct.pack(">H", o) for o in offsets)
        + bytes(entries_data)
    )

    # Encode expected_plain: each byte b -> (255 - b), and "OK" -> (255 - 254) = 1
    encoded = bytes(255 - b for b in plain_a) + bytes([255 - 254]) + bytes(255 - b for b in plain_b)

    # PDB layout:
    # Record 0: MOBI header
    # Record 1: compressed text record
    # Record 2: HUFF
    # Record 3: CDIC
    exth = [
        (100, "Huff Author".encode("utf-8")),
        (503, "HuffCDIC Synthetic Book".encode("utf-8")),
    ]
    rec0 = _build_mobi_record0(
        compression=17480,
        text_len=len(expected_plain),
        text_rec_count=1,
        encryption=0,
        encoding=65001,
        full_name=b"HuffCDIC Synthetic Book",
        first_image_index=0xFFFFFFFF,
        exth_items=exth,
        huff_rec_offset=2,
        huff_rec_count=2,
        extra_data_flags=0,
    )
    pdb = _build_pdb(b"SynthHuffCDIC", [rec0, encoded, huff_rec, cdic_rec])
    out_path.write_bytes(pdb)


def build_drm_mobi(out_path: Path) -> None:
    rec0 = _build_mobi_record0(
        compression=2,
        text_len=100,
        text_rec_count=1,
        encryption=2,  # Mobipocket DRM
        encoding=65001,
        full_name=b"Encrypted Book",
        first_image_index=0xFFFFFFFF,
        exth_items=[],
    )
    pdb = _build_pdb(b"SynthDRM", [rec0, b"\x00" * 64])
    out_path.write_bytes(pdb)


def build_fb2_fixtures(out_dir: Path) -> dict[str, Path]:
    cover_b64 = base64.b64encode(make_tiny_png(0x20, 0x80, 0x40)).decode("ascii")
    fb2_utf8_xml = f"""<?xml version="1.0" encoding="UTF-8"?>
<FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0" xmlns:l="http://www.w3.org/1999/xlink">
  <description>
    <title-info>
      <author><first-name>Анна</first-name><last-name>Тестовая</last-name></author>
      <book-title>Синтетическая Книга FB2</book-title>
      <lang>ru</lang>
      <coverpage><image l:href="#cover.png"/></coverpage>
    </title-info>
  </description>
  <body>
    <section>
      <title><p>Глава 1. Введение</p></title>
      <epigraph><p>Эпиграф &mdash; проверка сущностей &#x00AB;кавычки&#x00BB;.</p></epigraph>
      <p>Обычный абзац с <strong>жирным</strong> и <emphasis>курсивным</emphasis> текстом. Польский тест: zażółć gęślą jaźń.</p>
      <poem><stanza><v>Строка первая стиха,</v><v>Строка вторая тиха.</v></stanza></poem>
      <empty-line/>
      <image l:href="#cover.png"/>
    </section>
    <section>
      <title><p>Глава 2. Финал</p></title>
      <p>Второй раздел для проверки оглавления и разбиения глав.</p>
    </section>
  </body>
  <binary id="cover.png" content-type="image/png">{cover_b64}</binary>
</FictionBook>
"""
    p_utf8 = out_dir / "synth_utf8.fb2"
    p_utf8.write_text(fb2_utf8_xml, encoding="utf-8")

    fb2_win1251_xml = """<?xml version="1.0" encoding="Windows-1251"?>
<FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0" xmlns:l="http://www.w3.org/1999/xlink">
  <description>
    <title-info>
      <author><first-name>Борис</first-name><last-name>Кириллин</last-name></author>
      <book-title>Книга в кодировке Win1251</book-title>
      <lang>ru</lang>
    </title-info>
  </description>
  <body>
    <section>
      <title><p>Часть первая</p></title>
      <p>Съешь ещё этих мягких французских булок, да выпей чаю.</p>
    </section>
  </body>
</FictionBook>
"""
    p_win1251 = out_dir / "synth_win1251.fb2"
    p_win1251.write_bytes(fb2_win1251_xml.encode("cp1251"))

    p_zip = out_dir / "synth_book.fb2.zip"
    with zipfile.ZipFile(p_zip, "w", compression=zipfile.ZIP_DEFLATED) as z:
        z.writestr("inner_story.fb2", fb2_utf8_xml.encode("utf-8"))

    return {"fb2_utf8": p_utf8, "fb2_win1251": p_win1251, "fb2_zip": p_zip}


def build_rtf_fixture(out_path: Path, pict_mb: float = 2.5) -> None:
    """Build a Win1251 RTF with \\info, \\fonttbl, \\uN (pos+neg) + \\uc2, and a huge \\pict blob."""
    def rtf_cp1251_hex(s: str) -> str:
        raw = s.encode("cp1251")
        return "".join(f"\\'{b:02x}" if b >= 0x80 else chr(b) for b in raw)

    title_rtf = rtf_cp1251_hex("Синтетический RTF")
    author_rtf = rtf_cp1251_hex("Автор Стриминга")
    body_para1 = rtf_cp1251_hex("Привет, мир! Проверка кириллицы в Windows-1251.")
    body_para2 = rtf_cp1251_hex("Второй абзац после гигантской картинки.")

    # Signed 16-bit Unicode tests:
    #   \u1046? -> U+0416 'Ж' (positive, uc1 fallback '?')
    #   \uc2\u-260?? -> 65536 - 260 = 65276 = U+FEFC? Let's use U+2014 (em-dash = 8212) and
    #   negative signed 16-bit: e.g. U+FF21 (fullwidth 'A' = 65313 -> -223) with 2 fallback chars 'AB'
    #   and verify 'AB' are skipped while 'END' immediately after is kept!
    pict_hex_len = int(pict_mb * 1024 * 1024)
    pict_line = ("DEADBEEFCAFEBABE" * 8 + "\n")
    pict_reps = max(1, pict_hex_len // len(pict_line))

    with out_path.open("wb") as fp:
        fp.write(
            (
                "{\\rtf1\\ansi\\ansicpg1251\\deff0"
                "{\\fonttbl{\\f0\\froman\\fcharset204 Times New Roman;}}"
                "{\\colortbl;\\red0\\green0\\blue0;}"
                "{\\stylesheet{\\s0 Normal;}}"
                f"{{\\info{{\\title {title_rtf}}}{{\\author {author_rtf}}}}}"
                "{\\*\\generator SyntheticRTF 1.0;}"
                f"\\pard\\b\\fs32 {title_rtf}\\b0\\fs24\\par\n"
                f"\\pard {body_para1} \\i italic\\i0 \\emdash \\u1046? {{\\uc2\\u-223ABEND}}\\par\n"
                "{\\pict\\pngblip\\picw100\\pich100\n"
            ).encode("ascii")
        )
        chunk = (pict_line * 256).encode("ascii")
        remaining = pict_reps
        while remaining > 0:
            take = min(remaining, 256)
            if take == 256:
                fp.write(chunk)
            else:
                fp.write((pict_line * take).encode("ascii"))
            remaining -= take
        fp.write(f"}}\n\\pard {body_para2}\\par\n}}".encode("ascii"))


def build_html_fixtures(out_dir: Path) -> dict[str, Path]:
    p_utf8 = out_dir / "synth_utf8.html"
    p_utf8.write_text(
        """<!DOCTYPE html>
<html>
<head>
  <meta charset="utf-8">
  <title>Synthetic HTML Guide</title>
  <style>body { color: red; }</style>
  <script>alert("SHOULD_NOT_APPEAR");</script>
</head>
<body>
  <h1>Section One</h1>
  <p>Hello &mdash; &laquo;world&raquo; &amp; Polish zażółć gęślą jaźń.</p>
  <ul><li>First item</li><li>Second item</li></ul>
  <pre><code>int x = 42;</code></pre>
</body>
</html>
""",
        encoding="utf-8",
    )

    p_win1251 = out_dir / "synth_win1251.html"
    html_1251 = """<!DOCTYPE HTML PUBLIC "-//W3C//DTD HTML 4.01 Transitional//EN">
<html>
<head>
  <meta content="text/html; charset=windows-1251"
 http-equiv="content-type">
  <title>Тест Win1251 HTML</title>
</head>
<body>
  <h1>Заголовок документа</h1>
  <p>Это текст в кодировке Windows-1251 с многострочным тегом meta.</p>
</body>
</html>
"""
    p_win1251.write_bytes(html_1251.encode("cp1251"))
    return {"html_utf8": p_utf8, "html_win1251": p_win1251}


def build_docx_fixture(out_path: Path) -> None:
    content_types = """<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
  <Default Extension="xml" ContentType="application/xml"/>
  <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
  <Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/>
</Types>"""
    rels = """<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
  <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties" Target="docProps/core.xml"/>
</Relationships>"""
    core_xml = """<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties"
  xmlns:dc="http://purl.org/dc/elements/1.1/">
  <dc:title>Synthetic DOCX Specification</dc:title>
  <dc:creator>K93 Test Author</dc:creator>
  <dc:language>en-US</dc:language>
</cp:coreProperties>"""
    doc_xml = """<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
  <w:body>
    <w:p>
      <w:pPr><w:pStyle w:val="Heading1"/></w:pPr>
      <w:r><w:t>Chapter 1: Architecture</w:t></w:r>
    </w:p>
    <w:p>
      <w:r><w:t xml:space="preserve">Regular text with </w:t></w:r>
      <w:r><w:rPr><w:b/></w:rPr><w:t>bold</w:t></w:r>
      <w:r><w:t xml:space="preserve"> and </w:t></w:r>
      <w:r><w:rPr><w:i/></w:rPr><w:t>italic</w:t></w:r>
      <w:r><w:t xml:space="preserve"> — Polish zażółć gęślą jaźń &amp; Russian Привет!</w:t></w:r>
    </w:p>
    <w:p>
      <w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="1"/></w:numPr></w:pPr>
      <w:r><w:t>Bullet item</w:t><w:tab/><w:t>after tab</w:t><w:br/><w:t>second line</w:t></w:r>
    </w:p>
    <w:p>
      <w:pPr><w:pStyle w:val="Heading2"/></w:pPr>
      <w:r><w:t>Section 1.1: Details</w:t></w:r>
    </w:p>
  </w:body>
</w:document>"""

    with zipfile.ZipFile(out_path, "w", compression=zipfile.ZIP_DEFLATED) as z:
        z.writestr("[Content_Types].xml", content_types.encode("utf-8"))
        z.writestr("_rels/.rels", rels.encode("utf-8"))
        z.writestr("docProps/core.xml", core_xml.encode("utf-8"))
        z.writestr("word/document.xml", doc_xml.encode("utf-8"))


def generate_all(out_dir: Path) -> dict[str, Path]:
    out_dir.mkdir(parents=True, exist_ok=True)
    res: dict[str, Path] = {}
    res.update(build_fb2_fixtures(out_dir))
    res.update(build_html_fixtures(out_dir))

    p_mobi_pd = out_dir / "synth_palmdoc.mobi"
    build_palmdoc_mobi(p_mobi_pd, extra_flags=True)
    res["mobi_palmdoc"] = p_mobi_pd

    p_mobi_huff = out_dir / "synth_huffcdic.mobi"
    build_huffcdic_mobi(p_mobi_huff)
    res["mobi_huffcdic"] = p_mobi_huff

    p_mobi_drm = out_dir / "synth_drm.mobi"
    build_drm_mobi(p_mobi_drm)
    res["mobi_drm"] = p_mobi_drm

    p_rtf = out_dir / "synth_win1251_pict.rtf"
    build_rtf_fixture(p_rtf, pict_mb=2.5)
    res["rtf_win1251_pict"] = p_rtf

    p_docx = out_dir / "synth_spec.docx"
    build_docx_fixture(p_docx)
    res["docx"] = p_docx

    return res


if __name__ == "__main__":
    import tempfile

    with tempfile.TemporaryDirectory(prefix="k93-synth-check-") as td:
        paths = generate_all(Path(td))
        for k, v in sorted(paths.items()):
            print(f"{k:18s} {v.stat().st_size:10d} B  {v.name}")
