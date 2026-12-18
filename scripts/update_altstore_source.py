#!/usr/bin/env python3
"""Update and validate the Mai An AltStore v2 / SideStore source JSON feed.

Zero external dependencies (Python 3 standard library only).

Example:
  scripts/update_altstore_source.py \
    --version 5.3.0 \
    --build 42 \
    --ipa /tmp/maian-ios-release/Mai-An-5.3.0-42-ios-arm64-unsigned.ipa \
    --download-url https://github.com/cmitsakopoulos/Mai-An-Lab/releases/download/v5.3.0/Mai-An-5.3.0-42-ios-arm64-unsigned.ipa \
    --notes "iOS 5.3 release with Friends, Together, Party, and Companion sync."
"""

from __future__ import annotations

import argparse
import datetime
import hashlib
import json
import os
import plistlib
import re
import sys
import tempfile
import urllib.parse
import zipfile
from pathlib import Path
from typing import Any

DEFAULT_BUNDLE_ID = "com.mitsakopoulos.maianlab.soulseekpreview"
DEFAULT_MIN_OS = "17.0"
GITHUB_RELEASES_BASE = "https://github.com/cmitsakopoulos/Mai-An-Lab/releases/download"

VALID_CATEGORIES = {
    "developer",
    "entertainment",
    "games",
    "lifestyle",
    "other",
    "photo-video",
    "social",
    "utilities",
}

HEX_SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
HEX_COLOR_RE = re.compile(r"^#[0-9A-Fa-f]{6}$")


def compute_sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def verify_sibling_sha256(ipa_path: Path, actual_sha256: str) -> None:
    sha_file = Path(f"{ipa_path}.sha256")
    if not sha_file.is_file():
        return
    content = sha_file.read_text(encoding="utf-8").strip()
    if not content:
        raise ValueError(f"Sibling checksum file is empty: {sha_file}")
    recorded = content.split()[0].lower()
    if recorded != actual_sha256:
        raise ValueError(
            f"SHA-256 mismatch between {ipa_path.name} ({actual_sha256}) "
            f"and {sha_file.name} ({recorded})"
        )


def inspect_ipa_plist(ipa_path: Path) -> dict[str, Any]:
    with zipfile.ZipFile(ipa_path, "r") as zf:
        plist_members = [
            name
            for name in zf.namelist()
            if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", name)
        ]
        if not plist_members:
            raise ValueError(f"{ipa_path} does not contain Payload/<App>.app/Info.plist")
        with zf.open(plist_members[0]) as pf:
            data = plistlib.load(pf)
            if not isinstance(data, dict):
                raise ValueError(f"Invalid Info.plist inside {ipa_path}")
            return data


def validate_https_url(url: str, field_name: str) -> None:
    parsed = urllib.parse.urlparse(url)
    if parsed.scheme != "https" or not parsed.netloc:
        raise ValueError(f"{field_name} must be a valid https:// URL (got: {url!r})")


def validate_iso8601_date(date_str: str, field_name: str) -> None:
    normalized = date_str[:-1] + "+00:00" if date_str.endswith("Z") else date_str
    try:
        if len(date_str) == 10:
            datetime.date.fromisoformat(date_str)
        else:
            datetime.datetime.fromisoformat(normalized)
    except ValueError as exc:
        raise ValueError(f"{field_name} is not a valid ISO-8601 date/timestamp: {date_str!r}") from exc


