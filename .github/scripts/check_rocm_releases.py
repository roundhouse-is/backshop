#!/usr/bin/env python3
"""Find the newest TheRock ROCm SDK tarball for a family.

Supports GA versions (<major>.<minor>.<patch>, checked against
stable.repo.amd.com) and nightly versions (<major>.<minor>.<patch>a<YYYYMMDD>,
checked against nightly.repo.amd.com) within the pinned major series. Writes
latest_version and update_available to $GITHUB_OUTPUT when set.
"""

import argparse
import os
import re
import urllib.request

STABLE_TARBALL_URL = "https://stable.repo.amd.com/rocm/core/tarball/"
NIGHTLY_TARBALL_URL = "https://nightly.repo.amd.com/rocm/core/tarball/"

GA_RE = re.compile(r"^(\d+)\.(\d+)\.(\d+)$")
NIGHTLY_RE = re.compile(r"^(\d+)\.(\d+)\.(\d+)a(\d{8})$")


def fetch_index(url: str) -> str:
    req = urllib.request.Request(url, headers={"User-Agent": "backshop-rocm-check"})
    with urllib.request.urlopen(req, timeout=25) as resp:
        return resp.read().decode("utf-8", errors="replace")


def parse_ga(ver: str) -> tuple[int, int, int]:
    m = GA_RE.match(ver)
    if not m:
        raise ValueError(f"invalid GA version: {ver!r}")
    return int(m.group(1)), int(m.group(2)), int(m.group(3))


def parse_nightly(ver: str) -> tuple[int, int, int, int]:
    m = NIGHTLY_RE.match(ver)
    if not m:
        raise ValueError(f"invalid nightly version: {ver!r}")
    return int(m.group(1)), int(m.group(2)), int(m.group(3)), int(m.group(4))


def find_latest(family: str, current: str) -> str:
    fam = re.escape(family)
    if GA_RE.match(current):
        html = fetch_index(STABLE_TARBALL_URL)
        pattern = re.compile(rf"""therock-dist-linux-{fam}-(\d+\.\d+\.\d+)\.tar\.gz(?=["'<>\s]|$)""")
        candidates = set(pattern.findall(html))
        cur_key = parse_ga(current)
        newer = [
            v
            for v in candidates
            if parse_ga(v)[0] == cur_key[0] and parse_ga(v) > cur_key
        ]
        return max(newer, key=parse_ga) if newer else current

    if NIGHTLY_RE.match(current):
        html = fetch_index(NIGHTLY_TARBALL_URL)
        pattern = re.compile(
            rf"""therock-dist-linux-{fam}-(\d+\.\d+\.\d+a\d{{8}})\.tar\.gz(?=["'<>\s]|$)"""
        )
        candidates = set(pattern.findall(html))
        cur_key = parse_nightly(current)
        newer = [
            v
            for v in candidates
            if parse_nightly(v)[0] == cur_key[0] and parse_nightly(v) > cur_key
        ]
        return max(newer, key=parse_nightly) if newer else current

    raise SystemExit(f"unsupported ROCm version format: {current!r}")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--family", required=True, help="TheRock tarball family, e.g. multiarch")
    parser.add_argument("--current", required=True, help="pinned ROCm version, e.g. 10.2.0")
    args = parser.parse_args()

    latest = find_latest(args.family, args.current)
    update = latest != args.current
    print(f"{args.family}: pinned {args.current}, latest {latest}, update available: {update}")

    output = os.environ.get("GITHUB_OUTPUT")
    if output:
        with open(output, "a", encoding="utf-8") as f:
            f.write(f"latest_version={latest}\n")
            f.write(f"update_available={'true' if update else 'false'}\n")


if __name__ == "__main__":
    main()
