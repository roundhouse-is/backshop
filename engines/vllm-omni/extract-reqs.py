#!/usr/bin/env python3
"""Extract non-extra runtime requirements from a wheel, skipping base-image pins."""

import email
import sys
import zipfile

from packaging.requirements import Requirement

SKIP = {
    "torch",
    "torchvision",
    "torchaudio",
    "triton",
    "pytorch-triton-rocm",
    "vllm",
    "flash-attn",
    "amd-aiter",
    "xformers",
}
SKIP_PREFIXES = ("rocm", "nvidia-", "cuda-")


def norm(name: str) -> str:
    return name.lower().replace("_", "-")


def main() -> None:
    if len(sys.argv) != 2:
        raise SystemExit(f"usage: {sys.argv[0]} <wheel-path>")

    with zipfile.ZipFile(sys.argv[1]) as zf:
        meta_name = next(
            n for n in zf.namelist() if n.endswith(".dist-info/METADATA")
        )
        msg = email.message_from_bytes(zf.read(meta_name))

    seen: set[str] = set()
    for raw in msg.get_all("Requires-Dist") or []:
        req = Requirement(raw)
        if req.marker and not req.marker.evaluate({"extra": ""}):
            continue
        key = norm(req.name)
        if key in SKIP or key.startswith(SKIP_PREFIXES) or key in seen:
            continue
        seen.add(key)
        print(str(req))


if __name__ == "__main__":
    main()
