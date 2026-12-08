#!/usr/bin/env python3
"""Check that vLLM-stack native extensions fit this torch and GPU_TARGETS.

ABI: after torch is imported, every native extension must load with RTLD_NOW.
An extension compiled against a different torch fails on a missing c10/torch
symbol, which `import vllm` alone does not surface.

Coverage: every extension that carries HIP device code (.hip_fatbin) must
include each GPU target.

Arguments are package directories (an installed site-packages/vllm, or an
unpacked wheel). Run on the target ROCm SDK; no GPU is needed.
"""

import argparse
import ctypes
import os
import pathlib
import subprocess
import sys
import tempfile


def device_arches(so: pathlib.Path, bundler: str) -> set[str] | None:
    with tempfile.TemporaryDirectory() as tmp:
        fatbin = pathlib.Path(tmp, "fatbin")
        dump = subprocess.run(
            ["objcopy", "-O", "binary", "--only-section=.hip_fatbin", str(so), str(fatbin)],
            capture_output=True,
        )
        if dump.returncode or not fatbin.exists() or fatbin.stat().st_size == 0:
            return None
        listing = subprocess.run(
            [bundler, "--list", "--type=o", f"--input={fatbin}"],
            capture_output=True, text=True, check=True,
        ).stdout
    # Bundle ids look like hip-amdgcn-amd-amdhsa--gfx1150 or ...--gfx90a:xnack-
    return {line.split("--", 1)[1].split(":")[0] for line in listing.split() if "--gfx" in line}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--targets", required=True, help="GPU_TARGETS, ;-separated")
    parser.add_argument("--bundler", default="/opt/rocm/lib/llvm/bin/clang-offload-bundler")
    parser.add_argument("packages", nargs="+", type=pathlib.Path)
    args = parser.parse_args()

    import torch  # noqa: F401  extensions resolve their torch symbols against it

    targets = {t for t in args.targets.split(";") if t}
    failures = []
    for package in args.packages:
        for so in sorted(package.rglob("*.so")):
            name = so.relative_to(package.parent)
            try:
                ctypes.CDLL(str(so), mode=os.RTLD_NOW | os.RTLD_GLOBAL)
            except OSError as err:
                failures.append(f"{name}: does not load: {str(err).split(': ', 2)[-1]}")
                continue
            arches = device_arches(so, args.bundler)
            if arches is not None and not targets <= arches:
                failures.append(f"{name}: no device code for {', '.join(sorted(targets - arches))}")

    for failure in failures:
        print(f"vllm-check: {failure}", file=sys.stderr)
    print(f"vllm-check: {'FAIL' if failures else 'OK'} (torch {torch.__version__}, targets {args.targets})")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
