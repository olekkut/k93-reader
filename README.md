# K93Reader: Native E-Book & Audiobook Reader for iOS 8.4.1 (`armv7` / iPad 2)

A fast, lean, **native Objective-C / C99 UIKit** e-book, PDF, DjVu, comic, and audiobook reader engineered specifically for 32-bit **Apple A5 / 512 MB RAM / 132 PPI 1x IPS** hardware (built and verified on **Apple iPad 2 Mid 2012, `iPad2,4` / `K93aAP`, untethered jailbroken iOS 8.4.1**). Zero `UIWebView`, zero Swift runtime, zero `UIVisualEffectView` blur, zero drop shadows, razor-sharp `CATiledLayer` zoom, **11 formats**, **112 modern Root CAs via embedded Mbed TLS 3.6.8 (TLS 1.3)**, and a built-in browser **K93Center** control panel.

> **Hardware-Verified Footprint (`iPad2,4`, iOS 8.4.1, 512 MB RAM, `v0.7.0`):**
> - Installable `.deb` package: **`2.4 MB`** (includes static Mbed TLS 3.6.8, DjVuLibre, and 8 bundled static OFL fonts)
> - Measured Peak RSS: **`15.37 MB`** steady / **`23.77 MB`** peak across all 16 real-world corpus books (including 10.55 MB RTF, 501-page PDF, and 246 MB M4B audiobook; strictly under the 25 MB budget)
> - Verification: **25/25** host test suites + **7/7** static gates + **54/54** on-device silicon checks PASS, **0 compiler warnings** (`-Wall -Wextra -Os -fobjc-arc`), **0 crashes**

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

## Architecture & UX Highlights (`v0.7.0`)