def validate_source(data: dict[str, Any], require_versions: bool = False) -> list[str]:
    errors: list[str] = []

    def check(cond: bool, msg: str) -> None:
        if not cond:
            errors.append(msg)

    check(isinstance(data, dict), "Top-level JSON must be an object")
    if not isinstance(data, dict):
        return errors

    for key in ("name", "identifier", "subtitle", "sourceURL"):
        val = data.get(key)
        check(isinstance(val, str) and bool(val.strip()), f"Top-level '{key}' must be a non-empty string")

    if isinstance(data.get("sourceURL"), str):
        try:
            validate_https_url(data["sourceURL"], "sourceURL")
        except ValueError as e:
            errors.append(str(e))

    if "iconURL" in data:
        try:
            validate_https_url(str(data["iconURL"]), "iconURL")
        except ValueError as e:
            errors.append(str(e))

    if "tintColor" in data:
        check(
            isinstance(data["tintColor"], str) and bool(HEX_COLOR_RE.match(data["tintColor"])),
            f"Top-level 'tintColor' must be a 6-digit hex color (got {data.get('tintColor')!r})",
        )

    apps = data.get("apps")
    check(isinstance(apps, list) and len(apps) > 0, "Top-level 'apps' must be a non-empty array")
    if not isinstance(apps, list):
        return errors

    for idx, app in enumerate(apps):
        prefix = f"apps[{idx}]"
        check(isinstance(app, dict), f"{prefix} must be an object")
        if not isinstance(app, dict):
            continue

        for key in (
            "name",
            "bundleIdentifier",
            "developerName",
            "subtitle",
            "localizedDescription",
            "iconURL",
            "tintColor",
        ):
            val = app.get(key)
            check(isinstance(val, str) and bool(val.strip()), f"{prefix}.{key} must be a non-empty string")

        if isinstance(app.get("iconURL"), str):
            try:
                validate_https_url(app["iconURL"], f"{prefix}.iconURL")
            except ValueError as e:
                errors.append(str(e))

        if isinstance(app.get("tintColor"), str):
            check(
                bool(HEX_COLOR_RE.match(app["tintColor"])),
                f"{prefix}.tintColor must be a 6-digit hex color (got {app['tintColor']!r})",
            )

        if "category" in app:
            check(
                app["category"] in VALID_CATEGORIES,
                f"{prefix}.category must be one of {sorted(VALID_CATEGORIES)} (got {app['category']!r})",
            )

        perms = app.get("appPermissions")
        check(isinstance(perms, dict), f"{prefix}.appPermissions must be an object")
        if isinstance(perms, dict):
            ent = perms.get("entitlements")
            priv = perms.get("privacy")
            check(
                isinstance(ent, list) and all(isinstance(x, str) and x.strip() for x in ent),
                f"{prefix}.appPermissions.entitlements must be a list of non-empty strings",
            )
            check(
                isinstance(priv, dict)
                and all(
                    isinstance(k, str) and k.strip() and isinstance(v, str) and v.strip()
                    for k, v in priv.items()
                ),
                f"{prefix}.appPermissions.privacy must map permission keys to non-empty descriptions",
            )

        versions = app.get("versions")
        check(isinstance(versions, list), f"{prefix}.versions must be an array")
        if isinstance(versions, list):
            if require_versions:
                check(len(versions) > 0, f"{prefix}.versions must contain at least one release")
            seen_pairs: set[tuple[str, str]] = set()
            for v_idx, ver in enumerate(versions):
                v_prefix = f"{prefix}.versions[{v_idx}]"
                check(isinstance(ver, dict), f"{v_prefix} must be an object")
                if not isinstance(ver, dict):
                    continue
                for key in (
                    "version",
                    "buildVersion",
                    "date",
                    "localizedDescription",
                    "downloadURL",
                    "sha256",
                    "minOSVersion",
                ):
                    val = ver.get(key)
                    check(
                        isinstance(val, str) and bool(val.strip()),
                        f"{v_prefix}.{key} must be a non-empty string",
                    )
                if isinstance(ver.get("date"), str):
                    try:
                        validate_iso8601_date(ver["date"], f"{v_prefix}.date")
                    except ValueError as e:
                        errors.append(str(e))
                if isinstance(ver.get("downloadURL"), str):
                    try:
                        validate_https_url(ver["downloadURL"], f"{v_prefix}.downloadURL")
                    except ValueError as e:
                        errors.append(str(e))
                size = ver.get("size")
                check(
                    isinstance(size, int) and not isinstance(size, bool) and size > 0,
                    f"{v_prefix}.size must be a positive integer (bytes)",
                )
                sha = ver.get("sha256")
                if isinstance(sha, str):
                    check(
                        bool(HEX_SHA256_RE.match(sha)),
                        f"{v_prefix}.sha256 must be a 64-char lowercase hex string",
                    )
                pair = (str(ver.get("version", "")), str(ver.get("buildVersion", "")))
                check(
                    pair not in seen_pairs,
                    f"{v_prefix} duplicates version={pair[0]!r} buildVersion={pair[1]!r}",
                )
                seen_pairs.add(pair)

    return errors


