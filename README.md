# K93Reader: Native E-Book & Audiobook Reader for iOS 8.4.1 (`armv7` / iPad 2)

A fast, lean, **native Objective-C / C99 UIKit** e-book, PDF, DjVu, comic, and audiobook reader engineered specifically for 32-bit **Apple A5 / 512 MB RAM / 132 PPI 1x IPS** hardware (built and verified on **Apple iPad 2 Mid 2012, `iPad2,4` / `K93aAP`, untethered jailbroken iOS 8.4.1**). Zero `UIWebView`, zero Swift runtime, zero `UIVisualEffectView` blur, zero drop shadows, razor-sharp `CATiledLayer` zoom, **11 formats**, **112 modern Root CAs via embedded Mbed TLS 3.6.8 (TLS 1.3)**, and a built-in browser **K93Center** control panel.

> **Hardware-Verified Footprint (`iPad2,4`, iOS 8.4.1, 512 MB RAM, `v0.8.0`):**
> - Installable `.deb` package: **`2.6 MB`** (includes static Mbed TLS 3.6.8, DjVuLibre, and 8 bundled static OFL fonts)
> - Measured Peak RSS: **`15.54 MB`** steady / **`23.82 MB`** peak across all 16 real-world corpus books (including 10.55 MB RTF, 501-page PDF, and 246 MB M4B audiobook; strictly under the 25 MB budget)
> - Verification: **27/27** host test suites + **7/7** static gates + **59/59** on-device silicon checks PASS, **0 compiler warnings** (`-Wall -Wextra -Os -fobjc-arc`), **0 crashes**

---

## Supported Formats (11 Native Engines)

| Format | Engine & Capabilities |
|---|---|
| **PDF** (`.pdf`) | Native `CGPDFDocument` + **`CATiledLayer` vector zoom (`1x`-`8x`)**, double-tap smart zoom, **Smart Auto-Margin-Crop** & Odd/Even Crop, PDF Outlines (TOC), `(page +/- 1)` pre-heat LRU, zero-blur calibrated themes |
| **DjVu** (`.djvu`) | Static **`libdjvulibre`** (`armv7`) + **`CATiledLayer` sharp zoom (`1x`-`8x`)**, Smart Auto-Margin-Crop, Night/Sepia LUT |
| **EPUB** (`.epub`) | Embedded `miniz` + EPUB2/EPUB3 parser (OPF, NCX, `nav.xhtml`, covers, inline images) -> **native `CoreText` dynamic reflow** with chapter-0 instant open & lazy background pagination |
| **FB2** (`.fb2`, `.fb2.zip`) | FictionBook2 XML parser (UTF-8 / Windows-1251 Cyrillic / KOI8-R / Windows-1250 Polish), base64 `<binary>` covers & images, `<section>` TOC -> `CoreText` |
| **MOBI** (`.mobi`, `.prc`, `.azw`) | Native PDB + **PalmDOC LZ77** & **HuffCDIC** decompression + EXTH metadata & covers -> `CoreText` |
| **RTF** (`.rtf`) | **64 KB chunked streaming parser** (`\ansicpg1251`/`1250`/`1252`, `\uN`/`\ucN`, skips `\pict`/`\object` in O(1) RAM; 10.5 MB RTF opens in `<110 ms`) |
| **HTML** (`.html`, `.htm`) | `<meta charset>` + heuristic encoding detection (UTF-8 / Win1251 / Win1250 / KOI8-R) -> `CoreText` |
| **DOCX** (`.docx`) | `miniz` OOXML (`word/document.xml` + `docProps/core.xml`) -> `CoreText` |
| **CBZ** (`.cbz`) | `miniz` + natural numeric sort (`page2` before `page10`), screen-sized `CGImageSource` downsampling, **Manga RTL** & **2-page landscape spread**, sharp zoom (`1x`-`4x`) |
| **Markdown / Text** (`.md`, `.txt`) | UTF-8 / Win1251 / Win1250 auto-detect + Markdown headings/code/quotes/lists -> `CoreText` |
| **Audiobooks** (`.m4b`, `.m4a`, `.mp3`) | Native `AVPlayer` with `AVAudioTimePitchAlgorithmTimeDomain` (`0.75x`-`2.0x` pitch-preserved), chapter parsing, smart pause rewind (`3s`/`10s`), 15-second linear sleep fade, lock-screen `MPNowPlayingInfoCenter` controls, persistent `56pt` Library Mini-Bar, and timestamped audio notes |

---

## Architecture & UX Highlights (`v0.8.0`)

