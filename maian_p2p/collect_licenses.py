#!/usr/bin/env python3
"""Collects third-party Rust crate licences for maian_p2p.

Runs `cargo metadata` on maian_p2p, walks every normal (runtime-linked)
dependency across all target platforms (macOS and Android), reads each crate's
LICENSE/COPYING/NOTICE files from the local Cargo registry cache, and writes a
single self-contained notice file:

  maian_p2p/THIRD_PARTY_LICENSES.txt
  mai_an_flutter/assets/licenses/maian_p2p_LICENSES.txt

Re-run whenever maian_p2p/Cargo.lock changes.
"""

from __future__ import annotations

import hashlib
import json
import os
import subprocess
import sys
from collections import defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parent
REPO = ROOT.parent
OUT_PATHS = [
    ROOT / "THIRD_PARTY_LICENSES.txt",
    REPO / "mai_an_flutter" / "assets" / "licenses" / "maian_p2p_LICENSES.txt",
]

# Licences of the C sources some crates carry, beside the crate's own.
BUNDLED = {"opusic-sys": ("opus/COPYING",)}

LICENSE_PREFIXES = ("license", "licence", "copying", "notice", "unlicense")


def cargo_env() -> dict[str, str]:
    env = os.environ.copy()
    extra = [
        "/opt/homebrew/opt/rustup/bin",
        "/usr/local/opt/rustup/bin",
        str(Path.home() / ".cargo" / "bin"),
    ]
    existing = [d for d in extra if os.path.isdir(d)]
    env["PATH"] = ":".join(existing + [env.get("PATH", "")])
    return env


def linked_package_ids(meta: dict) -> set[str]:
    """Return every package id reachable via normal dependencies from maian_p2p."""
    resolve = meta["resolve"]
    root_id = resolve["root"]
    nodes = {n["id"]: n for n in resolve["nodes"]}
    seen: set[str] = set()
    stack = [root_id]
    while stack:
        pid = stack.pop()
        if pid in seen:
            continue
        seen.add(pid)
        node = nodes[pid]
        for dep in node.get("deps", []):
            kinds = dep.get("dep_kinds", [])
            # Keep normal dependencies (kind is None); skip dev-only and build-only.
            if not kinds or any(k.get("kind") is None for k in kinds):
                stack.append(dep["pkg"])
    seen.discard(root_id)
    return seen


def find_license_files(pkg: dict) -> list[Path]:
    crate_dir = Path(pkg["manifest_path"]).parent
    found: list[Path] = []
    if pkg.get("license_file"):
        lf = (crate_dir / pkg["license_file"]).resolve()
        if lf.is_file():
            found.append(lf)
    found += [f for b in BUNDLED.get(pkg["name"], ()) if (f := crate_dir / b).is_file()]
    for entry in sorted(crate_dir.iterdir()):
        if not entry.is_file():
            continue
        low = entry.name.lower()
        if any(low == p or low.startswith(p + "-") or low.startswith(p + ".") or low.startswith(p + "_") for p in LICENSE_PREFIXES):
            if entry.resolve() not in {f.resolve() for f in found}:
                found.append(entry)
    return found


def normalize_text(text: str) -> str:
    lines = [line.rstrip() for line in text.replace("\r\n", "\n").replace("\r", "\n").split("\n")]
    return "\n".join(lines).strip()


TARGETS = ("aarch64-apple-darwin", "aarch64-linux-android")


def cargo_metadata_for(target: str) -> dict:
    raw = subprocess.check_output(
        [
            "cargo",
            "metadata",
            "--format-version",
            "1",
            "--locked",
            # The phone's Opus copies: only its library is built with them.
            *(("--features", "opus") if "android" in target else ()),
            "--filter-platform",
            target,
        ],
        cwd=ROOT,
        env=cargo_env(),
        text=True,
    )
    return json.loads(raw)


def main() -> int:
    pkg_by_id: dict[str, dict] = {}
    for target in TARGETS:
        meta = cargo_metadata_for(target)
        ids = linked_package_ids(meta)
        for p in meta["packages"]:
            # Our own crates (no registry source) aren't third-party.
            if p["id"] in ids and p.get("source"):
                pkg_by_id[p["id"]] = p

    pkgs = sorted(
        pkg_by_id.values(),
        key=lambda p: (p["name"].lower(), p["version"]),
    )

    missing_texts: list[str] = []
    # Map normalized license text hash -> (text, list[(crate_label, filename)])
    unique_texts: dict[str, tuple[str, list[tuple[str, str]]]] = {}

    index_lines: list[str] = []
    for p in pkgs:
        label = f"{p['name']} {p['version']}"
        spdx = p.get("license") or "(see license file)"
        repo = p.get("repository") or p.get("homepage") or ""
        index_lines.append(f"- {label} — {spdx}" + (f" — {repo}" if repo else ""))
        files = find_license_files(p)
        if not files:
            missing_texts.append(f"{label} ({spdx})")
            continue
        for f in files:
            text = normalize_text(f.read_text(encoding="utf-8", errors="replace"))
            if not text:
                continue
            digest = hashlib.sha256(text.encode("utf-8")).hexdigest()
            if digest not in unique_texts:
                unique_texts[digest] = (text, [])
            unique_texts[digest][1].append((label, f.name))

    out: list[str] = [
        "Third-Party Rust Crates in maian_p2p",
        "====================================",
        "",
        "maian_p2p is a native library bundled in Mai An (Android) and",
        "Mai An Companion (macOS) for end-to-end encrypted remote connections",
        "and QR pairing. It statically links the Rust crates listed below.",
        "",
        f"Total crates: {len(pkgs)}",
        "",
        "Crate Index",
        "-----------",
        *index_lines,
        "",
    ]

    if missing_texts:
        out += [
            "Crates without an embedded LICENSE file in their crate tarball",
            "(licensed under the SPDX expression shown in the index above):",
            *(f"- {m}" for m in missing_texts),
            "",
        ]

    # Sort unique license texts: shared boilerplate first (most crates), then alphabetical.
    ordered_texts = sorted(
        unique_texts.values(),
        key=lambda item: (-len(item[1]), item[1][0][0].lower(), item[1][0][1].lower()),
    )

    out += [
        "Full Licence and Notice Texts",
        "=============================",
        "",
    ]
    for text, holders in ordered_texts:
        grouped: dict[str, list[str]] = defaultdict(list)
        for crate_label, fname in holders:
            grouped[crate_label].append(fname)
        header_items = [
            f"{crate} ({', '.join(fnames)})" for crate, fnames in sorted(grouped.items(), key=lambda kv: kv[0].lower())
        ]
        out.append("-" * 72)
        out.append("Applies to: " + "; ".join(header_items))
        out.append("-" * 72)
        out.append(text)
        out.append("")

    content = "\n".join(out).rstrip() + "\n"
    for path in OUT_PATHS:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding="utf-8")
        print(f"Wrote {path} ({len(content):,} bytes, {len(pkgs)} crates, {len(ordered_texts)} unique texts)")

    if missing_texts:
        print(f"Note: {len(missing_texts)} crate(s) had no LICENSE file in tarball:", ", ".join(missing_texts))
    return 0


if __name__ == "__main__":
    sys.exit(main())
