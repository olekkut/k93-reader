# K93Reader: Native E-Book & Audiobook Reader for iOS 8.4.1 (`armv7` / iPad 2)

A fast, lean, **native Objective-C / C99 UIKit** e-book, PDF, DjVu, comic, and audiobook reader engineered specifically for 32-bit **Apple A5 / 512 MB RAM / 132 PPI 1x IPS** hardware (built and verified on **Apple iPad 2 Mid 2012, `iPad2,4` / `K93aAP`, untethered jailbroken iOS 8.4.1**). Zero `UIWebView`, zero Swift runtime, zero `UIVisualEffectView` blur, zero drop shadows, razor-sharp `CATiledLayer` zoom, **11 formats**, **112 modern Root CAs via embedded Mbed TLS 3.6.8 (TLS 1.3)**, and a built-in browser **K93Center** control panel.

> **Hardware-Verified Footprint (`iPad2,4`, iOS 8.4.1, 512 MB RAM, `v0.5.0`):**
> - Installable `.deb` package: **`2.2 MB`** (includes static Mbed TLS 3.6.8, DjVuLibre, and 8 bundled static OFL fonts)
> - Measured Peak RSS: **`14.85 MB`** core self-test / **`22.85 MB`** full 16-book real-world corpus (including 10.55 MB RTF, 501-page PDF, and 246 MB M4B audiobook; well under the 25 MB budget)
> - Verification: **18/18** host test suites + **6/6** static gates + **47/47** on-device silicon checks PASS, **0 compiler warnings** (`-Wall -Wextra -Os -fobjc-arc`), **0 crashes**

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

## Architecture & UX Highlights (`v0.5.0`)

- **132 PPI Integer-Pixel CoreText Typography:** Bundled static (non-variable) **Literata (12pt optical)** and **Atkinson Hyperlegible Next** (OFL-1.1) with Cyrillic cascade fallback, plus Georgia, Palatino, Charter, Baskerville, Iowan Old Style, Avenir, Helvetica Neue, and Menlo. Integer pixel-snapped baselines and line metrics tuned for 1x non-Retina LCD clarity.
- **Landscape Two-Column Reflow:** `Columns: Auto | 1 | 2` in the `Aa` popover (`320x396pt`) with dual portrait/landscape SQLite `chapter_cache` keys preserving reading position across rotation.
- **5 Calibrated WCAG 2.1 IPS Themes:** *Day Paper* (`#F7F5F0`), *Warm Sepia* (`#EFE6D5`), *E-Ink High-Contrast* (`#FFFFFF`), *Night IPS Slate* (`#16181C`), and *OLED Black* (`#000000`).
- **60-FPS Flat GPU Architecture:** Zero `UIVisualEffectView` blur, zero CoreAnimation drop shadows, zero per-cell offscreen `clipsToBounds + cornerRadius` FBO masks, full opaque cell compositing, and 1x `168x252` cover sizing with synchronous RAM-cache binding for smooth PowerVR SGX543MP2 scrolling.
- **Calm Reader Chrome:** Fixed-width `24pt` footer with 2px progress rail and Level-1 chapter tick marks, tap-to-cycle progress display, interactive scrubber, left-edge vertical brightness gesture, and online/offline SQLite Dictionary lookup.
- **Modular Extensions (`K93ModuleRegistry`):** Independently toggle individual format engines and features (Dictionary, OPDS, KoSync, Control Center) at runtime to keep RAM and CPU minimal.
- **K93Center Browser Control Center (Port `8080`):** Four security modes (*Off*, *Read-Only*, *Simple*, *Full Control*) + optional PIN login (rate-limited `5/60s` with 128-bit session token), DNS-rebinding `Host` allowlist + `X-K93-CSRF` / `Origin` protection, 64 KB chunked drag-and-drop uploads, atomic `sqlite3_backup_init` hot ZIP backup & restore, Obsidian YAML Markdown ZIP & Readwise CSV highlight exports, and Light/Dark theme toggle.
- **OPDS 1.2 & KoSync over Native TLS 1.3:** Embedded static **Mbed TLS 3.6.8** with **112 Mozilla NSS Root CAs** enables modern HTTPS OPDS catalogs (Project Gutenberg, ManyBooks, Wolne Lektury, Unglue.it), online dictionary queries, and `kosync` progress sync directly on iOS 8.4.1.

---

## Install `.deb` (Jailbroken iOS 8.4.1+ `armv7`)

Download a release `.deb` from [Releases](https://github.com/olekkut/k93-reader/releases) (or build from source below), copy it to your iPad via SSH/SCP, and run:

```sh
dpkg -i org.olekkut.k93reader_0.5.0_iphoneos-arm.deb
```

`postinst` automatically runs `su mobile -c uicache`. Books and audiobooks live in `/var/mobile/Documents/K93Reader/`.

---

## Cross-Compiling From Linux (`x86_64` -> `armv7-apple-ios8.0`)

No Mac or Xcode required. Builds cleanly on Linux with `clang`, `ld64` (`darwin-tools`), `ldid`, `dpkg-deb`, and an open iOS 9.3 SDK (`theos/sdks`):

```bash
# 1. Generate synthetic sample books & run host test suite (18/18 suites + 6 static gates)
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
