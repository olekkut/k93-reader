# K93Reader v1.1.0 -> K93ApplianceKit v2.0.0 Migration Status

**Target Platform:** Apple iPad 2 (`iPad2,4`, `armv7`, iOS 8.4.1, 512 MB RAM)
**K93Reader Version:** `1.1.0`
**K93ApplianceKit Version:** `2.0.0`

This document defines the exact architecture boundary between shared `K93ApplianceKit v2.0.0`
libraries linked by `K93Reader v1.1.0`, app-specific modules retained inside `K93Reader`,
the resolved pre-release crash audit, and the Phase 2 (`v1.2.0`) consolidation roadmap.

---

## 1. Shared Modules Adopted from `K93ApplianceKit v2.0.0`

`K93Reader v1.1.0` links `libK93KitBase.a` (built from `K93ApplianceKit v2.0.0`) directly
without `-ObjC`, selectively pulling the following verified `armv7` / iOS 8.4.1 units with
zero symbol collisions against Reader's local UI/runtime modules:

| Kit v2.0.0 Module | Layer | How `K93Reader v1.1.0` Uses It |
| --- | --- | --- |
| `K93TelemetryCore` (`src/core/K93TelemetryCore.[ch]`) | Pure C99 + POSIX | Rotating JSONL flight recorder under `/var/mobile/Documents/K93Reader/K93Telemetry/` (max 8 sessions / 4 MiB total, `0600` perms), fixed-window p50/p95/p99 histograms, automatic secret redaction + ephemeral secret scrubbing, POSIX crash breadcrumb writer & startup recovery, and read-only HTTP dispatcher. |
| `K93TelemetryRecorder` (`src/runtime/K93TelemetryRecorder.[hm]`) | ObjC ARC (Foundation) | App-wide flight recorder managed by `K93ReaderTelemetry`; captures book open/layout/render timings, Discover OPDS fetch/TLS/HTTP timings, KOReader sync events, Web Server requests, and memory pressure warnings; serves `/api/telemetry/sessions`, `/api/telemetry/latest`, and `/api/telemetry/export/<id>` through `K93WiFiServer`. |
| `K93TelemetryInspectorViewController` (`src/ui/K93TelemetryInspectorViewController.[hm]`) | ObjC ARC (UIKit, iOS 8-safe) | Wired into `K93DiagnosticsViewController` ("Flight Recorder & Telemetry") for live postmortem summary inspection, level/category filtering, search, session switching/rotation, and 1-tap redacted JSONL bundle export. Zero `UIAlertController`, zero `UIVisualEffectView`, zero `UIPickerView`, zero drop shadows. |
| `K93Crypto` (`src/core/K93Crypto.[ch]`) | Pure C99 (Mbed TLS 3.6.8 / C99) | HKDF-SHA256 key derivation, AES-256-GCM `"K93S"` authenticated envelopes, constant-time comparisons, and `k93_secure_zero()` backing `K93SecretStore`. |
| `K93SecretStore` (`src/runtime/K93SecretStore.[hm]`) | ObjC ARC (Foundation + Security) | Encrypted credential storage for OPDS Basic Auth passwords (`org.olekkut.k93reader.opds`) and KOReader sync `passwordMD5` (`org.olekkut.k93reader.kosync`). Uses iOS Keychain with automatic AES-256-GCM encrypted-file fallback (`0700`/`0600`) when Keychain entitlements are unavailable on jailbroken CLI/SpringBoard runs, plus non-destructive transparent migration via `resolveOrMigratePlaintextSecret:`. |
| `K93TLSStream` (`src/net/K93TLSStream.[ch]`) | Pure C99 + Mbed TLS 3.6.8 | Thread-safe HTTP/1.1 Keep-Alive connection pool (max 8 idle sockets, 45s TTL), TLS 1.3/1.2 session ticket cache (16 slots, 300s TTL), DNS/TCP/TLS stage telemetry, and hot-reloadable Mozilla + user custom Root CAs. |
| `K93NetClient` (`src/net/K93NetClient.[hm]`) | ObjC ARC (Foundation) | Backing engine under `K93HTTPClient` for `Discover` OPDS catalog browsing, cover fetches, book downloads, and KOReader sync; exposes connection reuse, TLS resumption, and pool statistics (`drainConnectionPool` on Memory Tier 2, `clearTLSSessionCache` on Memory Tier 3). |
| `K93HTTPParser` & `K93SSEParser` (`src/net/K93HTTPParser.[ch]`) | Pure C99 | Streaming HTTP/1.1 response/header/chunked/gzip parser used internally by `K93NetClient`. |
| `K93CABundle` (`src/net/K93CABundle.[ch]`) | Pure C99 | Shared Mozilla Root CA PEM bundle + custom CA directory loader (Reader excludes its local `src/net/K93CABundle.c` from `APP_C_OBJS` while keeping it in-repo for standalone pure-C99 host verification). |

