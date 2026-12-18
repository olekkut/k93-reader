#!/usr/bin/env python3
"""
Host x86_64 Unit Test Suite for K93Reader v1.1.0 (Gate 2 Verification).

Compiles and runs all portable C modules under `-std=c99 -Wall -Wextra -Werror`
(serialized with `flock /tmp/k93-kit-build.lock`), tests synthetic fixtures for
every format (FB2, FB2.ZIP, MOBI PalmDOC + HuffCDIC + DRM, RTF Win1251 + 2.5MB \\pict,
HTML, DOCX, TextEncoding, EPUB, CBZ, partialMD5, multipart, SQLite3 v0..v6->v7,
Mozilla Root CA bundle integrity + PEM validator, K93CenterHTML+JS Web Server + Browser Reader,
Center security/exports, K93ArticleFlow, K93SFNTValidator, k93_fold_utf8 + FTS4 MATCH,
K93StarDictCore DictZip/Stride-64, K93ReadingStats, K93TapZoneConfig, PDF manual crop,
per-language dictionary_cache isolation, K93InkCore vector ink, K93DiscoverCore multi-source
catalogs + magic-byte validation, K93KOReaderServer local OPDS + kosync, and K93ApplianceKit
v2.0.0 Telemetry JSONL persistence/redaction/HTTP pull + SecretStore AES-256-GCM migration),
enforces all 10 automated static & portability gates (Anti-Slop Unicode, Zero-Blur
UIVisualEffectView, Zero Drop Shadows, CATiledLayer teardown safety, Static non-fvar OFL
Fonts, Privacy, K93CenterHTML+JS, Zero UIAlertController/iOS 8 API, K93WheelRollerView/Zero
UIPickerView, and Cross-Platform Pure-C99 Boundary Gate), and automatically exercises any
real test books present in `$HOME/k93a-private/real-books-test/` (read-only, never copied).
"""

import base64
import hashlib
import os
import re
import shutil
import sqlite3
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

HOME = Path.home()
REPO = Path(__file__).resolve().parent.parent
SAMPLES = Path(os.environ.get("K93_SAMPLES_DIR", str(HOME / "k93a-out/phase6-reader/sample-books")))
REAL_BOOKS = Path(os.environ.get("K93_REAL_BOOKS_DIR", str(HOME / "k93a-private/real-books-test")))
DJVU_HOST = Path(os.environ.get("K93_DJVU_HOST_DIR", str(HOME / "k93a-private/tools/djvulibre-host")))
K93_KIT_DIR = Path(os.environ.get("K93_KIT_DIR", str(REPO.parent / "k93-appliance-kit")))
BUILD_LOCK = "/tmp/k93-kit-build.lock"

ANTI_SLOP_DIRS = ("src/ui", "src/net", "src/app", "src/core")
ANTI_SLOP_EXTS = {".h", ".m", ".c", ".mm"}
ANTI_SLOP_FORBIDDEN = {
    "\u2014": "U+2014 (EM DASH)",
    "\u2013": "U+2013 (EN DASH)",
    "\u2022": "U+2022 (BULLET)",
    "\u25cf": "U+25CF (BLACK CIRCLE)",
    "\u00b7": "U+00B7 (MIDDLE DOT)",
}
ANTI_SLOP_ESCAPE_RE = re.compile(
    r"\\u(?:2014|2013|2022|25cf|00b7)|&(?:mdash|ndash|bull|middot|#8212|#8211|#8226|#9679|#183);",
    re.IGNORECASE,
)

sys.path.insert(0, str(REPO / "tests"))
import synth_fixtures  # noqa: E402


def run_cmd(cmd, check=True, timeout=60):
    res = subprocess.run(cmd, text=True, capture_output=True, timeout=timeout)
    if check and res.returncode != 0:
        print(f"COMMAND FAILED: {' '.join(map(str, cmd))}", file=sys.stderr)
        if res.stdout:
            print("STDOUT:\n" + res.stdout, file=sys.stderr)
        if res.stderr:
            print("STDERR:\n" + res.stderr, file=sys.stderr)
        sys.exit(1)
    return res


def _is_build_lock_held() -> bool:
    try:
        ino = os.stat(BUILD_LOCK).st_ino
    except OSError:
        return False
    try:
        locks_lines = Path("/proc/locks").read_text(encoding="utf-8", errors="ignore").splitlines()
    except OSError:
        return False
    pid = os.getpid()
    ancestors = set()
    while pid > 1 and pid not in ancestors:
        ancestors.add(pid)
        try:
            status = Path(f"/proc/{pid}/status").read_text(encoding="utf-8", errors="ignore")
        except OSError:
            break
        m = re.search(r"^PPid:\s*(\d+)", status, flags=re.MULTILINE)
        if not m:
            break
        pid = int(m.group(1))
    suffix = f":{ino}"
    for line in locks_lines:
        parts = line.split()
        if len(parts) >= 6 and parts[1] == "FLOCK" and parts[5].endswith(suffix):
            try:
                lock_pid = int(parts[4])
            except ValueError:
                continue
            if lock_pid in ancestors:
                return True
    return False


def _flock_prefix() -> list[str]:
    return [] if _is_build_lock_held() else ["flock", BUILD_LOCK]


def compile_c(out_bin: Path, sources, include_dirs, isystem_dirs=None, extra_flags=None, extra_libs=None):
    cmd = _flock_prefix() + [
        "clang",
        "-std=c99",
        "-Wall",
        "-Wextra",
        "-Werror",
        "-O2",
    ]
    for inc in include_dirs:
        cmd.extend(["-I", str(inc)])
    if isystem_dirs:
        for inc in isystem_dirs:
            cmd.extend(["-isystem", str(inc)])
    if extra_flags:
        cmd.extend(extra_flags)
    cmd.extend(str(s) for s in sources)
    cmd.extend(["-o", str(out_bin)])
    if extra_libs:
        cmd.extend(extra_libs)
    run_cmd(cmd)


def koreader_partial_md5_py(path: Path) -> str:
    h = hashlib.md5()
    step = 1024
    size = 1024
    with path.open("rb") as fp:
        for i in range(-1, 11):
            offset = 0 if i < 0 else (step << (2 * i))
            fp.seek(offset)
            chunk = fp.read(size)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


def verify_partial_md5_against_python(bin_path: Path, tmp_dir: Path):
    targets = [
        SAMPLES / "sample-guide.epub",
        SAMPLES / "sample-margins.pdf",
        SAMPLES / "sample-comic.cbz",
        SAMPLES / "sample-notes.md",
    ]
    synth_sizes = [0, 512, 1024, 1025, 2048, 4096, 5120, 16384, 65536, 262144, 1048576, 1500000]
    for sz in synth_sizes:
        p = tmp_dir / f"synth_{sz}.bin"
        block = bytes((i * 73 + 41) & 0xFF for i in range(4096))
        with p.open("wb") as fp:
            rem = sz
            idx = 0
            while rem > 0:
                take = min(rem, len(block))
                xor_byte = (idx * 29 + 7) & 0xFF
                fp.write(bytes(b ^ xor_byte for b in block[:take]))
                rem -= take
                idx += 1
        targets.append(p)

    for path in targets:
        expected = koreader_partial_md5_py(path)
        got = run_cmd([str(bin_path), "--hash", str(path)]).stdout.strip()
        if got != expected:
            print(
                f"FAIL: partialMD5 mismatch on {path} (size={path.stat().st_size}): "
                f"C={got} != Py={expected}",
                file=sys.stderr,
            )
            sys.exit(1)

    print(
        f"PASS: partialMD5 Python cross-check ({len(targets)} files: "
        f"4 sample books + {len(synth_sizes)} synthetic sizes up to 1.5 MB)"
    )


