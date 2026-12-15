# K93Reader: Native E-Book & Audiobook Reader for iOS 8.4.1 (`armv7` / iPad 2)

A fast, lean, **native Objective-C / C99 UIKit** e-book, PDF, DjVu, comic, and audiobook reader engineered specifically for 32-bit **Apple A5 / 512 MB RAM / 132 PPI 1x IPS** hardware (built and verified on **Apple iPad 2 Mid 2012, `iPad2,4` / `K93aAP`, untethered jailbroken iOS 8.4.1**). Zero `UIWebView`, zero Swift runtime, zero `UIVisualEffectView` blur, zero drop shadows, razor-sharp `CATiledLayer` zoom, **11 formats**, **112 modern Root CAs via embedded Mbed TLS 3.6.8 (TLS 1.3)**, and a built-in browser **K93Center** control panel.

> **Hardware-Verified Footprint (`iPad2,4`, iOS 8.4.1, 512 MB RAM, `v0.9.0`):**
> - Installable `.deb` package: **`2.7 MB`** (includes static Mbed TLS 3.6.8, DjVuLibre, and 8 bundled static OFL fonts)
> - Measured Peak RSS: **`16.42 MB`** steady / **`23.13 MB`** peak across all 16 real-world corpus books (including 10.55 MB RTF, 501-page PDF, and 246 MB M4B audiobook; strictly under the 25 MB budget)
> - Verification: **31/31** host test suites + **8/8** static gates + **66/66** on-device silicon checks PASS, **0 compiler warnings** (`-Wall -Wextra -Os -fobjc-arc`), **0 `UIAlertController` symbols**, **0 crashes**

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

## Architecture & UX Highlights (`v0.9.0` — "Calm UI & Motion")

- **iPadOS-27-Inspired Floating Top Capsule Shell (`+186 px` Reclaimed):** Replaces stacked static bars with an integer-snapped `44 px` three-zone floating top glass bar (`[ Collections ]  [ Home | Library | OPDS | Center ]  [ Search ] [ More ]`), dedicated **`Home`** tab with horizontal `92 px` `Continue` cards and CoreGraphics `180°` **`Reading Goals`** semi-circle arc (driven by local SQLite `page_stat_data`), edge-to-edge `Library` grid with opaque BGRX pre-clipped `176x264` covers, and a floating `320 px` **`Collections`** popover.
- **60-FPS Dual-Tier Specular Glass & Zero-`UIAlertController` Overlays:** Pre-baked 9-slice specular glass textures (`K93GlassAssetFactory`, `31.56 KB` RAM, zero offscreen FBO passes during scroll, automatic Reduce Transparency / E-Ink fallback) paired with a one-shot 1/4-res NEON `vImageBoxConvolve_ARGB8888` frosted backdrop (`K93FrostedBackdrop`, `8.68 ms` measured on iPad 2, `192 KB` open -> `0 KB` on dismiss). 100% of iOS 8 `UIAlertController` popups replaced by themed `K93ThemedMenuController` / `Alert` / `Prompt` (`UIKeyboardAppearanceDark`).
- **Whisper-Quiet Reader HUD, `Line Guide` & 3-Slot Motion:** Floating circular corner buttons + expanding bottom progress pill, `542x268 px` bottom **`Themes & Settings`** sheet (five `94x68 px` visual `Aa` theme cards), grouped secondary **`Customize`** sheet, zero-RAM **`K93LineGuideOverlayView`** (`None / Low / Medium / High`), 3-slot recycled **`K93PageStageController`** (`Instant / 60-FPS 2D Paper Slide / Continuous Vertical Scroll`), and `256x256` `K93FastTiledLayer` (`fadeDuration = 0.0`).
- **Offline StarDict (`< 40 KB` RAM) + Live 452-Entry WikDict Browser & Native `EN/PL/RU` Wiktionary:** Pure C99 `.ifo`/`.idx`/`.idx.gz`/`.dict.dz`/`.syn` engine (`0.43 ms` lookup, `30.99 KB` resident for 500k words), live streaming Mbed TLS parser for all **452** open-source WikDict pairs across 27 ISO-639-1 languages (`16 KB` RAM, 24h cache), and native `en`/`pl`/`ru` Wiktionary routing with per-language SQLite cache.
- **Apple-Books-Caliber Selection, Notes & Footnotes:** Draggable start/end CoreText selection pins + Two-Tap Range, flat color-matched multi-line sticky note editor, async debounced FTS4 search (`k93_fold_utf8` Polish/Cyrillic folding) with bold snippets & on-page match highlights, and EPUB/FB2/HTML footnote quick-peek popover.
- **Academic PDF & DjVu Study Suite, Bi-Directional Audiobooks & Storage Inspector:** Persistent Manual Crop (`Odd / Even / Both`), Article Flow (`2-Col` / `2x2 Quad`), `Accelerate / vImage` Scan Enhancement, bi-directional Book <-> Audiobook pairing, fixed `End of Chapter` + Custom sleep timer, GNOME-style Storage Inspector, and `K93Center` LAN companion (`63 KB` vanilla HTML+JS, `0` CDNs, atomic hot SQLite ZIP backups, Obsidian & Readwise exports).

---

## Install `.deb` (Jailbroken iOS 8.4.1+ `armv7`)

Download a release `.deb` from [Releases](https://github.com/olekkut/k93-reader/releases) (or build from source below), copy it to your iPad via SSH/SCP, and run:

```sh
dpkg -i org.olekkut.k93reader_0.9.0_iphoneos-arm.deb
```

`postinst` automatically runs `su mobile -c uicache`. Books and audiobooks live in `/var/mobile/Documents/K93Reader/`.

---

## Cross-Compiling From Linux (`x86_64` -> `armv7-apple-ios8.0`)

No Mac or Xcode required. Builds cleanly on Linux with `clang`, `ld64` (`darwin-tools`), `ldid`, `dpkg-deb`, and an open iOS 9.3 SDK (`theos/sdks`):

```bash
# 1. Generate synthetic sample books & run host test suite (31/31 suites + 8 static gates)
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