def find_target_app(source: dict[str, Any], bundle_id: str) -> dict[str, Any]:
    apps = source.get("apps")
    if not isinstance(apps, list) or not apps:
        raise ValueError("Source JSON contains no apps")
    for app in apps:
        if isinstance(app, dict) and app.get("bundleIdentifier") == bundle_id:
            return app
    raise ValueError(f"App with bundleIdentifier {bundle_id!r} not found in source JSON")


def write_json_atomic(path: Path, data: dict[str, Any]) -> None:
    encoded = json.dumps(data, indent=2, ensure_ascii=False) + "\n"
    fd, tmp_name = tempfile.mkstemp(prefix=f".{path.name}.", suffix=".tmp", dir=str(path.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(encoded)
        os.replace(tmp_name, path)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


def parse_args(argv: list[str]) -> argparse.Namespace:
    repo_root = Path(__file__).resolve().parent.parent
    default_source = repo_root / "docs" / "altstore-source.json"

    parser = argparse.ArgumentParser(
        description="Update and validate Mai An's AltStore v2 / SideStore source JSON."
    )
    parser.add_argument(
        "--source",
        type=Path,
        default=default_source,
        help=f"Path to AltStore source JSON (default: {default_source})",
    )
    parser.add_argument("--version", help="Marketing version string, e.g. 5.3.0")
    parser.add_argument("--build", help="Build version string, e.g. 42")
    parser.add_argument("--ipa", type=Path, help="Path to the unsigned .ipa file")
    parser.add_argument(
        "--download-url",
        help=(
            "Direct HTTPS download URL for the .ipa "
            "(default: GitHub Releases URL for cmitsakopoulos/Mai-An-Lab)"
        ),
    )
    parser.add_argument("--notes", help="Release notes for this version entry")
    parser.add_argument("--notes-file", type=Path, help="Read release notes from a text/markdown file")
    parser.add_argument(
        "--min-os-version",
        default=DEFAULT_MIN_OS,
        help=f"Minimum iOS version (default: {DEFAULT_MIN_OS})",
    )
    parser.add_argument(
        "--date",
        help="ISO-8601 UTC release timestamp (default: current UTC time, YYYY-MM-DDTHH:MM:SSZ)",
    )
    parser.add_argument(
        "--bundle-id",
        default=DEFAULT_BUNDLE_ID,
        help=f"Target app bundleIdentifier in source JSON (default: {DEFAULT_BUNDLE_ID})",
    )
    parser.add_argument(
        "--skip-ipa-plist-check",
        action="store_true",
        help="Skip verifying --version/--build/--bundle-id against Info.plist inside the .ipa",
    )
    parser.add_argument(
        "--validate-only",
        action="store_true",
        help="Only validate --source against the AltStore v2 / SideStore schema without modifying it",
    )
    parser.add_argument(
        "--require-versions",
        action="store_true",
        help="With --validate-only, also require at least one entry in apps[].versions",
    )
    return parser.parse_args(argv)


def main(argv: list[str]) -> int:
    args = parse_args(argv)

    if not args.source.is_file():
        print(f"ERROR: Source JSON not found: {args.source}", file=sys.stderr)
        return 1

    try:
        source = json.loads(args.source.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        print(f"ERROR: Invalid JSON in {args.source}: {exc}", file=sys.stderr)
        return 1

    if args.validate_only:
        errors = validate_source(source, require_versions=args.require_versions)
        if errors:
            print(f"Validation FAILED for {args.source}:", file=sys.stderr)
            for err in errors:
                print(f"  - {err}", file=sys.stderr)
            return 1
        print(f"Validation OK: {args.source}")
        return 0

    missing = [name for name, val in (("--version", args.version), ("--build", args.build), ("--ipa", args.ipa)) if not val]
    if missing:
        print(f"ERROR: Missing required arguments: {', '.join(missing)}", file=sys.stderr)
        return 2

    if args.notes and args.notes_file:
        print("ERROR: Pass either --notes or --notes-file, not both", file=sys.stderr)
        return 2

    ipa_path: Path = args.ipa
    if not ipa_path.is_file():
        print(f"ERROR: IPA file not found: {ipa_path}", file=sys.stderr)
        return 1

    version = str(args.version).strip()
    build_version = str(args.build).strip()
    if not version or not build_version:
        print("ERROR: --version and --build must be non-empty", file=sys.stderr)
        return 2

    ipa_size = ipa_path.stat().st_size
    if ipa_size <= 0:
        print(f"ERROR: IPA file is empty: {ipa_path}", file=sys.stderr)
        return 1

    ipa_sha256 = compute_sha256(ipa_path)
    try:
        verify_sibling_sha256(ipa_path, ipa_sha256)
    except ValueError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1

    if not args.skip_ipa_plist_check:
        try:
            plist = inspect_ipa_plist(ipa_path)
        except (ValueError, zipfile.BadZipFile) as exc:
            print(f"ERROR: Could not inspect IPA Info.plist: {exc}", file=sys.stderr)
            return 1

        plist_ver = str(plist.get("CFBundleShortVersionString", ""))
        plist_build = str(plist.get("CFBundleVersion", ""))
        plist_bundle = str(plist.get("CFBundleIdentifier", ""))
        if plist_ver != version:
            print(
                f"ERROR: --version {version!r} does not match IPA Info.plist CFBundleShortVersionString {plist_ver!r}",
                file=sys.stderr,
            )
            return 1
        if plist_build != build_version:
            print(
                f"ERROR: --build {build_version!r} does not match IPA Info.plist CFBundleVersion {plist_build!r}",
                file=sys.stderr,
            )
            return 1
        if plist_bundle != args.bundle_id:
            print(
                f"ERROR: --bundle-id {args.bundle_id!r} does not match IPA Info.plist CFBundleIdentifier {plist_bundle!r}",
                file=sys.stderr,
            )
            return 1

    download_url = (
        args.download_url.strip()
        if args.download_url
        else f"{GITHUB_RELEASES_BASE}/v{version}/{ipa_path.name}"
    )
    try:
        validate_https_url(download_url, "--download-url")
    except ValueError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1

    if args.date:
        release_date = args.date.strip()
        try:
            validate_iso8601_date(release_date, "--date")
        except ValueError as exc:
            print(f"ERROR: {exc}", file=sys.stderr)
            return 1
    else:
        release_date = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

    if args.notes_file:
        if not args.notes_file.is_file():
            print(f"ERROR: Notes file not found: {args.notes_file}", file=sys.stderr)
            return 1
        notes = args.notes_file.read_text(encoding="utf-8").strip()
    elif args.notes:
        notes = args.notes.strip()
    else:
        notes = f"Mai An {version} (build {build_version})."

    if not notes:
        print("ERROR: Release notes must not be empty", file=sys.stderr)
        return 2

    try:
        target_app = find_target_app(source, args.bundle_id)
    except ValueError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1

    versions = target_app.setdefault("versions", [])
    if not isinstance(versions, list):
        print("ERROR: Target app 'versions' field is not a list", file=sys.stderr)
        return 1

    new_entry = {
        "version": version,
        "buildVersion": build_version,
        "date": release_date,
        "localizedDescription": notes,
        "downloadURL": download_url,
        "size": ipa_size,
        "sha256": ipa_sha256,
        "minOSVersion": args.min_os_version.strip(),
    }

    existing_index = next(
        (
            i
            for i, entry in enumerate(versions)
            if isinstance(entry, dict)
            and str(entry.get("version", "")) == version
            and str(entry.get("buildVersion", "")) == build_version
        ),
        None,
    )

    if existing_index is not None:
        versions.pop(existing_index)
        action = "Updated existing"
    else:
        action = "Prepended new"

    versions.insert(0, new_entry)

    errors = validate_source(source, require_versions=True)
    if errors:
        print("ERROR: Updated source JSON failed schema validation:", file=sys.stderr)
        for err in errors:
            print(f"  - {err}", file=sys.stderr)
        return 1

    write_json_atomic(args.source, source)

    print(f"{action} release in {args.source}:")
    print(f"  Version:      {version} (build {build_version})")
    print(f"  Date:         {release_date}")
    print(f"  Size:         {ipa_size} bytes")
    print(f"  SHA-256:      {ipa_sha256}")
    print(f"  Download URL: {download_url}")
    print(f"  Total builds: {len(versions)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