def verify_sqlite_schema_py(db_path: Path, label: str = "fresh"):
    conn = sqlite3.connect(str(db_path))
    cur = conn.cursor()
    user_ver = cur.execute("PRAGMA user_version").fetchone()[0]
    assert user_ver == 7, f"Expected PRAGMA user_version == 7, got {user_ver}"

    tables = {
        row[0]
        for row in cur.execute(
            "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'"
        ).fetchall()
    }
    print(f"SQLite schema v{user_ver} ({label}) tables: {sorted(tables)}")
    expected_tables = {
        "active_book_fts",
        "audio_notes",
        "book_collections",
        "book_settings",
        "bookmarks",
        "books",
        "chapter_cache",
        "collections",
        "custom_fonts",
        "custom_opds_feeds",
        "dictionary_cache",
        "highlights",
        "library_fts",
        "page_drawings",
        "page_stat_data",
        "schema_meta",
    }
    assert expected_tables.issubset(tables), f"Missing tables: {expected_tables - tables}"

    book_cols = {row[1] for row in cur.execute("PRAGMA table_info(books)").fetchall()}
    for required_col in (
        "duration_sec", "last_position_sec", "playback_rate",
        "series_name", "series_index", "reading_status", "tags", "folder_relpath",
    ):
        assert required_col in book_cols, f"Missing column books.{required_col} in {label}"

    bm_cols = {row[1] for row in cur.execute("PRAGMA table_info(bookmarks)").fetchall()}
    assert "timestamp_sec" in bm_cols, f"Missing column bookmarks.timestamp_sec in {label}"

    st_cols = {row[1] for row in cur.execute("PRAGMA table_info(book_settings)").fetchall()}
    for required_col in (
        "column_mode", "crop_mode", "odd_crop", "even_crop",
        "article_flow", "zoom_lock", "scan_contrast", "scan_white_clip", "ink_boldness",
        "hyphenation_enabled", "override_publisher_styles", "paragraph_spacing",
        "first_line_indent", "paired_audio_book_id",
    ):
        assert required_col in st_cols, f"Missing column book_settings.{required_col} in {label}"

    dict_cols = {row[1] for row in cur.execute("PRAGMA table_info(dictionary_cache)").fetchall()}
    expected_dict_cols = {"word", "lang", "phonetic", "definitions_json", "source", "updated_at"}
    assert expected_dict_cols.issubset(dict_cols), (
        f"Missing dictionary_cache columns in {label}: {expected_dict_cols - dict_cols}"
    )

    cf_cols = {row[1] for row in cur.execute("PRAGMA table_info(custom_fonts)").fetchall()}
    expected_cf_cols = {"id", "family_name", "style_name", "postscript_name", "file_path", "file_size", "added_at"}
    assert expected_cf_cols.issubset(cf_cols), (
        f"Missing custom_fonts columns in {label}: {expected_cf_cols - cf_cols}"
    )

    ps_cols = {row[1] for row in cur.execute("PRAGMA table_info(page_stat_data)").fetchall()}
    expected_ps_cols = {"book_id", "page", "start_ts", "duration_s", "total_pages"}
    assert expected_ps_cols.issubset(ps_cols), (
        f"Missing page_stat_data columns in {label}: {expected_ps_cols - ps_cols}"
    )

    opds_cols = {row[1] for row in cur.execute("PRAGMA table_info(custom_opds_feeds)").fetchall()}
    expected_opds_cols = {"id", "title", "url", "added_at"}
    assert expected_opds_cols.issubset(opds_cols), (
        f"Missing custom_opds_feeds columns in {label}: {expected_opds_cols - opds_cols}"
    )

    pd_cols = {row[1] for row in cur.execute("PRAGMA table_info(page_drawings)").fetchall()}
    expected_pd_cols = {
        "id", "book_id", "page_index", "tool", "color_argb", "width_norm",
        "bbox_min_x", "bbox_min_y", "bbox_max_x", "bbox_max_y",
        "points_blob", "created_at", "updated_at",
    }
    assert expected_pd_cols.issubset(pd_cols), (
        f"Missing page_drawings columns in {label}: {expected_pd_cols - pd_cols}"
    )

    integ = cur.execute("PRAGMA integrity_check").fetchone()[0]
    assert integ == "ok", f"SQLite integrity_check failed: {integ}"
    conn.close()
    print(
        f"PASS: sqlite3 schema inspection ({label}: v{user_ver}, {len(tables)} tables, "
        f"v7 page_drawings + page_stat_data + custom_opds_feeds + typography/pairing + FTS4 present, integrity=ok)"
    )


def verify_ca_bundle_py(ca_bundle_c: Path) -> int:
    if not ca_bundle_c.is_file():
        print(f"FAIL: Missing Mozilla CA bundle source {ca_bundle_c}", file=sys.stderr)
        sys.exit(1)

    src = ca_bundle_c.read_text(encoding="utf-8")
    # Reconstruct C string literals into a flat text stream to extract PEM blocks.
    c_strings = re.findall(r'"((?:[^"\\]|\\.)*)"', src)
    joined = "".join(s.replace("\\n", "\n").replace("\\r", "\r") for s in c_strings)
    pem_blocks = re.findall(
        r"-----BEGIN CERTIFICATE-----(.*?)-----END CERTIFICATE-----",
        joined,
        flags=re.DOTALL,
    )
    if len(pem_blocks) < 100:
        print(
            f"FAIL: Mozilla CA bundle has only {len(pem_blocks)} PEM certs (< 100 required)",
            file=sys.stderr,
        )
        sys.exit(1)

    valid_count = 0
    seen_der = set()
    for idx, b64_body in enumerate(pem_blocks, 1):
        compact = "".join(b64_body.split())
        try:
            der = base64.b64decode(compact, validate=True)
        except Exception as exc:
            print(f"FAIL: Invalid base64 in CA cert #{idx}: {exc}", file=sys.stderr)
            sys.exit(1)
        if len(der) < 256 or der[0] != 0x30:
            print(
                f"FAIL: CA cert #{idx} is not a valid DER X.509 SEQUENCE (len={len(der)})",
                file=sys.stderr,
            )
            sys.exit(1)
        if der in seen_der:
            print(f"FAIL: Duplicate CA cert detected at #{idx}", file=sys.stderr)
            sys.exit(1)
        seen_der.add(der)
        valid_count += 1

    print(f"PASS: Mozilla CA bundle Python verification ({valid_count} valid unique PEM X.509 root CAs)")
    return valid_count


def verify_anti_slop_gate(repo_root: Path = REPO) -> int:
    violations = []
    files_scanned = 0
    for rel_dir in ANTI_SLOP_DIRS:
        base = repo_root / rel_dir
        if not base.is_dir():
            continue
        for path in sorted(base.rglob("*")):
            if not path.is_file() or path.suffix.lower() not in ANTI_SLOP_EXTS:
                continue
            files_scanned += 1
            text = path.read_text(encoding="utf-8")
            rel_path = path.relative_to(repo_root)
            for lineno, line in enumerate(text.splitlines(), 1):
                for col, ch in enumerate(line, 1):
                    if ch in ANTI_SLOP_FORBIDDEN:
                        violations.append(
                            f"{rel_path}:{lineno}:{col}: {ANTI_SLOP_FORBIDDEN[ch]} in {line.strip()[:120]}"
                        )
                for match in ANTI_SLOP_ESCAPE_RE.finditer(line):
                    violations.append(
                        f"{rel_path}:{lineno}:{match.start() + 1}: escaped slop token {match.group(0)!r} in {line.strip()[:120]}"
                    )

    if violations:
        print(
            f"FAIL: Anti-Slop Unicode Gate found {len(violations)} forbidden character(s) "
            f"across {files_scanned} files:",
            file=sys.stderr,
        )
        for v in violations:
            print(f"  {v}", file=sys.stderr)
        sys.exit(1)

    print(
        f"PASS: Anti-Slop Unicode Gate (0 forbidden chars across {files_scanned} files in "
        f"{', '.join(ANTI_SLOP_DIRS)})"
    )
    return files_scanned