### Clean Linking & Symbol Isolation Notes

- **Selective static linking (`libK93KitBase.a` without `-ObjC`):** Pulls only referenced Kit v2.0.0 translation units into `K93Reader`, avoiding collisions with Reader's local UI and memory coordinator units (`K93Theme.o`, `K93OverlayViewController.o`, `K93MemoryCoordinator.o`, `K93DiagnosticsViewController.o`, `K93FrostedBackdrop.o`, `K93GlassAssetFactory.o`).
- **UI & Theme ABI alignment:** `K93Theme` (`src/ui/K93Theme.[hm]`, `K93ThemeTokens.h`) exposes the Kit v2.0.0 semantic color tokens (`successColor`, `warningColor`, `dangerColor`, `infoColor`, `cardColor`, `codeTextColor`, etc.) and `+currentTheme`, while `K93OverlayViewController.[hm]` provides `K93AlertSheetController`, `K93MenuSheetController`, and `K93ToastView` so `K93TelemetryInspectorViewController.o` links and themes seamlessly in all 5 Reader IPS themes.
- **Multipart symbol namespacing:** `src/net/K93MultipartParser.h` namespaces Reader's file-streaming multipart upload functions (`k93r_multipart_extract_boundary`, `k93r_multipart_feed`, `k93r_multipart_finish`) so they never collide with Kit's buffer-oriented multipart API inside `K93HTTPParser.o`.
- **Single-source memory pressure logging:** `K93MemoryCoordinator` emits `K93MemoryCoordinatorDidTriggerTierNotification` (with `tier` and `rssBytes`), which `K93TelemetryRecorder` observes directly without duplicate entries.

---

## 2. App-Specific Modules Retained in `K93Reader`

The following subsystems are domain-specific to e-book/audiobook reading and remain owned exclusively by `K93Reader`:

- **Document & Book Engines (`src/engines/`):** EPUB, FB2/FB2.ZIP, MOBI (PalmDOC + HuffCDIC + DRM detection), RTF, HTML, DOCX, Markdown/TXT encoding & CoreText pagination (`K93BookParser`, `K93TextPaginator`, `K93TextEncodingCore`, `K93XMLHelpers`, `K93MOBICore`, `K93RTFCore`), PDF/DjVu/CBZ rendering (`K93PDFCropMath`, `K93ArticleFlow`, `K93ScanEnhancer`, `K93NaturalCompare`, `K93PartialMD5`, `K93SFNTValidator`), StarDict/DictZip offline dictionary (`K93StarDictCore`), Vector Ink annotation engine (`K93InkCore`), and library SQLite v7 schema + FTS4 (`K93SQLiteSchema`, `K93Database`, `K93LibraryManager`, `K93ReadingStatsTracker`).
- **Reader-Specific Networking & Sync (`src/net/`):**
  - `K93ReaderTelemetry.[hm]` — Reader-specific flight recorder helpers (book open/layout/render sampling, OPDS/KoSync/WebServer structured events, URL sanitization).
  - `K93HTTPClient.[hm]` — Thin Reader-compatible facade delegating to `K93ApplianceKit`'s `K93NetClient`.
  - `K93OPDSClient.[hm]`, `K93DiscoverCore.[ch]` — OPDS 1.2 / Standard Ebooks / Gutendex / OpenLibrary / Flibusta / WikDict parsers, magic-byte download validation, and `K93SecretStore`-backed Basic Auth.
  - `K93SecretKeyHelper.[ch]` — Pure-C99 canonical OPDS account key normalizer and telemetry URL sanitizer.
  - `K93KoSyncClient.[hm]`, `K93KOReaderServer.[ch]` — KOReader progress sync client (`K93SecretStore`-backed `passwordMD5`) and embedded local OPDS + kosync server.
  - `K93WiFiServer.[hm]`, `K93CenterHTML.[ch]`, `K93CenterSecurity.[ch]`, `K93ExportFormatter.[ch]`, `K93MultipartParser.[ch]` — K93 Web Server, Browser Reader SPA, Host/CSRF/PIN security, Obsidian/Readwise study exports, and read-only `/api/telemetry/*` endpoint exposure.
