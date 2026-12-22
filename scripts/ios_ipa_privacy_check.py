#!/usr/bin/env python3
"""Fail-closed check that a staged unsigned iOS app holds no personal build paths.

Used by scripts/build_ios_unsigned_ipa.sh on Payload/Runner.app before it
writes the .ipa. Read-only: it never changes, strips or rewrites a file.

It looks for home-folder paths, the usual way a builder's identity leaks into
a Flutter iOS build (debug stabs in Runner and plugin frameworks, the
`file://` URL of the plugin registrant in App.framework, SDK, pub cache,
DerivedData and checkout paths):

- the macOS home root `/Users/`;
- the account's real home folder (from the user database, so it is found
  even when HOME points elsewhere);
- any extra terms in MAIAN_PRIVACY_TERMS (newline-separated), for example a
  user name.

Each term is matched as plain bytes, with every `/` also allowed as `%2F`
(percent-encoded file URLs) or `\\/` (JSON), as UTF-16 (LE and BE), and
inside gzip/zlib-compressed files such as flutter_assets/NOTICES.Z. Symlink
targets and file names are checked too.

Exit status: 0 clean; 1 identifying content found; 2 the inspection could
not be completed (unreadable file, bad compressed file, missing folder...).
Both 1 and 2 must stop the release. Findings name only the file inside the
app and the kind of term and encoding, never the matching text.

Standard library only.
"""

from __future__ import annotations

import argparse
import os
import pwd
import re
import stat
import sys
import zlib

COMPRESSED_SUFFIXES = (".z", ".gz", ".gzip", ".zlib")
GZIP_MAGIC = b"\x1f\x8b"
MAX_INFLATE = 512 * 1024 * 1024  # refuse decompression bombs (inspection error)


class InspectionError(Exception):
    pass


def account_home() -> str:
    try:
        return pwd.getpwuid(os.getuid()).pw_dir or ""
    except KeyError:
        return ""


def build_terms(account: str | None, extra: list[str]) -> list[tuple[str, str]]:
    """(label, term) pairs; labels never contain the term itself."""
    terms = [("macOS home root", "/Users/")]
    home = account_home() if account is None else account
    home = home.rstrip("/")
    if home and home not in ("", "/", "/var/empty", "/var/root"):
        terms.append(("account home", home + "/"))
    for i, t in enumerate(extra, 1):
        t = t.strip()
        if len(t) >= 3:
            terms.append((f"extra term {i}", t))
    return terms


def slash_regex(term: str) -> re.Pattern[bytes]:
    """`term` with each `/` matching `/`, `%2F`/`%2f` or `\\/`."""
    parts = [re.escape(p.encode("utf-8")) for p in term.split("/")]
    sep = rb"(?:/|%2[Ff]|\\/)"
    return re.compile(sep.join(parts))


def compile_matchers(terms: list[tuple[str, str]]):
    out = []
    for label, term in terms:
        out.append((label, "text or encoded URL", slash_regex(term)))
        for enc in ("utf-16-le", "utf-16-be"):
            out.append((label, enc, re.compile(re.escape(term.encode(enc)))))
    return out


def inflate(data: bytes) -> bytes:
    d = zlib.decompressobj(zlib.MAX_WBITS | 32)  # gzip or zlib header
    out = d.decompress(data, MAX_INFLATE)
    if d.unconsumed_tail:
        raise InspectionError("compressed content is too large to inspect")
    out += d.flush()
    return out


def scan_bytes(data: bytes, matchers) -> list[str]:
    hits = []
    for label, enc, rx in matchers:
        if rx.search(data):
            hits.append(f"{label} ({enc})")
    return hits


def scan_tree(root: str, matchers) -> tuple[list[str], list[str]]:
    findings: list[str] = []
    errors: list[str] = []
    if not os.path.isdir(root) or os.path.islink(root):
        return findings, ["the app folder is missing or is not a folder"]

    def onerror(e: OSError) -> None:
        rel = os.path.relpath(getattr(e, "filename", root) or root, root)
        if scan_bytes(rel.encode("utf-8", "surrogateescape"), matchers):
            rel = "[name withheld]"
        errors.append(f"{rel}: cannot list ({e.strerror})")

    files_seen = 0
    for dirpath, dirnames, filenames in os.walk(root, onerror=onerror, followlinks=False):
        for name in list(dirnames) + filenames:
            path = os.path.join(dirpath, name)
            rel = os.path.relpath(path, root)
            name_hits = scan_bytes(rel.encode("utf-8", "surrogateescape"), matchers)
            if name_hits:
                # Never echo a name that itself holds the identifying text.
                rel = "[name withheld]"
            for hit in name_hits:
                findings.append(f"{rel}: file name, {hit}")
            try:
                st = os.lstat(path)
            except OSError as e:
                errors.append(f"{rel}: cannot stat ({e.strerror})")
                continue
            if stat.S_ISLNK(st.st_mode):
                try:
                    target = os.readlink(path)
                except OSError as e:
                    errors.append(f"{rel}: cannot read link ({e.strerror})")
                    continue
                for hit in scan_bytes(target.encode("utf-8", "surrogateescape"), matchers):
                    findings.append(f"{rel}: symlink target, {hit}")
                continue
            if stat.S_ISDIR(st.st_mode):
                continue
            if not stat.S_ISREG(st.st_mode):
                errors.append(f"{rel}: not a regular file")
                continue
            files_seen += 1
            try:
                with open(path, "rb") as f:
                    data = f.read()
            except OSError as e:
                errors.append(f"{rel}: cannot read ({e.strerror})")
                continue
            for hit in scan_bytes(data, matchers):
                findings.append(f"{rel}: {hit}")
            named = name.lower().endswith(COMPRESSED_SUFFIXES)
            if named or data[:2] == GZIP_MAGIC:
                try:
                    inner = inflate(data)
                except (zlib.error, InspectionError) as e:
                    if named:
                        errors.append(f"{rel}: cannot decompress to inspect ({e})")
                    continue
                for hit in scan_bytes(inner, matchers):
                    findings.append(f"{rel}: compressed content, {hit}")
    if files_seen == 0 and not errors:
        errors.append("the app folder has no files")
    return findings, errors


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(
        description="Fail-closed check for personal build paths in a staged iOS app."
    )
    ap.add_argument("app", help="staged Runner.app folder to inspect")
    ap.add_argument(
        "--account-home",
        help="home folder to look for instead of the account's real one (tests)",
    )
    args = ap.parse_args(argv)
    extra = [t for t in os.environ.get("MAIAN_PRIVACY_TERMS", "").split("\n") if t.strip()]
    matchers = compile_matchers(build_terms(args.account_home, extra))
    try:
        findings, errors = scan_tree(args.app, matchers)
    except Exception as e:  # anything unexpected is an inspection failure
        print(f"privacy check: inspection failed: {type(e).__name__}", file=sys.stderr)
        return 2
    for f in findings:
        print(f"privacy check: identifying path in {f}", file=sys.stderr)
    for e in errors:
        print(f"privacy check: {e}", file=sys.stderr)
    if errors:
        print(f"privacy check: FAILED, {len(errors)} file(s) could not be inspected", file=sys.stderr)
        return 2
    if findings:
        print(f"privacy check: FAILED, {len(findings)} finding(s)", file=sys.stderr)
        return 1
    print("privacy check: clean")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