def verify_zero_blur_gate(repo_root: Path = REPO) -> int:
    blur_re = re.compile(r"\b(?:UIVisualEffectView|UIBlurEffect|UIBlurEffectStyle)\b")
    violations = []
    files_scanned = 0
    src_dir = repo_root / "src"
    if src_dir.is_dir():
        for path in sorted(src_dir.rglob("*")):
            if not path.is_file() or path.suffix.lower() not in ANTI_SLOP_EXTS:
                continue
            files_scanned += 1
            text = path.read_text(encoding="utf-8")
            rel_path = path.relative_to(repo_root)
            for lineno, line in enumerate(text.splitlines(), 1):
                m = blur_re.search(line)
                if m:
                    violations.append(
                        f"{rel_path}:{lineno}: forbidden blur symbol {m.group(0)!r} in {line.strip()[:120]}"
                    )

    if violations:
        print(
            f"FAIL: Zero-Blur Gate found {len(violations)} UIVisualEffectView/UIBlurEffect occurrence(s) "
            f"across {files_scanned} files in src/:",
            file=sys.stderr,
        )
        for v in violations:
            print(f"  {v}", file=sys.stderr)
        sys.exit(1)

    print(f"PASS: Zero-Blur Gate (0 UIVisualEffectView/UIBlurEffect uses across {files_scanned} files in src/)")
    return files_scanned


def verify_zero_drop_shadows_gate(repo_root: Path = REPO) -> int:
    shadow_re = re.compile(r"\b(?:shadowRadius|shadowOpacity|shadowPath|shadowOffset)\b")
    violations = []
    files_scanned = 0
    src_dir = repo_root / "src"
    if src_dir.is_dir():
        for path in sorted(src_dir.rglob("*")):
            if not path.is_file() or path.suffix.lower() not in ANTI_SLOP_EXTS:
                continue
            files_scanned += 1
            text = path.read_text(encoding="utf-8")
            rel_path = path.relative_to(repo_root)
            for lineno, line in enumerate(text.splitlines(), 1):
                m = shadow_re.search(line)
                if m:
                    violations.append(
                        f"{rel_path}:{lineno}: forbidden drop-shadow symbol {m.group(0)!r} in {line.strip()[:120]}"
                    )

    if violations:
        print(
            f"FAIL: Zero Drop Shadows Gate found {len(violations)} CoreAnimation drop-shadow occurrence(s) "
            f"across {files_scanned} files in src/:",
            file=sys.stderr,
        )
        for v in violations:
            print(f"  {v}", file=sys.stderr)
        sys.exit(1)

    print(
        f"PASS: Zero Drop Shadows Gate (0 shadowRadius/shadowOpacity/shadowPath/shadowOffset uses "
        f"across {files_scanned} files in src/)"
    )
    return files_scanned


def verify_tiled_layer_safety_gate(repo_root: Path = REPO) -> int:
    bad_re = re.compile(r"(?:tiledLayer|self\.tiledLayer|layer)\.contents\s*=\s*nil\b")
    violations = []
    targets = [
        repo_root / "src/ui/K93TiledPDFView.h",
        repo_root / "src/ui/K93TiledPDFView.m",
        repo_root / "src/ui/K93TiledDjVuView.h",
        repo_root / "src/ui/K93TiledDjVuView.m",
    ]
    scanned = 0
    for path in targets:
        if not path.is_file():
            continue
        scanned += 1
        rel_path = path.relative_to(repo_root)
        for lineno, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            stripped = line.strip()
            if stripped.startswith("//") or stripped.startswith("*"):
                continue
            if bad_re.search(line):
                violations.append(f"{rel_path}:{lineno}: unsafe tiledLayer.contents = nil mutation: {stripped[:120]}")

    if violations:
        print(f"FAIL: CATiledLayer Safety Gate found {len(violations)} violation(s):", file=sys.stderr)
        for v in violations:
            print(f"  {v}", file=sys.stderr)
        sys.exit(1)

    print(f"PASS: CATiledLayer Teardown Safety Gate (0 tiledLayer.contents=nil mutations across {scanned} files)")
    return scanned


def verify_static_font_gate(repo_root: Path = REPO) -> int:
    fonts_dir = repo_root / "resources/fonts"
    if not fonts_dir.is_dir():
        print(f"FAIL: Static Font Gate: missing directory {fonts_dir}", file=sys.stderr)
        sys.exit(1)

    ttf_files = sorted(fonts_dir.glob("*.ttf"))
    if len(ttf_files) < 8:
        print(
            f"FAIL: Static Font Gate: expected >= 8 static TTF files in {fonts_dir}, found {len(ttf_files)}",
            file=sys.stderr,
        )
        sys.exit(1)

    license_files = [
        p for p in fonts_dir.iterdir()
        if p.is_file() and ("license" in p.name.lower() or "ofl" in p.name.lower())
    ]
    if not license_files:
        print(f"FAIL: Static Font Gate: missing OFL/LICENSE file in {fonts_dir}", file=sys.stderr)
        sys.exit(1)

    total_bytes = 0
    has_literata = 0
    has_atkinson = 0
    for ttf in ttf_files:
        data = ttf.read_bytes()
        total_bytes += len(data)
        if len(data) < 12:
            print(f"FAIL: Static Font Gate: {ttf.name} too small ({len(data)} B)", file=sys.stderr)
            sys.exit(1)
        sfnt_ver, num_tables = struct.unpack(">4sH", data[:6])
        if sfnt_ver not in (b"\x00\x01\x00\x00", b"true"):
            print(
                f"FAIL: Static Font Gate: {ttf.name} invalid TTF SFNT header {sfnt_ver!r}",
                file=sys.stderr,
            )
            sys.exit(1)
        if len(data) < 12 + num_tables * 16:
            print(f"FAIL: Static Font Gate: {ttf.name} truncated SFNT table directory", file=sys.stderr)
            sys.exit(1)
        tags = set()
        for i in range(num_tables):
            off = 12 + i * 16
            tag = data[off : off + 4].decode("latin1")
            tags.add(tag)
        if "fvar" in tags:
            print(
                f"FAIL: Static Font Gate: {ttf.name} is a VARIABLE font (contains 'fvar' SFNT table)!",
                file=sys.stderr,
            )
            sys.exit(1)
        for req_tag in ("cmap", "glyf", "head", "hhea", "hmtx", "loca", "maxp", "name"):
            if req_tag not in tags:
                print(
                    f"FAIL: Static Font Gate: {ttf.name} missing required TrueType table '{req_tag}'",
                    file=sys.stderr,
                )
                sys.exit(1)
        lname = ttf.name.lower()
        if "literata" in lname:
            has_literata += 1
        if "atkinson" in lname:
            has_atkinson += 1

    max_budget = 2 * 1024 * 1024  # 2.0 MiB max total static TTF budget
    if total_bytes > max_budget:
        print(
            f"FAIL: Static Font Gate: total TTF size {total_bytes} B exceeds budget {max_budget} B",
            file=sys.stderr,
        )
        sys.exit(1)
    if has_literata < 4 or has_atkinson < 4:
        print(
            f"FAIL: Static Font Gate: need 4 Literata + 4 Atkinson weights "
            f"(found literata={has_literata}, atkinson={has_atkinson})",
            file=sys.stderr,
        )
        sys.exit(1)

    print(
        f"PASS: Static Font Gate ({len(ttf_files)} valid non-fvar TTFs: "
        f"literata={has_literata}, atkinson={has_atkinson}, total={total_bytes / 1024.0:.1f} KB, "
        f"{len(license_files)} license file(s))"
    )
    return len(ttf_files)