- **Reader Chrome & Specialized UI (`src/ui/`, `src/core/`):** Library grid/shelf, Text/PDF/DjVu/CBZ reader view controllers, `CATiledLayer` PDF/DjVu views (`K93TiledPDFView`, `K93TiledDjVuView`), Vector Ink overlay/toolbar, Audiobook player & sleep timer, Study Vault, Reading Stats, Tap Zone config, Custom Font manager, Module Registry, and Reader-specific `K93DiagnosticsViewController` (with "Flight Recorder & Telemetry" and "HTTP Keep-Alive / TLS Pool" rows).

---

## 3. Non-Destructive User Data & Credential Migration

`K93Reader v1.1.0` strictly preserves all existing user data across upgrades:

- **Untouched user directories & databases:** Books under `/var/mobile/Documents/K93Reader/`, `.dicts/`, `.fonts/`, `library.sqlite` (schema v7), and custom OPDS catalog entries remain completely intact.
- **OPDS Basic Auth migration (`K93OPDSClient`):** On launch (`migrateLegacyCredentialsIfNeeded`) and lazily on catalog read, any legacy plaintext `password` stored in `NSUserDefaults` OPDS catalog entries is transparently migrated into `K93SecretStore` under service `org.olekkut.k93reader.opds` and canonical account key `opds:<scheme>://<host>[:<port>]<path>`. Legacy plaintext fields are stripped from `NSUserDefaults` only after the encrypted store write succeeds, while preserving catalog `title`, `url`, and `username`.
- **KOReader Sync secret migration (`K93KoSyncClient`):** Legacy `K93KoSyncPasswordMD5` in `NSUserDefaults` is transparently migrated into `K93SecretStore` under service `org.olekkut.k93reader.kosync` / account `kosync_password_md5` and then removed from `NSUserDefaults` while keeping `serverURL`, `username`, and `deviceName` untouched.
- **Zero-secret telemetry guarantee:** Both OPDS passwords and KOReader `passwordMD5` (`x-auth-key`) values are registered with `K93TelemetryCore`'s ephemeral secret scrubber and stripped from URL logs via `k93_secret_sanitize_url_for_log()`, ensuring zero credentials ever appear in `/var/mobile/Documents/K93Reader/K93Telemetry/*.jsonl` or `/api/telemetry/*` responses.

---

## 4. Historical Crash Audit (`K93Reader`)

Audit of historical device crash logs confirmed a single historical crash from a pre-release `v0.8.0` build:

- **Signature:** `EXC_BAD_ACCESS (SIGSEGV)` / `KERN_PROTECTION_FAILURE` stack exhaustion (509 recursive frames in `K93AudiobookSession` sleep timer setter).
- **Resolution Status:** Already resolved in `v0.8.0+` by assigning the backing ivar (`_customSleepMinutes`) directly instead of invoking `self.customSleepMinutes` inside the setter.
- **v1.1.0 Regression Verification:** Full static scan across every `.m` implementation in `src/` confirmed `0` self-recursive property setters remain, and all `CATiledLayer`, zero-blur, zero-shadow, zero-`UIAlertController`, and zero-`UIPickerView` static gates pass.

---

## 5. Phase 2 Consolidation Roadmap (`K93Reader v1.2.0`)

The following overlapping foundation classes remain in `K93Reader v1.1.0` to avoid UI regression risk during the v2.0 ecosystem rollout and are already ABI/API-aligned for drop-in Kit consolidation in `v1.2.0`:

1. **`K93Theme` & `K93ThemeTokens.h`:** Unify Reader's 5 IPS themes (`Day`, `Sepia`, `Dark`, `Midnight`, `Console`) directly on Kit's `K93Theme` while keeping Reader's `K93GlobalThemeMode` migration shim and reading-paper palette extensions via category.
2. **`K93OverlayViewController`, `K93FrostedBackdrop`, `K93GlassAssetFactory`:** Retire Reader's local copies once Kit's `K93OverlayViewController` covers `K93ThemedNumberPickerController` and `K93ThemedPromptController` two-field presets.
3. **`K93MemoryCoordinator`:** Migrate Reader's cover-trim, SQLite purge, and custom-font teardown hooks onto Kit's `K93MemoryCoordinator` registered tier handlers.
4. **Build System (`k93kit.mk`):** Adopt Kit's shared `mk/k93kit.mk` fragment once the overlapping UI/runtime units above are deduplicated, enabling full `-ObjC` linkage and automatic `K93LANDiscovery` peer announcements for Reader's Web Server & local OPDS/kosync endpoints.
