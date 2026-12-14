# K93Reader — Native KOReader-Style E-Book Reader for iOS 8.4.1 (`armv7` / iPad 2)

A fast, ultra-lean, **native Objective-C / C99 UIKit** e-book, PDF, DjVu, and comic reader engineered specifically for 32-bit **Apple A5 / 512 MB RAM** devices (built and hardware-verified on **Apple iPad 2 Mid 2012, `iPad2,4` / `K93aAP`, untethered jailbroken iOS 8.4.1**) — with **zero `UIWebView`**, **zero Swift runtime bloat**, **razor-sharp `CATiledLayer` zoom**, **10 document formats**, and **native TLS 1.3** via embedded Mbed TLS 3.6.8.

> **Hardware-Verified Footprint (`iPad2,4`, iOS 8.4.1, 512 MB RAM):**
> - Installable `.deb` package: **`940 KB`** (`~1.9 MB` installed bundle including static Mbed TLS 3.6.8 + DjVuLibre)
> - Measured Peak RSS across all 10 formats (including a **10.55 MB RTF** & **501-page PDF**): **`20.37 MB`** (`11.75 MB` steady)
> - On-device self-test suite: **28/28 PASS**, **0 crashes**, **0 compiler warnings** (`-Wall -Wextra -Os -fobjc-arc`)

---

## Supported Formats (10 Native Engines)

| Format | Engine & Capabilities |
|---|---|
| **PDF** (`.pdf`) | Native `CGPDFDocument` + **`CATiledLayer` vector zoom (`1×`–`8×`)**, double-tap smart zoom, **KOReader Smart Auto-Margin-Crop** & Odd/Even Crop, PDF Outlines (TOC), zero-blur Night/Sepia/E-Ink themes |
| **DjVu** (`.djvu`) | Static **`libdjvulibre`** (`armv7`) + **`CATiledLayer` sharp zoom (`1×`–`8×`)**, Smart Auto-Margin-Crop, Night/Sepia LUT |
| **EPUB** (`.epub`) | Embedded `miniz` + EPUB2/EPUB3 parser (OPF, NCX, `nav.xhtml`, covers, inline images) → **native `CoreText` dynamic reflow** |
| **FB2** (`.fb2`, `.fb2.zip`) | FictionBook2 XML parser (UTF-8 / Windows-1251 Cyrillic / KOI8-R / Windows-1250 Polish), base64 `<binary>` covers & images, `<section>` TOC → `CoreText` |
| **MOBI** (`.mobi`, `.prc`, `.azw`) | Native PDB + **PalmDOC LZ77** & **HuffCDIC** decompression + EXTH metadata & covers → `CoreText` |
| **RTF** (`.rtf`) | **64 KB chunked streaming parser** (`\ansicpg1251`/`1250`/`1252`, `\uN`/`\ucN`, skips `\pict`/`\object` in O(1) RAM — 10.5 MB Russian RTF parsed at `16.43 MB` peak RSS!) |
| **HTML** (`.html`, `.htm`) | `<meta charset>` + heuristic encoding detection (UTF-8 / Win1251 / Win1250 / KOI8-R) → `CoreText` |
| **DOCX** (`.docx`) | `miniz` OOXML (`word/document.xml` + `docProps/core.xml`) → `CoreText` |
| **CBZ** (`.cbz`) | `miniz` + natural numeric sort (`page2` before `page10`), screen-sized `CGImageSource` downsampling, **Manga RTL** & **2-page landscape spread**, sharp zoom (`1×`–`4×`) |
| **Markdown / Text** (`.md`, `.txt`) | UTF-8 / Win1251 / Win1250 auto-detect + Markdown headings/code/quotes/lists → `CoreText` |

---

## KOReader-Inspired UX & Modern Wireless Features

- **Tap Zones & Gestures:** Left 25% / Right 25% (or swipe) turn pages; Center 50% toggles HUD; **vertical drag along the left screen edge adjusts live screen brightness**.
- **4 Reading Themes:** *Day Paper*, *Warm Sepia*, *E-Ink High-Contrast*, and *Night Dark* (including zero-blur inverted/sepia PDF & DjVu tiles).
- **Dynamic CoreText Typography:** Switch font family (Georgia, Palatino, Baskerville, Charter, Avenir, Helvetica Neue, Courier), size (`12–34 pt`), line height (`1.1–1.8×`), margins, and alignment with live re-pagination preserving reading position.
- **SQLite3 Library & Sync:** Grid/List bookshelf, cover disk cache, search, sort, bookmarks, highlights, notes, and **KOReader Progress Sync (`kosync`)** partial-MD5 API.
- **Built-in Wi-Fi Book Transfer (Port `8080`):** Tap **Wi-Fi** in the Library to open a responsive drag-and-drop web UI at `http://<iPad-LAN-IP>:8080` — streams uploads directly to `/var/mobile/Documents/K93Reader/` in 64 KB chunks so large books never spike RAM (works from any modern browser or `curl -F "file=@book.epub" http://<ip>:8080/upload`).
- **OPDS 1.2 over Native TLS 1.3:** Embedded static **Mbed TLS 3.6.8** with 22 modern Root CAs enables modern HTTPS OPDS catalogs and `kosync` servers directly on iOS 8.4.1 without expired system certificate errors.

---

## Install Prebuilt `.deb` (Jailbroken iOS 8.4.1+ `armv7`)

Download `org.olekkut.k93reader_0.2.0_iphoneos-arm.deb` from [Releases](https://github.com/olekkut/k93-reader/releases), copy it to your iPad via SSH/SCP, and run:

```sh
dpkg -i org.olekkut.k93reader_0.2.0_iphoneos-arm.deb
```

`postinst` automatically runs `su mobile -c uicache`. Books live in `/var/mobile/Documents/K93Reader/`.

---

## Cross-Compiling From Linux (`x86_64` → `armv7-apple-ios8.0`)

No Mac or Xcode required — builds cleanly on Linux with `clang`, `ld64` (`darwin-tools`), `ldid`, `dpkg-deb`, and an open iOS 9.3 SDK (`theos/sdks`):

```bash
# 1. Generate synthetic sample books & run host C99 unit tests (10/10 suites)
python3 scripts/generate_sample_books.py
python3 tests/run_host_tests.py

# 2. Cross-compile armv7 Mach-O + package .deb
make SDK=/path/to/iPhoneOS9.3.sdk \
     DARWIN_TOOLS=/path/to/darwin-tools/linux/iphone \
     LDID=/path/to/ldid \
     MBEDTLS_DIR=/path/to/mbedtls-armv7 \
     DJVU_DIR=/path/to/djvulibre-armv7 \
     deb
```

Both `MBEDTLS_DIR` and `DJVU_DIR` are auto-detected and optional (`HAVE_MBEDTLS=0` / `HAVE_DJVULIBRE=0` gracefully degrade if omitted).

## License

MIT — see [`LICENSE`](LICENSE). Embeds public-domain/MIT [`miniz`](third_party/miniz) and optionally links static Mbed TLS (Apache-2.0 / GPL-2.0) and DjVuLibre (GPL-2.0).