def verify_privacy_gate(repo_root: Path = REPO) -> int:
    violations = []

    # 1. Verify no PHASE6_V*BRIEF.md is tracked or staged, and no PHASE6_*BRIEF.md is newly staged
    tracked = run_cmd(["git", "-C", str(repo_root), "ls-files"]).stdout.splitlines()
    staged = run_cmd(["git", "-C", str(repo_root), "diff", "--cached", "--name-only"]).stdout.splitlines()
    for fname in tracked:
        if re.search(r"PHASE6_V\d+.*BRIEF\.md$", fname):
            violations.append(f"git tracked brief file forbidden: {fname}")
    for fname in staged:
        if re.search(r"PHASE6_.*BRIEF\.md$", fname):
            violations.append(f"git staged brief file forbidden: {fname}")

    # 2. Collect real-book filenames (read-only) to verify zero leakage into src/ or tests/
    generic_names = {"index.html", "readme.md", "license.txt"}
    forbidden_book_names = []
    if REAL_BOOKS.is_dir():
        for p in REAL_BOOKS.iterdir():
            if p.is_file() and len(p.name) >= 12 and p.name.lower() not in generic_names:
                forbidden_book_names.append(p.name)

    # 3. Scan src/ and tests/ for private paths or copyrighted book filenames
    files_scanned = 0
    user_home_str = str(HOME)
    for rel_root in ("src", "tests"):
        base = repo_root / rel_root
        if not base.is_dir():
            continue
        for path in sorted(base.rglob("*")):
            if not path.is_file() or path.suffix.lower() not in {".h", ".m", ".c", ".mm", ".py"}:
                continue
            files_scanned += 1
            text = path.read_text(encoding="utf-8", errors="replace")
            rel_path = path.relative_to(repo_root)
            for lineno, line in enumerate(text.splitlines(), 1):
                if user_home_str in line:
                    violations.append(f"{rel_path}:{lineno}: private home path leaked")
                if rel_root == "src" and "k93a-private" in line:
                    violations.append(f"{rel_path}:{lineno}: private directory reference in src/")
                for bname in forbidden_book_names:
                    if bname in line:
                        violations.append(f"{rel_path}:{lineno}: private real-book filename leaked")

    if violations:
        print(f"FAIL: Privacy Gate found {len(violations)} violation(s):", file=sys.stderr)
        for v in violations:
            print(f"  {v}", file=sys.stderr)
        sys.exit(1)

    print(
        f"PASS: Privacy Gate (0 tracked briefs, 0 private paths/filenames across {files_scanned} files in src/ & tests/)"
    )
    return files_scanned


def verify_center_html_gate(repo_root: Path = REPO, tmp_dir: Path | None = None) -> None:
    cleanup_dir = None
    if tmp_dir is None:
        cleanup_dir = Path(tempfile.mkdtemp(prefix="k93-html-gate-"))
        tmp_dir = cleanup_dir
    try:
        html_bin = tmp_dir / "test_center_html"
        compile_c(
            html_bin,
            [repo_root / "tests/test_center_html.c", repo_root / "src/net/K93CenterHTML.c"],
            [repo_root / "src/net"],
        )
        print(run_cmd([str(html_bin)]).stdout.strip())
    finally:
        if cleanup_dir is not None:
            shutil.rmtree(cleanup_dir, ignore_errors=True)


def verify_zero_alert_ios8_api_gate(repo_root: Path = REPO) -> int:
    forbidden_re = re.compile(
        r"\b(?:UIAlertController|kCGImageSourceSubsampleFactor|loadViewIfNeeded|viewIfLoaded)\b"
    )
    violations = []
    files_scanned = 0
    src_dir = repo_root / "src"
    if src_dir.is_dir():
        for path in sorted(src_dir.rglob("*")):
            if not path.is_file() or path.suffix.lower() not in ANTI_SLOP_EXTS:
                continue
            files_scanned += 1
            text = path.read_text(encoding="utf-8")
            rel_path = path.relative_to(repo_root)
            for lineno, line in enumerate(text.splitlines(), 1):
                m = forbidden_re.search(line)
                if m:
                    violations.append(
                        f"{rel_path}:{lineno}: forbidden iOS 8 / alert symbol {m.group(0)!r} in {line.strip()[:120]}"
                    )

    if violations:
        print(
            f"FAIL: Zero UIAlertController & iOS 8 API Gate found {len(violations)} occurrence(s) "
            f"across {files_scanned} files in src/:",
            file=sys.stderr,
        )
        for v in violations:
            print(f"  {v}", file=sys.stderr)
        sys.exit(1)

    print(
        f"PASS: Zero UIAlertController & iOS 8 API Gate (0 UIAlertController/loadViewIfNeeded/"
        f"viewIfLoaded/kCGImageSourceSubsampleFactor uses across {files_scanned} files in src/)"
    )
    return files_scanned


def verify_wheel_roller_gate(repo_root: Path = REPO) -> int:
    forbidden_re = re.compile(r"\b(?:UIPickerView|K93ThemedWheelPickerView)\b")
    violations = []
    files_scanned = 0
    src_dir = repo_root / "src"
    if src_dir.is_dir():
        for path in sorted(src_dir.rglob("*")):
            if not path.is_file() or path.suffix.lower() not in ANTI_SLOP_EXTS:
                continue
            files_scanned += 1
            text = path.read_text(encoding="utf-8")
            rel_path = path.relative_to(repo_root)
            for lineno, line in enumerate(text.splitlines(), 1):
                m = forbidden_re.search(line)
                if m:
                    violations.append(
                        f"{rel_path}:{lineno}: forbidden picker symbol {m.group(0)!r} in {line.strip()[:120]}"
                    )

    hdr = repo_root / "src/ui/K93OverlayViewController.h"
    imp = repo_root / "src/ui/K93OverlayViewController.m"
    if not hdr.is_file() or not imp.is_file():
        violations.append("Missing src/ui/K93OverlayViewController.{h,m}")
    else:
        hdr_txt = hdr.read_text(encoding="utf-8")
        imp_txt = imp.read_text(encoding="utf-8")
        if "@interface K93WheelRollerView : UIView" not in hdr_txt:
            violations.append("src/ui/K93OverlayViewController.h missing @interface K93WheelRollerView : UIView")
        if "K93WheelRollerView *pickerView" not in hdr_txt:
            violations.append("src/ui/K93OverlayViewController.h missing K93WheelRollerView *pickerView property")
        for req_sym in (
            "@implementation K93WheelRollerView",
            "pickerSelectionHighlightView",
            "UIScrollViewDecelerationRateFast",
            "scrollViewWillEndDragging:",
            "scrollViewDidScroll:",
            "didSelectRowAtIndexPath:",
        ):
            if req_sym not in imp_txt:
                violations.append(f"src/ui/K93OverlayViewController.m missing required K93WheelRollerView token {req_sym!r}")

    if violations:
        print(
            f"FAIL: K93WheelRollerView & Zero UIPickerView Gate found {len(violations)} violation(s) "
            f"across {files_scanned} files in src/:",
            file=sys.stderr,
        )
        for v in violations:
            print(f"  {v}", file=sys.stderr)
        sys.exit(1)

    print(
        f"PASS: K93WheelRollerView & Zero UIPickerView Gate (0 UIPickerView/K93ThemedWheelPickerView uses "
        f"across {files_scanned} files in src/, K93WheelRollerView verified)"
    )
    return files_scanned