- **Offline StarDict Engine (`< 40 KB` Resident RAM):** Pure C99 `.ifo`/`.idx`/`.idx.gz`/`.dict.dz`/`.syn` engine using one-time Stride-64 `.k93idx` sidecars and `miniz` RFC 1952 DictZip random-access chunk inflation (`0.43 ms` live lookup on iPad 2, `30.99 KB` resident for 500k words), HTML/XDXF stripping, English stemmer + Polish/Cyrillic prefix fallback, wired as Tier-1 offline dictionary ahead of SQLite cache and Mbed TLS online DictionaryAPI.
- **Zero-Cloud Reading Telemetry & SVG Stats Dashboard:** KOReader-compatible SQLite `v6` `page_stat_data` with debounced ring buffer (`120s` dwell cap, flushed every 50 turns & on background), compact Diagnostics stats summary, and vanilla inline SVG 30/90-day reading chart + streak cards in `K93Center`.
- **CoreText Soft Hyphenation, Tap-Zone Profiles, Custom OPDS & Book-Audiobook Pairing:** Native `CFStringGetHyphenationLocationBeforeIndex` + zero-RAM Polish orthographic syllable fallback, `Paragraph Spacing` / `First-Line Indent` / `Override Publisher Styles`, 4 configurable Tap-Zone Profiles (`Classic`, `One-Hand Right`, `One-Hand Left`, `Vertical`), manual Book <-> Audiobook pairing with Reader HUD `Audio` jump button, and Custom OPDS catalog add/delete.
- **Academic PDF & DjVu Study Suite:** Deterministic **Article Flow** (`Off / 2-Column LTR & RTL / 2x2 Quadrant` with 12% vertical overlap), interactive flat `1px` proportional manual crop (`Odd / Even / Both`), **Zoom Lock** + `52x52pt` top-left Full-Page Peek, ARMv7 NEON `Accelerate / vImage` single-pass 256-byte LUT (Contrast + White-Clip Dewatermark + Theme) + pre-inversion `3x3` Ink Boldness, lazy PDF internal link & footnote quick-peek popover (`360x220pt`) with back-stack, and adaptive PDF/DjVu `Aa` popover.
- **Scalable 1,000+ Library IA & Hybrid FTS4 Search:** Relational browse (`Books | Series | Authors | Collections` + `Folders`), 4 media scopes (`All / Books / Documents / Comics / Audio`) + reading status filter, automatic Series extraction (EPUB OPF, FB2 `<sequence>`, CBZ `ComicInfo.xml`, subfolders) with flat stacked Series cards, compact `92pt` Continue Reading strip, and SQLite 3.8.5-safe `tokenize=simple` FTS4 (`library_fts` + ephemeral `active_book_fts`) powered by pure C99 `k93_fold_utf8` (Polish `ł/Ł -> l`, Cyrillic `ё/Ё -> е`, German `ß -> ss`).
- **Zero-Lag CoreText Selection & Highlights:** Long-press `CFStringTokenizer` word & sentence selection across 1-col and 2-col layouts, flat `CAShapeLayer` 4-color highlights, two-tap passage `Range` selection, right-margin lined note indicators (`44x44pt` hit zones), `< Return to p. X` jump-back pill, and inline Dictionary lookup.
- **132 PPI Integer-Pixel CoreText & Custom Font Sideloading:** Bundled static OFL **Literata (12pt optical)** and **Atkinson Hyperlegible Next** (with Cyrillic cascade), plus pure C99 **SFNT validator** (rejecting WOFF/WOFF2/variable `fvar`) and lazy `CTFontManagerRegisterFontsForURL` single-family custom font sideloading via `K93Center`.
- **Three-Tier `K93MemoryCoordinator` & 60-FPS Flat GPU UI:** Zero `UIVisualEffectView` blur, zero drop shadows app-wide, zero per-cell `clipsToBounds + cornerRadius` FBO masks, full opaque compositing, 1x `168x252` covers, and automatic Tier 1/2/3 memory eviction.
- **5 Calibrated WCAG 2.1 IPS Themes & Landscape 2-Column Reflow:** *Day Paper*, *Warm Sepia*, *E-Ink High-Contrast*, *Night IPS Slate*, and *OLED Black*; explicit `Columns: Auto | 1 | 2` with dual portrait/landscape SQLite cache.
- **K93Center Browser Control Center (Port `8080`):** 4 modes (*Off*, *Read-Only*, *Simple*, *Full Control*) + PIN rate-limiting (`5/60s`), DNS-rebinding `Host` + `X-K93-CSRF` / `Origin` guards, iOS 8 `beginBackgroundTask` upload guard + `Keep Screen Awake` toggle, 64 KB chunked drag-and-drop & `webkitdirectory` folder/series upload, `/api/fonts`, `/api/dicts`, `/api/stats`, `/api/books/batch`, client `<canvas>` `400x600` cover replacement, atomic `sqlite3_backup_init` hot ZIP backup/restore, Obsidian YAML ZIP & Readwise CSV exports, and Light/Dark toggle.
- **OPDS 1.2, Dictionary & KoSync over Native TLS 1.3:** Embedded static **Mbed TLS 3.6.8** with **112 Mozilla NSS Root CAs** + `K93ModuleRegistry` runtime format/feature toggles.

---

## Install `.deb` (Jailbroken iOS 8.4.1+ `armv7`)

Download a release `.deb` from [Releases](https://github.com/olekkut/k93-reader/releases) (or build from source below), copy it to your iPad via SSH/SCP, and run:

```sh
dpkg -i org.olekkut.k93reader_0.7.0_iphoneos-arm.deb
```

`postinst` automatically runs `su mobile -c uicache`. Books and audiobooks live in `/var/mobile/Documents/K93Reader/`.

---

## Cross-Compiling From Linux (`x86_64` -> `armv7-apple-ios8.0`)

No Mac or Xcode required. Builds cleanly on Linux with `clang`, `ld64` (`darwin-tools`), `ldid`, `dpkg-deb`, and an open iOS 9.3 SDK (`theos/sdks`):

```bash
# 1. Generate synthetic sample books & run host test suite (25/25 suites + 7 static gates)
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