- **Apple-Books-Caliber Selection, Notes & Footnotes:** Draggable start/end CoreText selection pins (alongside Two-Tap Range), flat color-matched multi-line sticky note editor (`K93NoteEditorViewController`), async debounced FTS4 search with bold result snippets & on-page match highlights, EPUB/FB2/HTML footnote quick-peek popover, quiet re-pagination status, optional Right-Edge gesture, and tap-outside-to-dismiss modals (`K93ModalDismissHelper`).
- **Offline StarDict (`< 40 KB` RAM) + One-Click WikDict & Native `EN/PL/RU` Wiktionary:** Pure C99 `.ifo`/`.idx`/`.idx.gz`/`.dict.dz`/`.syn` engine using Stride-64 `.k93idx` sidecars and `miniz` DictZip random-access inflate (`0.43 ms` lookup, `30.99 KB` resident for 500k words), built-in one-click open-source **WikDict** downloader (`EN-PL`, `PL-EN`, `EN-RU`, `RU-EN`, `EN-DE`, `DE-EN`, `EN-FR`, `EN-ES`), and native `en`/`pl`/`ru` Wiktionary routing with per-language SQLite cache keys `(word, lang)`.
- **GNOME-Style Storage Inspector & Zero-Cloud Telemetry:** Tap `Library Total Size` in Diagnostics to inspect disk usage (flat segmented bar + sortable per-book file/cache table with clean/reset/delete), KOReader-compatible SQLite `v6` `page_stat_data` with selective per-day / per-book / full stats reset, and inline SVG 30/90-day reading chart + streak cards in `K93Center`.
- **Bi-Directional Book <-> Audiobook Pairing & Audiobook Polish:** Pair from either the ebook or audiobook side, jump smoothly both ways, fixed `End of Chapter` + custom minutes sleep timer (`1-240 min`), `TimeDomain` pitch, `56pt` Library Mini-Bar, and timestamped audio notes.
- **Academic PDF & DjVu Study Suite:** Verified persistent Manual Crop (`Odd / Even / Both`), Deterministic **Article Flow** (`Off / 2-Column LTR & RTL / 2x2 Quadrant`, 12% overlap), **Zoom Lock** + `52x52pt` Full-Page Peek, ARMv7 NEON `Accelerate / vImage` single-pass 256-byte LUT + pre-inversion `3x3` Ink Boldness, lazy PDF link/footnote quick-peek popover, and adaptive PDF/DjVu `Aa` popover.
- **Scalable 1,000+ Library IA & 60-FPS Flat GPU UI:** Debounced background FTS4 search (`k93_fold_utf8` Polish/Cyrillic folding), crisp replaced covers, subtle `0.95x` cover long-press animation, Library `Select` multi-select mode + list swipe-to-delete, decluttered `Tools` bar + full 5-theme Library control, custom editorial iOS app icon, **0 drop shadows**, **0 blur**, **0 per-cell FBO masks**, and three-tier `K93MemoryCoordinator`.
- **132 PPI CoreText Typography & Custom Static Fonts:** Bundled static OFL **Literata (12pt optical)** and **Atkinson Hyperlegible Next**, CoreText soft hyphenation + zero-RAM Polish syllable fallback, Landscape 2-column reflow, 4 Tap-Zone Profiles, and pure C99 SFNT validator + lazy `CTFontManagerRegisterFontsForURL` sideloading.
- **K93Center Browser Control Center (Port `8080`):** 4 modes + PIN rate-limiting (`5/60s`), Host/CSRF/Origin guards, iOS 8 `beginBackgroundTask` + `Keep Screen Awake`, recursive `webkitGetAsEntry()` folder drag-and-drop, Batch `Unread` reset + existing Collections dropdown, single-row inline `<svg>` action icons + SVG favicon (`63.26 KB` total, `0` CDNs), one-click WikDict & curated static Google Fonts panels, atomic `sqlite3_backup_init` hot ZIP backup/restore, and Obsidian YAML ZIP & Readwise CSV exports.

---

## Install `.deb` (Jailbroken iOS 8.4.1+ `armv7`)

Download a release `.deb` from [Releases](https://github.com/olekkut/k93-reader/releases) (or build from source below), copy it to your iPad via SSH/SCP, and run:

```sh
dpkg -i org.olekkut.k93reader_0.8.0_iphoneos-arm.deb
```

`postinst` automatically runs `su mobile -c uicache`. Books and audiobooks live in `/var/mobile/Documents/K93Reader/`.

---

## Cross-Compiling From Linux (`x86_64` -> `armv7-apple-ios8.0`)

No Mac or Xcode required. Builds cleanly on Linux with `clang`, `ld64` (`darwin-tools`), `ldid`, `dpkg-deb`, and an open iOS 9.3 SDK (`theos/sdks`):

```bash
# 1. Generate synthetic sample books & run host test suite (27/27 suites + 7 static gates)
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

## Author & License

Created by [olekkut](https://github.com/olekkut).

MIT License (see [`LICENSE`](LICENSE)). Bundles static OFL-1.1 fonts ([Literata](resources/fonts/OFL-Literata.txt) and [Atkinson Hyperlegible Next](resources/fonts/OFL-AtkinsonHyperlegibleNext.txt)), public-domain/MIT [`miniz`](third_party/miniz), and optionally links static Mbed TLS (Apache-2.0 / GPL-2.0) and DjVuLibre (GPL-2.0).
