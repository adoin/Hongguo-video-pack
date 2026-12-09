#!/usr/bin/env python3
"""Pack playback-v5-constants.json into the existing API feed format.

The feed body is a schema 3 rule package whose rules version stays 0.0.0, so
it cannot replace a newer Hongputao rule pack. The resolver object carries the
exact constants bytes, a semver, and a sha256 digest. This script does not
publish or execute the GPL signer modules.
"""

from __future__ import annotations

import argparse
import base64
import hashlib
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CONSTANTS = ROOT / "assets" / "protocol" / "v5" / "playback-v5-constants.json"
VERSION_FILE = ROOT / "assets" / "protocol" / "v5" / "resolver-version.txt"
RULES_VERSION = "0.0.0"
MAX_PACKAGE_BYTES = 96 * 1024
VERSION_RE = re.compile(
    r"^(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})$"
)
HEX_RE = re.compile(r"^[a-fA-F0-9]+$")


def validate_constants(raw: bytes, version: str) -> None:
    if not VERSION_RE.fullmatch(version):
        raise SystemExit("resolver version must be x.y.z")
    try:
        data = json.loads(raw)
    except json.JSONDecodeError as error:
        raise SystemExit(f"constants are not JSON: {error}") from error
    if not isinstance(data, dict) or set(data) != {"magic", "key", "sbox", "hashTable"}:
        raise SystemExit("constants must contain exactly magic, key, sbox, hashTable")
    lengths = {"magic": 32, "key": 64, "sbox": 2048}
    for name, length in lengths.items():
        value = data[name]
        if not isinstance(value, str) or len(value) != length or not HEX_RE.fullmatch(value):
            raise SystemExit(f"invalid constants field {name}")
    table = data["hashTable"]
    if (
        not isinstance(table, list)
        or len(table) != 64
        or any(type(item) is not int or item < 0 or item > 0xFFFFFFFF for item in table)
    ):
        raise SystemExit("invalid constants hashTable")


def package_bytes(raw: bytes, version: str) -> bytes:
    validate_constants(raw, version)
    package = {
        "schema": 3,
        "version": RULES_VERSION,
        "search": {
            "path": "/api/search/result",
            "keyword": "query",
            "page": "page",
            "items": "searchList",
            "currentPage": "pageNum",
            "totalPages": "totalPages",
            "total": "totalCount",
        },
        "recommendations": {
            "path": "/detail",
            "series": "series_id",
            "group": "recommendationGroups",
            "items": "related_list",
        },
        "playback": ["openhongguo"],
        "theater": {"channel": "找剧"},
        "resolver": {
            "schema": 1,
            "version": version,
            "digest": "sha256:" + hashlib.sha256(raw).hexdigest(),
            "body": base64.b64encode(raw).decode("ascii"),
        },
    }
    encoded = json.dumps(package, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    if len(encoded) > MAX_PACKAGE_BYTES:
        raise SystemExit("resolver package exceeds 96 KiB")
    return encoded


def build_feed(
    raw: bytes | None = None,
    version: str | None = None,
) -> dict[str, str]:
    payload = CONSTANTS.read_bytes() if raw is None else raw
    label = VERSION_FILE.read_text(encoding="utf-8").strip() if version is None else version
    encoded = package_bytes(payload, label)
    return {
        "version": RULES_VERSION,
        "digest": "sha256:" + hashlib.sha256(encoded).hexdigest(),
        "body": base64.b64encode(encoded).decode("ascii"),
    }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--out",
        type=Path,
        help="Directory that receives feed.json",
    )
    parser.add_argument(
        "--stdout",
        action="store_true",
        help="Write the feed JSON to stdout",
    )
    args = parser.parse_args()
    text = json.dumps(build_feed(), ensure_ascii=False, separators=(",", ":"))
    if args.stdout:
        sys.stdout.write(text)
        return
    out = args.out or Path("dist/resolver")
    out.mkdir(parents=True, exist_ok=True)
    (out / "feed.json").write_text(text + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
