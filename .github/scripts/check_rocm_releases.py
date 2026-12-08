#!/usr/bin/env python3
"""Find the newest TheRock ROCm SDK nightly tarball for a family.

Nightly versions are <series>a<YYYYMMDD>. Probes dates from tomorrow back to
the current pin and stops at the first published tarball. Writes
latest_version and update_available to $GITHUB_OUTPUT when set.
"""

import argparse
import datetime
import os
import urllib.request

BASE_URLS = (
    "https://rocm.nightlies.amd.com/tarball-multi-arch/",
    "https://rocm.nightlies.amd.com/tarball/",
)


def tarball_exists(family: str, version: str) -> bool:
    name = f"therock-dist-linux-{family}-{version}.tar.gz"
    for base in BASE_URLS:
        req = urllib.request.Request(base + name, method="HEAD")
        try:
            with urllib.request.urlopen(req, timeout=10) as resp:
                if resp.status == 200:
                    return True
        except OSError:
            continue
    return False


def find_latest(family: str, current: str) -> str:
    series, sep, stamp = current.rpartition("a")
    if not sep:
        raise SystemExit(f"not a nightly version: {current!r}")
    pinned = datetime.datetime.strptime(stamp, "%Y%m%d").date()
    day = datetime.date.today() + datetime.timedelta(days=1)
    while day > pinned:
        candidate = f"{series}a{day:%Y%m%d}"
        if tarball_exists(family, candidate):
            return candidate
        day -= datetime.timedelta(days=1)
    return current


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--family", required=True, help="TheRock tarball family, e.g. multiarch")
    parser.add_argument("--current", required=True, help="pinned nightly version, e.g. 10.1.0a20260822")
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
