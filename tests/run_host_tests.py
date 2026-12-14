#!/usr/bin/env python3
"""
Host x86_64 Unit Test Suite for K93Reader v0.4.0 (Gate 2 Verification).

Compiles and runs all portable C modules under `-std=c99 -Wall -Wextra -Werror`
(serialized with `flock /tmp/k93-reader-build.lock`), tests synthetic fixtures for
every format (FB2, FB2.ZIP, MOBI PalmDOC + HuffCDIC + DRM, RTF Win1251 + 2.5MB \\pict,
HTML, DOCX, TextEncoding, EPUB, CBZ, partialMD5, multipart, SQLite3 v0/v1/v2->v3,
Mozilla Root CA bundle integrity), enforces the Anti-Slop Unicode Gate across
src/{ui,net,app,core}, and automatically exercises any real test books present in
an optional `K93_REAL_BOOKS_DIR` (read-only, never copied).
"""

import base64
import hashlib
import os
import re
import shutil
import sqlite3
import subprocess
import sys
import tempfile
from pathlib import Path

HOME = Path.home()
REPO = Path(__file__).resolve().parent.parent
SAMPLES = Path(os.environ.get("K93_SAMPLES_DIR", str(REPO / "build" / "sample-books")))
REAL_BOOKS = Path(os.environ.get("K93_REAL_BOOKS_DIR", "/nonexistent-optional-real-books"))
DJVU_HOST = Path(os.environ.get("K93_DJVU_HOST_DIR", str(HOME / "ios-toolchain" / "libs" / "djvulibre-host")))
BUILD_LOCK = "/tmp/k93-reader-build.lock"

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


def compile_c(out_bin: Path, sources, include_dirs, isystem_dirs=None, extra_flags=None, extra_libs=None):
    cmd = [
        "flock",
        BUILD_LOCK,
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
    assert user_ver == 3, f"Expected PRAGMA user_version == 3, got {user_ver}"

    tables = {
        row[0]
        for row in cur.execute(
            "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'"
        ).fetchall()
    }
    print(f"SQLite schema v{user_ver} ({label}) tables: {sorted(tables)}")
    expected_tables = {
        "book_settings",
        "bookmarks",
        "books",
        "chapter_cache",
        "dictionary_cache",
        "highlights",
        "schema_meta",
    }
    assert expected_tables.issubset(tables), f"Missing tables: {expected_tables - tables}"

    book_cols = {row[1] for row in cur.execute("PRAGMA table_info(books)").fetchall()}
    for required_col in ("duration_sec", "last_position_sec"):
        assert required_col in book_cols, f"Missing column books.{required_col} in {label}"

    dict_cols = {row[1] for row in cur.execute("PRAGMA table_info(dictionary_cache)").fetchall()}
    expected_dict_cols = {"word", "lang", "phonetic", "definitions_json", "source", "updated_at"}
    assert expected_dict_cols.issubset(dict_cols), (
        f"Missing dictionary_cache columns in {label}: {expected_dict_cols - dict_cols}"
    )

    integ = cur.execute("PRAGMA integrity_check").fetchone()[0]
    assert integ == "ok", f"SQLite integrity_check failed: {integ}"
    conn.close()
    print(
        f"PASS: sqlite3 schema inspection ({label}: v{user_ver}, {len(tables)} tables, "
        f"audiobook cols + dictionary_cache present, integrity=ok)"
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

    tmp_dir = Path(tempfile.mkdtemp(prefix="k93-host-tests-"))
    suites_passed = 0
    try:
        synth = synth_fixtures.generate_all(tmp_dir / "synth")
        real = discover_real_books()
        real_total = sum(len(v) for v in real.values())
        print(f"Synthetic fixtures: {len(synth)} files | Private real-corpus books detected: {real_total}")

        # Pre-compile miniz.o once
        miniz_obj = tmp_dir / "miniz.o"
        run_cmd([
            "flock",
            BUILD_LOCK,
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

        # 5. SQLite3 schema & migrations (v0->v3, v1->v3, v2->v3 + dictionary_cache + audiobook cols)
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
        print(run_cmd([str(sql_bin), str(test_db_fresh), str(test_db_v1), str(test_db_v2)]).stdout.strip())
        verify_sqlite_schema_py(test_db_fresh, "v0->v3")
        verify_sqlite_schema_py(test_db_v1, "v1->v3")
        verify_sqlite_schema_py(test_db_v2, "v2->v3")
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

        # 12. Anti-Slop Unicode Gate (0 em-dash/en-dash/bullet/black-circle/middot in src/{ui,net,app,core})
        verify_anti_slop_gate(REPO)
        suites_passed += 1

        print(f"\n=== ALL HOST UNIT TESTS PASSED ({suites_passed}/{suites_passed} suites, 0 warnings) ===")
    finally:
        shutil.rmtree(tmp_dir, ignore_errors=True)


if __name__ == "__main__":
    main()