def verify_pure_c99_boundary_gate(repo_root: Path = REPO, tmp_dir: Path | None = None) -> int:
    """
    Cross-Platform Pure-C99 Boundary Gate:
    Verifies every `.c` core module in `src/core/`, `src/engines/`, and `src/net/`
    (plus its paired `.h` header) contains zero Apple/UIKit/ObjC headers or syntax,
    and compiles standalone on Linux x86_64 Clang (and GCC when installed) with
    `-std=c99 -Wall -Wextra -Werror`.
    """
    apple_hdr_re = re.compile(
        r"^\s*#\s*(?:import\b|include\s*[<\"](?:"
        r"UIKit|Foundation|CoreFoundation|CoreGraphics|CoreText|QuartzCore|"
        r"ImageIO|AVFoundation|CFNetwork|Security|Accelerate|MobileCoreServices|"
        r"MediaPlayer|CommonCrypto|objc|mach|TargetConditionals"
        r")[/>.\"])",
        re.IGNORECASE,
    )
    objc_kw_re = re.compile(r"^\s*@(?:interface|implementation|protocol|property|class)\b")

    c_dirs = ("src/core", "src/engines", "src/net", "src/ui")
    c_files: list[Path] = []
    for rel_dir in c_dirs:
        base = repo_root / rel_dir
        if base.is_dir():
            c_files.extend(sorted(p for p in base.glob("*.c") if p.is_file()))

    if not c_files:
        print("FAIL: Pure-C99 Boundary Gate found 0 .c files in src/{core,engines,net}/", file=sys.stderr)
        sys.exit(1)

    violations: list[str] = []
    for c_path in c_files:
        check_paths = [c_path]
        h_path = c_path.with_suffix(".h")
        if h_path.is_file():
            check_paths.append(h_path)
        for path in check_paths:
            rel = path.relative_to(repo_root)
            for lineno, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
                if apple_hdr_re.search(line):
                    violations.append(f"{rel}:{lineno}: forbidden Apple/ObjC include: {line.strip()[:120]}")
                elif objc_kw_re.search(line):
                    violations.append(f"{rel}:{lineno}: forbidden Objective-C directive: {line.strip()[:120]}")

    if violations:
        print(
            f"FAIL: Cross-Platform Pure-C99 Boundary Gate found {len(violations)} Apple/ObjC violation(s):",
            file=sys.stderr,
        )
        for v in violations:
            print(f"  {v}", file=sys.stderr)
        sys.exit(1)

    cleanup_dir = None
    if tmp_dir is None:
        cleanup_dir = Path(tempfile.mkdtemp(prefix="k93-c99-gate-"))
        tmp_dir = cleanup_dir

    inc_flags = [
        "-I", str(repo_root / "src/core"),
        "-I", str(repo_root / "src/engines"),
        "-I", str(repo_root / "src/net"),
        "-I", str(repo_root / "src/ui"),
        "-I", str(repo_root / "third_party/miniz"),
        "-I", str(repo_root / "tests/include"),
    ]
    compilers_checked: list[str] = []
    try:
        clang_path = shutil.which("clang")
        gcc_path = shutil.which("gcc")
        if not clang_path and not gcc_path:
            print("FAIL: Pure-C99 Boundary Gate requires clang or gcc on PATH", file=sys.stderr)
            sys.exit(1)

        if clang_path:
            for c_path in c_files:
                out_obj = tmp_dir / f"c99_clang_{c_path.stem}.o"
                cmd = _flock_prefix() + [
                    clang_path,
                    "-std=c99",
                    "-Wall",
                    "-Wextra",
                    "-Werror",
                    "-O2",
                ] + inc_flags + ["-c", str(c_path), "-o", str(out_obj)]
                run_cmd(cmd)
            compilers_checked.append("clang")

        if gcc_path:
            for c_path in c_files:
                out_obj = tmp_dir / f"c99_gcc_{c_path.stem}.o"
                cmd = _flock_prefix() + [
                    gcc_path,
                    "-std=c99",
                    "-Wall",
                    "-Wextra",
                    "-Werror",
                    "-Wno-unknown-pragmas",
                    "-Wno-stringop-truncation",
                    "-Wno-type-limits",
                    "-O2",
                ] + inc_flags + ["-c", str(c_path), "-o", str(out_obj)]
                run_cmd(cmd)
            compilers_checked.append("gcc")
    finally:
        if cleanup_dir is not None:
            shutil.rmtree(cleanup_dir, ignore_errors=True)

    print(
        f"PASS: Cross-Platform Pure-C99 Boundary Gate ({len(c_files)} .c modules in "
        f"src/{{core,engines,net}}/ compiled standalone with {'+'.join(compilers_checked)} "
        f"-std=c99 -Wall -Wextra -Werror, 0 Apple/UIKit headers)"
    )
    return len(c_files)


def discover_real_books() -> dict[str, list[Path]]:
    found: dict[str, list[Path]] = {
        "pdf": [], "djvu": [], "fb2": [], "epub": [],
        "mobi": [], "rtf": [], "html": [], "docx": [],
    }
    if not REAL_BOOKS.is_dir():
        return found
    for p in sorted(REAL_BOOKS.iterdir()):
        if not p.is_file():
            continue
        ext = p.suffix.lower().lstrip(".")
        if ext == "htm":
            ext = "html"
        elif ext in ("prc", "azw"):
            ext = "mobi"
        elif ext == "djv":
            ext = "djvu"
        if ext in found:
            found[ext].append(p)
    return found


