"""Refresh the cached Roblox API dump used by api_reference.py.

Usage:
    python fetch_api_dump.py
    python fetch_api_dump.py --input path/to/API-Dump.json
    python fetch_api_dump.py --out-dir path/to/data

Source: MaximumADHD/Roblox-Client-Tracker (roblox/API-Dump.json). This is a
reference snapshot, not a connection to the running Roblox client.
"""

from __future__ import annotations

import argparse
import gzip
import hashlib
import json
import sys
import urllib.error
import urllib.request
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

API_DUMP_URL = "https://raw.githubusercontent.com/MaximumADHD/Roblox-Client-Tracker/roblox/API-Dump.json"
COMMITS_URL = "https://api.github.com/repos/MaximumADHD/Roblox-Client-Tracker/commits?path=API-Dump.json&per_page=1"
PLAYER_VERSION_URL = "https://setup.rbxcdn.com/version"
STUDIO_VERSION_URL = "https://setup.rbxcdn.com/versionQTStudio"
USER_AGENT = "roblox-luau-mcp/0.1 (api reference snapshot tool)"


def _fetch_bytes(url: str, timeout: float = 60.0) -> bytes:
    request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(request, timeout=timeout) as response:
        return response.read()


def _fetch_text(url: str, timeout: float = 30.0) -> str | None:
    try:
        return _fetch_bytes(url, timeout=timeout).decode("utf-8", errors="replace").strip()
    except (urllib.error.URLError, TimeoutError, OSError):
        return None


def _fetch_commit_info() -> tuple[str | None, str | None]:
    try:
        payload = json.loads(_fetch_bytes(COMMITS_URL, timeout=30.0).decode("utf-8"))
        if isinstance(payload, list) and payload:
            commit = payload[0].get("commit", {})
            return payload[0].get("sha"), commit.get("committer", {}).get("date")
    except (urllib.error.URLError, TimeoutError, OSError, ValueError):
        pass
    return None, None


def refresh(out_dir: Path, input_path: Path | None = None) -> dict[str, Any]:
    if input_path is not None:
        raw_bytes = input_path.read_bytes()
    else:
        raw_bytes = _fetch_bytes(API_DUMP_URL)

    try:
        dump = json.loads(raw_bytes.decode("utf-8-sig"))
    except (UnicodeDecodeError, ValueError) as exc:
        raise RuntimeError(f"Downloaded API dump is not valid JSON: {exc}") from exc
    classes = dump.get("Classes")
    enums = dump.get("Enums")
    if not isinstance(classes, list) or not isinstance(enums, list):
        raise RuntimeError("API dump JSON does not contain Classes/Enums lists")

    out_dir.mkdir(parents=True, exist_ok=True)
    raw_sha256 = hashlib.sha256(raw_bytes).hexdigest()
    gz_path = out_dir / "API-Dump.json.gz"
    # mtime=0 keeps the compressed bytes reproducible for the same input.
    with gzip.GzipFile(filename="API-Dump.json", mode="wb", fileobj=gz_path.open("wb"), mtime=0) as gz:
        gz.write(raw_bytes)

    commit_sha, commit_date = _fetch_commit_info()
    player_version = _fetch_text(PLAYER_VERSION_URL)
    studio_version = _fetch_text(STUDIO_VERSION_URL)

    meta = {
        "source": API_DUMP_URL,
        "source_repo": "MaximumADHD/Roblox-Client-Tracker",
        "source_path": "API-Dump.json",
        "tracker_commit": commit_sha,
        "tracker_commit_date": commit_date,
        "fetched_utc": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "player_version": player_version,
        "studio_version": studio_version,
        "class_count": len(classes),
        "enum_count": len(enums),
        "uncompressed_bytes": len(raw_bytes),
        "uncompressed_sha256": raw_sha256,
        "compressed_file": gz_path.name,
        "note": "Reference snapshot from Roblox-Client-Tracker; not read from a live client.",
    }
    meta_path = out_dir / "API-Dump.meta.json"
    meta_path.write_text(json.dumps(meta, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    return meta


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out-dir", type=Path, default=Path(__file__).resolve().parent / "data")
    parser.add_argument("--input", type=Path, default=None, help="Use a local API-Dump.json instead of downloading")
    args = parser.parse_args(argv)
    try:
        meta = refresh(args.out_dir, args.input)
    except Exception as exc:  # noqa: BLE001 - CLI should print a clean failure and exit non-zero
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1
    print(f"Saved API snapshot to {args.out_dir}")
    print(json.dumps(meta, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