def main():
    if "--anti-slop-only" in sys.argv[1:]:
        verify_anti_slop_gate(REPO)
        return
    if "--c99-gate-only" in sys.argv[1:]:
        verify_pure_c99_boundary_gate(REPO)
        return
    if "--gates-only" in sys.argv[1:]:
        verify_anti_slop_gate(REPO)
        verify_zero_blur_gate(REPO)
        verify_zero_drop_shadows_gate(REPO)
        verify_tiled_layer_safety_gate(REPO)
        verify_static_font_gate(REPO)
        verify_privacy_gate(REPO)
        verify_center_html_gate(REPO)
        verify_zero_alert_ios8_api_gate(REPO)
        verify_wheel_roller_gate(REPO)
        verify_pure_c99_boundary_gate(REPO)
        print("=== ALL STATIC & PORTABILITY GATES PASSED (10/10) ===")
        return

    tmp_dir = Path(tempfile.mkdtemp(prefix="k93-host-tests-"))
    suites_passed = 0
    try:
        synth = synth_fixtures.generate_all(tmp_dir / "synth")
        real = discover_real_books()
        real_total = sum(len(v) for v in real.values())
        print(f"Synthetic fixtures: {len(synth)} files | Private real-corpus books detected: {real_total}")

        # Pre-compile miniz.o once
        miniz_obj = tmp_dir / "miniz.o"
        run_cmd(_flock_prefix() + [
            "clang",
            "-std=c99",
            "-O2",
            "-Wno-unused-function",
            "-Wno-unused-parameter",
            "-I",
            str(REPO / "third_party/miniz"),
            "-c",
            str(REPO / "third_party/miniz/miniz.c"),
            "-o",
            str(miniz_obj),
        ])

        # 1. Multipart streaming parser
        mp_bin = tmp_dir / "test_multipart"
        compile_c(
            mp_bin,
            [REPO / "tests/test_multipart.c", REPO / "src/net/K93MultipartParser.c"],
            [REPO / "src/net"],
        )
        print(run_cmd([str(mp_bin)]).stdout.strip())
        suites_passed += 1

        # 2. kosync partial-MD5
        md5_bin = tmp_dir / "test_partial_md5"
        compile_c(
            md5_bin,
            [REPO / "tests/test_partial_md5.c", REPO / "src/engines/K93PartialMD5.c"],
            [REPO / "src/engines"],
        )
        print(run_cmd([str(md5_bin)]).stdout.strip())
        verify_partial_md5_against_python(md5_bin, tmp_dir)
        suites_passed += 1

        # 3. Natural CBZ sorting + sample-comic.cbz extraction
        nat_bin = tmp_dir / "test_natural_compare"
        compile_c(
            nat_bin,
            [
                REPO / "tests/test_natural_compare.c",
                REPO / "src/engines/K93NaturalCompare.c",
                miniz_obj,
            ],
            [REPO / "src/engines", REPO / "third_party/miniz"],
        )
        print(run_cmd([str(nat_bin), str(SAMPLES / "sample-comic.cbz")]).stdout.strip())
        suites_passed += 1

        # 4. miniz + XML/HTML entities + Win1250 + sample-guide.epub
        epub_bin = tmp_dir / "test_epub_miniz"
        compile_c(
            epub_bin,
            [
                REPO / "tests/test_epub_miniz.c",
                REPO / "src/engines/K93XMLHelpers.c",
                miniz_obj,
            ],
            [REPO / "src/engines", REPO / "third_party/miniz"],
        )
        print(run_cmd([str(epub_bin), str(SAMPLES / "sample-guide.epub")]).stdout.strip())
        suites_passed += 1

        # 5. SQLite3 schema & migrations (v0/v1/v2/v3/v4/v5/v6->v7 + page_drawings + PRAGMA cache_size=-1024 + FTS4 + hot backup/integrity)
        sqlite_lib = "/usr/lib/x86_64-linux-gnu/libsqlite3.so.0"
        if not os.path.exists(sqlite_lib):
            raise FileNotFoundError(f"Missing {sqlite_lib}")
        sql_bin = tmp_dir / "test_sqlite_schema"
        compile_c(
            sql_bin,
            [REPO / "tests/test_sqlite_schema.c", REPO / "src/engines/K93SQLiteSchema.c"],
            [REPO / "src/engines", REPO / "tests/include"],
            extra_libs=[sqlite_lib, "-lm"],
        )
        test_db_fresh = tmp_dir / "test_library_fresh.sqlite"
        test_db_v1 = tmp_dir / "test_library_v1_upgrade.sqlite"
        test_db_v2 = tmp_dir / "test_library_v2_upgrade.sqlite"
        test_db_v3 = tmp_dir / "test_library_v3_upgrade.sqlite"
        test_db_v4 = tmp_dir / "test_library_v4_upgrade.sqlite"
        test_db_v5 = tmp_dir / "test_library_v5_upgrade.sqlite"
        test_db_v6 = tmp_dir / "test_library_v6_upgrade.sqlite"
        test_db_backup = tmp_dir / "test_library_hot_backup.sqlite"
        test_db_corrupt = tmp_dir / "test_library_corrupt.sqlite"
        print(run_cmd([
            str(sql_bin),
            str(test_db_fresh),
            str(test_db_v1),
            str(test_db_v2),
            str(test_db_v3),
            str(test_db_v4),
            str(test_db_v5),
            str(test_db_backup),
            str(test_db_corrupt),
            str(test_db_v6),
        ]).stdout.strip())
        verify_sqlite_schema_py(test_db_fresh, "v0->v7")
        verify_sqlite_schema_py(test_db_v1, "v1->v7")
        verify_sqlite_schema_py(test_db_v2, "v2->v7")
        verify_sqlite_schema_py(test_db_v3, "v3->v7")
        verify_sqlite_schema_py(test_db_v4, "v4->v7")
        verify_sqlite_schema_py(test_db_v5, "v5->v7")
        verify_sqlite_schema_py(test_db_v6, "v6->v7")
        verify_sqlite_schema_py(test_db_backup, "hot-backup")
        suites_passed += 1

        # 6. K93TextEncodingCore (UTF-8/16, Win1251, KOI8-R, Win1250, XML/HTML meta + real HTML/FB2)
        te_src = REPO / "src/engines/K93TextEncodingCore.c"
        if te_src.exists():
            te_bin = tmp_dir / "test_text_encoding"
            compile_c(
                te_bin,
                [REPO / "tests/test_text_encoding.c", te_src, REPO / "src/engines/K93XMLHelpers.c"],
                [REPO / "src/engines"],
            )
            te_args = [
                str(te_bin),
                "65001", str(synth["fb2_utf8"]),
                "1251", str(synth["fb2_win1251"]),
                "65001", str(synth["html_utf8"]),
                "1251", str(synth["html_win1251"]),
            ]
            for p in real["html"] + real["fb2"]:
                te_args.extend(["0", str(p)])
            print(run_cmd(te_args).stdout.strip())
            suites_passed += 1

        # 7. K93MOBICore (PalmDOC + extra_data_flags + HuffCDIC + DRM + real MOBIs)
        mobi_src = REPO / "src/engines/K93MOBICore.c"
        if mobi_src.exists():
            mobi_bin = tmp_dir / "test_mobi_core"
            compile_c(
                mobi_bin,
                [REPO / "tests/test_mobi_core.c", mobi_src, REPO / "src/engines/K93XMLHelpers.c"],
                [REPO / "src/engines"],
            )
            mobi_args = [
                str(mobi_bin),
                str(synth["mobi_palmdoc"]),
                str(synth["mobi_huffcdic"]),
                str(synth["mobi_drm"]),
            ] + [str(p) for p in real["mobi"]]
            print(run_cmd(mobi_args).stdout.strip())
            suites_passed += 1

        # 8. K93RTFCore (64KB streaming + Win1251 + \uN/\uc2 + 2.5MB \pict skip + real RTFs)
        rtf_src = REPO / "src/engines/K93RTFCore.c"
        if rtf_src.exists():
            rtf_bin = tmp_dir / "test_rtf_core"
            compile_c(
                rtf_bin,
                [REPO / "tests/test_rtf_core.c", rtf_src, REPO / "src/engines/K93XMLHelpers.c"],
                [REPO / "src/engines"],
            )
            rtf_args = [str(rtf_bin), str(synth["rtf_win1251_pict"])] + [str(p) for p in real["rtf"]]
            print(run_cmd(rtf_args).stdout.strip())
            suites_passed += 1

        # 9. FB2 / FB2.ZIP / DOCX / HTML / Real EPUB archive & XML/encoding suite
        if te_src.exists():
            zf_bin = tmp_dir / "test_zip_formats"
            compile_c(
                zf_bin,
                [
                    REPO / "tests/test_zip_formats.c",
                    te_src,
                    REPO / "src/engines/K93XMLHelpers.c",
                    miniz_obj,
                ],
                [REPO / "src/engines", REPO / "third_party/miniz"],
            )
            zf_args = [
                str(zf_bin),
                "fb2", str(synth["fb2_utf8"]),
                "fb2", str(synth["fb2_win1251"]),
                "fb2zip", str(synth["fb2_zip"]),
                "docx", str(synth["docx"]),
                "html", str(synth["html_utf8"]),
                "html", str(synth["html_win1251"]),
            ]
            for p in real["fb2"]:
                zf_args.extend(["fb2", str(p)])
            for p in real["docx"]:
                zf_args.extend(["docx", str(p)])
            for p in real["epub"]:
                zf_args.extend(["epub", str(p)])
            for p in real["html"]:
                zf_args.extend(["html", str(p)])
            print(run_cmd(zf_args).stdout.strip())
            suites_passed += 1

        # 10. Static libdjvulibre host suite (against real Russian DjVus)
        djvu_lib = DJVU_HOST / "lib/libdjvulibre.a"
        if djvu_lib.exists() and real["djvu"]:
            djvu_bin = tmp_dir / "test_djvu_host"
            compile_c(
                djvu_bin,
                [REPO / "tests/test_djvu_host.c"],
                [],
                isystem_dirs=[DJVU_HOST / "include"],
                extra_libs=[str(djvu_lib), "-lstdc++", "-lm", "-lpthread"],
            )
            djvu_args = [str(djvu_bin)] + [str(p) for p in real["djvu"]]
            print(run_cmd(djvu_args).stdout.strip())
            suites_passed += 1

        # 11. Mozilla Root CA Bundle integrity (C99 + Python X.509 DER cross-check)
        ca_src = REPO / "src/net/K93CABundle.c"
        verify_ca_bundle_py(ca_src)
        ca_bin = tmp_dir / "test_ca_bundle"
        compile_c(
            ca_bin,
            [REPO / "tests/test_ca_bundle.c", ca_src],
            [REPO / "src/net"],
        )
        print(run_cmd([str(ca_bin)]).stdout.strip())
        suites_passed += 1

        # 11b. K93Center Security (Host allowlist, CSRF/Origin, PIN rate-limit) & Study Exports (Obsidian YAML, Readwise CSV)
        sec_bin = tmp_dir / "test_center_security_exports"
        compile_c(
            sec_bin,
            [
                REPO / "tests/test_center_security_exports.c",
                REPO / "src/net/K93CenterSecurity.c",
                REPO / "src/net/K93ExportFormatter.c",
            ],
            [REPO / "src/net"],
        )
        print(run_cmd([str(sec_bin)]).stdout.strip())
        suites_passed += 1

        # 11c. K93ArticleFlow (2-Col LTR/RTL + Adaptive + 2x2 Quadrant + 12% overlap + crop clamping)
        af_bin = tmp_dir / "test_article_flow"
        compile_c(
            af_bin,
            [REPO / "tests/test_article_flow.c", REPO / "src/engines/K93ArticleFlow.c"],
            [REPO / "src/engines"],
            extra_libs=["-lm"],
        )
        print(run_cmd([str(af_bin)]).stdout.strip())
        suites_passed += 1

        # 11d. K93SFNTValidator (synthetic static TTF/OTF/true + fvar/WOFF/WOFF2/corrupt rejections + 8 real OFL TTFs)
        sfnt_bin = tmp_dir / "test_sfnt_validator"
        compile_c(
            sfnt_bin,
            [REPO / "tests/test_sfnt_validator.c", REPO / "src/engines/K93SFNTValidator.c"],
            [REPO / "src/engines"],
        )
        bundled_ttfs = sorted((REPO / "resources/fonts").glob("*.ttf"))
        print(run_cmd([str(sfnt_bin)] + [str(p) for p in bundled_ttfs]).stdout.strip())
        suites_passed += 1

        # 11e. k93_fold_utf8 & SQLite FTS4 MATCH (Polish/Cyrillic/German folding + library_fts + active_book_fts)
        fts_bin = tmp_dir / "test_fts4_fold"
        compile_c(
            fts_bin,
            [REPO / "tests/test_fts4_fold.c", REPO / "src/engines/K93SQLiteSchema.c"],
            [REPO / "src/engines", REPO / "tests/include"],
            extra_libs=[sqlite_lib, "-lm"],
        )
        print(run_cmd([str(fts_bin)]).stdout.strip())
        suites_passed += 1

        # 11f. K93StarDictCore (IFO, .idx.gz unpack, Stride-64 .k93idx, RFC 1952 DictZip, .syn, stems, PL/RU prefix, < 40 KB RAM)
        sd_bin = tmp_dir / "test_stardict_core"
        sd_tmp = tmp_dir / "stardict"
        sd_tmp.mkdir(parents=True, exist_ok=True)
        compile_c(
            sd_bin,
            [
                REPO / "tests/test_stardict_core.c",
                REPO / "src/engines/K93StarDictCore.c",
                miniz_obj,
            ],
            [REPO / "src/engines", REPO / "third_party/miniz"],
        )
        print(run_cmd([str(sd_bin), str(sd_tmp)]).stdout.strip())
        suites_passed += 1

        # 11g. K93ReadingStats (v6 telemetry, 120s dwell cap, 50-turn ring flush, 90-day streaks & top 8, custom_opds_feeds, paired_audio_book_id)
        stats_bin = tmp_dir / "test_reading_stats"
        compile_c(
            stats_bin,
            [REPO / "tests/test_reading_stats.c", REPO / "src/engines/K93SQLiteSchema.c"],
            [REPO / "src/engines", REPO / "tests/include"],
            extra_libs=[sqlite_lib, "-lm"],
        )
        print(run_cmd([str(stats_bin)]).stdout.strip())
        suites_passed += 1

        # 11h. K93TapZoneConfig (4 profiles x Portrait 768x1024 + Landscape 1024x768 + RTL + clamping)
        tap_bin = tmp_dir / "test_tap_zones"
        compile_c(
            tap_bin,
            [REPO / "tests/test_tap_zones.c", REPO / "src/core/K93TapZoneConfig.c"],
            [REPO / "src/core"],
        )
        print(run_cmd([str(tap_bin)]).stdout.strip())
        suites_passed += 1

        # 11i. Manual PDF Crop Regression (K93PDFCropMath Odd/Even/Both normalization, clamping, PDF/DjVu projection, >1x draw scale & SQLite persistence)
        crop_bin = tmp_dir / "test_pdf_crop_regression"
        compile_c(
            crop_bin,
            [
                REPO / "tests/test_pdf_crop_regression.c",
                REPO / "src/engines/K93PDFCropMath.c",
                REPO / "src/engines/K93ArticleFlow.c",
                REPO / "src/engines/K93SQLiteSchema.c",
            ],
            [REPO / "src/engines", REPO / "tests/include"],
            extra_libs=[sqlite_lib, "-lm"],
        )
        print(run_cmd([str(crop_bin)]).stdout.strip())
        suites_passed += 1

        # 11j. Dictionary Per-Language Cache Isolation ((word, lang) composite PK for en/pl/ru)
        dcache_bin = tmp_dir / "test_dict_lang_cache"
        compile_c(
            dcache_bin,
            [REPO / "tests/test_dict_lang_cache.c", REPO / "src/engines/K93SQLiteSchema.c"],
            [REPO / "src/engines", REPO / "tests/include"],
            extra_libs=[sqlite_lib, "-lm"],
        )
        print(run_cmd([str(dcache_bin)]).stdout.strip())
        suites_passed += 1

        # 11k. K93WikDictIndex (452-pair HTML streaming parser, 27 ISO-639-1 EN+native, bin TTL, <= 16 KB RAM)
        wd_bin = tmp_dir / "test_wikdict_index"
        wd_tmp = tmp_dir / "wikdict"
        wd_tmp.mkdir(parents=True, exist_ok=True)
        compile_c(
            wd_bin,
            [REPO / "tests/test_wikdict_index.c", REPO / "src/net/K93WikDictIndex.c"],
            [REPO / "src/net"],
        )
        print(run_cmd([str(wd_bin), str(wd_tmp)]).stdout.strip())
        suites_passed += 1

        # 11l. Specular Glass WCAG 2.1 AA/AAA Token Matrix (30/30 tokens across 5 IPS themes over canvas/#000000/#FFFFFF)
        wcag_bin = tmp_dir / "test_glass_wcag_tokens"
        compile_c(
            wcag_bin,
            [REPO / "tests/test_glass_wcag_tokens.c"],
            [REPO / "src/ui"],
            extra_libs=["-lm"],
        )
        print(run_cmd([str(wcag_bin)]).stdout.strip())
        suites_passed += 1

        # 11m. K93PageStageMath 3-Slot Invariant (200-page vertical scroll, backward jumps, Instant/Slide/Scroll/RTL switches)
        stage_bin = tmp_dir / "test_page_stage_slots"
        compile_c(
            stage_bin,
            [REPO / "tests/test_page_stage_slots.c", REPO / "src/ui/K93PageStageMath.c"],
            [REPO / "src/ui"],
            extra_libs=["-lm"],
        )
        print(run_cmd([str(stage_bin)]).stdout.strip())
        suites_passed += 1

        # 11n. K93InkCore (Pure C99 Vector Ink: K93INK01 BLOB codec, adaptive RDP, AABB segment eraser, 25-step Undo/Redo, JSON)
        ink_bin = tmp_dir / "test_ink_core"
        compile_c(
            ink_bin,
            [REPO / "tests/test_ink_core.c", REPO / "src/engines/K93InkCore.c"],
            [REPO / "src/engines"],
            extra_libs=["-lm"],
        )
        print(run_cmd([str(ink_bin)]).stdout.strip())
        suites_passed += 1

        # 11o. K93DiscoverCore (Pure C99 Multi-Source Catalog Parsers + OpenSearch + Magic-Byte Validator)
        disc_bin = tmp_dir / "test_discover_core"
        compile_c(
            disc_bin,
            [REPO / "tests/test_discover_core.c", REPO / "src/net/K93DiscoverCore.c"],
            [REPO / "src/net"],
        )
        print(run_cmd([str(disc_bin)]).stdout.strip())
        suites_passed += 1

        # 11p. K93KOReaderServer (Pure C99 Local OPDS 1.2 Atom + kosync REST protocol)
        ko_bin = tmp_dir / "test_koreader_server"
        compile_c(
            ko_bin,
            [REPO / "tests/test_koreader_server.c", REPO / "src/net/K93KOReaderServer.c"],
            [REPO / "src/net"],
        )
        print(run_cmd([str(ko_bin)]).stdout.strip())
        suites_passed += 1

        # 11q. K93Reader v1.1.0 Telemetry JSONL Persistence/Redaction/HTTP Pull + SecretStore AES-256-GCM Migration
        kit_tel_c = K93_KIT_DIR / "src/core/K93TelemetryCore.c"
        kit_cry_c = K93_KIT_DIR / "src/core/K93Crypto.c"
        if not kit_tel_c.is_file() or not kit_cry_c.is_file():
            print(
                f"FAIL: Missing K93ApplianceKit v2.0.0 C99 cores under {K93_KIT_DIR}/src/core/",
                file=sys.stderr,
            )
            sys.exit(1)
        tel_sec_bin = tmp_dir / "test_reader_telemetry_secrets"
        tel_sec_tmp = tmp_dir / "telemetry_secrets_clang"
        tel_sec_tmp.mkdir(parents=True, exist_ok=True)
        compile_c(
            tel_sec_bin,
            [
                REPO / "tests/test_reader_telemetry_secrets.c",
                REPO / "src/net/K93SecretKeyHelper.c",
                kit_tel_c,
                kit_cry_c,
            ],
            [REPO / "src/net", K93_KIT_DIR / "src", K93_KIT_DIR / "include"],
            extra_flags=["-DHAVE_MBEDTLS=0"],
            extra_libs=["-lpthread", "-lm"],
        )
        print(run_cmd([str(tel_sec_bin), str(tel_sec_tmp)]).stdout.strip())
        gcc_bin = shutil.which("gcc")
        if gcc_bin:
            tel_sec_gcc = tmp_dir / "test_reader_telemetry_secrets_gcc"
            tel_sec_tmp_gcc = tmp_dir / "telemetry_secrets_gcc"
            tel_sec_tmp_gcc.mkdir(parents=True, exist_ok=True)
            run_cmd(_flock_prefix() + [
                gcc_bin,
                "-std=c99",
                "-Wall",
                "-Wextra",
                "-Werror",
                "-Wno-unknown-pragmas",
                "-Wno-stringop-truncation",
                "-O2",
                "-DHAVE_MBEDTLS=0",
                "-I", str(REPO / "src/net"),
                "-I", str(K93_KIT_DIR / "src"),
                "-I", str(K93_KIT_DIR / "include"),
                str(REPO / "tests/test_reader_telemetry_secrets.c"),
                str(REPO / "src/net/K93SecretKeyHelper.c"),
                str(kit_tel_c),
                str(kit_cry_c),
                "-o", str(tel_sec_gcc),
                "-lpthread",
                "-lm",
            ])
            run_cmd([str(tel_sec_gcc), str(tel_sec_tmp_gcc)])
            print("PASS: K93Reader v1.1.0 Telemetry + SecretStore GCC C99 cross-check (0 warnings)")
        suites_passed += 1

        # 12. Automated v1.1.0 Static & Portability Gates (10/10: Anti-Slop, Zero-Blur, Zero Drop Shadows, CATiledLayer, Static Fonts, Privacy, K93CenterHTML, Zero UIAlertController/iOS 8 API, K93WheelRollerView/Zero UIPickerView, Pure-C99 Boundary)
        gates_passed = 0

        verify_anti_slop_gate(REPO)
        suites_passed += 1
        gates_passed += 1

        verify_zero_blur_gate(REPO)
        suites_passed += 1
        gates_passed += 1

        verify_zero_drop_shadows_gate(REPO)
        suites_passed += 1
        gates_passed += 1

        verify_tiled_layer_safety_gate(REPO)
        suites_passed += 1
        gates_passed += 1

        verify_static_font_gate(REPO)
        suites_passed += 1
        gates_passed += 1

        verify_privacy_gate(REPO)
        suites_passed += 1
        gates_passed += 1

        verify_center_html_gate(REPO, tmp_dir)
        suites_passed += 1
        gates_passed += 1

        verify_zero_alert_ios8_api_gate(REPO)
        suites_passed += 1
        gates_passed += 1

        verify_wheel_roller_gate(REPO)
        suites_passed += 1
        gates_passed += 1

        verify_pure_c99_boundary_gate(REPO, tmp_dir)
        suites_passed += 1
        gates_passed += 1

        print(
            f"\n=== ALL HOST UNIT TESTS PASSED ({suites_passed}/{suites_passed} suites, "
            f"{gates_passed}/{gates_passed} static gates, 0 warnings) ==="
        )
    finally:
        shutil.rmtree(tmp_dir, ignore_errors=True)


if __name__ == "__main__":
    main()
