#!/usr/bin/env python3
"""Find the newest prebuilt vLLM wheel and torch pair that pass vllm-check.py.

Run by `make vllm-candidates` inside the rocm-build base for GPU_TARGETS, so
the check uses the same SDK the images ship. Lists AMD's vLLM wheels for the
torch nightly's ROCm series and the torch builds for that nightly, tries each
wheel (newest first) against each torch (newest first), and prints the
versions/amd.mk pins for the first pair that passes.
"""

import argparse
import json
import pathlib
import re
import subprocess
import sys
import urllib.parse
import urllib.request
import zipfile

from packaging.version import Version

HERE = pathlib.Path(__file__).resolve().parent


def listing(url: str) -> list[str]:
    with urllib.request.urlopen(url, timeout=60) as resp:
        html = resp.read().decode()
    return sorted({urllib.parse.unquote(m) for m in re.findall(r'href="(?:[^"]*/)?([^"/]+\.whl)', html)})


def fetch(url: str, dest: pathlib.Path) -> pathlib.Path:
    if not dest.exists():
        print(f"  downloading {dest.name}", file=sys.stderr)
        tmp = dest.with_suffix(".part")
        urllib.request.urlretrieve(url, tmp)
        tmp.rename(dest)
    return dest


def uv(*args: str) -> subprocess.CompletedProcess:
    return subprocess.run([sys.executable, "-m", "uv", *args], capture_output=True, text=True)


def first_loading(args, torch_dir: pathlib.Path, deps: pathlib.Path, package: str, versions: list[str]) -> str | None:
    """Newest version of package whose native extensions load against torch_dir."""
    for version in versions:
        target = args.cache / f"{package}-{version}"
        if not target.exists() and uv("pip", "install", "-q", "--no-deps", "--target", str(target),
                                      "--index-url", args.index, f"{package}=={version}").returncode:
            continue
        if check(args, torch_dir, deps, target / package).returncode == 0:
            return version
    return None


def check(args, torch_dir: pathlib.Path, deps: pathlib.Path, package_dir: pathlib.Path) -> subprocess.CompletedProcess:
    return subprocess.run(
        [sys.executable, str(HERE / "vllm-check.py"), "--targets", args.targets, str(package_dir)],
        env={"PYTHONPATH": f"{torch_dir}:{deps}", "PATH": "/usr/bin:/bin",
             "LD_LIBRARY_PATH": "/opt/rocm/lib:/opt/rocm/lib/llvm/lib:/opt/rocm/lib/rocm_sysdeps/lib:/opt/rocm/lib/host-math/lib"},
        capture_output=True, text=True)


def build_date(wheel: str) -> str:
    match = re.search(r"\.d(\d{8})-", wheel)
    return match.group(1) if match else ""


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--index", required=True, help="torch wheel index (GO_FORWARD_INDEX)")
    parser.add_argument("--frameworks", required=True, help="AMD vLLM frameworks index (GO_FORWARD_FRAMEWORKS)")
    parser.add_argument("--torch-rocm", required=True, help="ROCm nightly of the torch builds (GO_FORWARD_TORCH_ROCM)")
    parser.add_argument("--python", required=True, help="CPython version, e.g. 3.14")
    parser.add_argument("--targets", required=True, help="GPU_TARGETS, ;-separated")
    parser.add_argument("--cache", required=True, type=pathlib.Path)
    args = parser.parse_args()

    cp = "cp" + args.python.replace(".", "")
    series = ".".join(args.torch_rocm.split(".")[:2])
    local = f"+rocm{args.torch_rocm}"

    vllm_wheels = [w for w in listing(f"{args.frameworks}/vllm/")
                   if f"-{cp}-{cp}-" in w and f"+rocm{series}." in w]
    vllm_wheels.sort(key=build_date, reverse=True)

    def versions_of(package: str) -> list[str]:
        found = {w.split("-")[1] for w in listing(f"{args.index}{package}/") if f"-{cp}-" in w and w.split("-")[1].endswith(local)}
        return sorted(found, key=lambda v: Version(v), reverse=True)

    torches = versions_of("torch")
    print(f"vLLM wheels for ROCm {series} ({cp}): {len(vllm_wheels)}; torch builds for {args.torch_rocm}: {', '.join(torches)}")
    if not vllm_wheels or not torches:
        return 1

    deps = args.cache / "torch-deps"
    if not deps.exists():
        uv("pip", "install", "-q", "--target", str(deps), "typing_extensions", "sympy", "networkx",
           "jinja2", "filelock", "fsspec", "numpy")

    for wheel in vllm_wheels:
        url = f"{args.frameworks}/vllm/{urllib.parse.quote(wheel)}"
        unpacked = args.cache / wheel.removesuffix(".whl")
        if not unpacked.exists():
            with zipfile.ZipFile(fetch(url, args.cache / wheel)) as z:
                z.extractall(unpacked)
        for torch in torches:
            target = args.cache / f"torch-{torch}"
            if not target.exists():
                print(f"  installing torch {torch}", file=sys.stderr)
                done = uv("pip", "install", "-q", "--no-deps", "--target", str(target), "--index-url", args.index, f"torch=={torch}")
                if done.returncode:
                    print(done.stderr, file=sys.stderr)
                    continue
                for init in target.rglob("torch/_rocm_init.py"):
                    init.unlink()
            result = check(args, target, deps, unpacked / "vllm")
            print(f"{wheel}  x  torch {torch}: {'OK' if result.returncode == 0 else 'rejected'}")
            if result.returncode:
                continue

            meta = next(unpacked.glob("*.dist-info/METADATA")).read_text()
            aiter_req = re.search(r"^Requires-Dist: amd-aiter==(\S+)", meta, re.M)
            aiter = None
            if aiter_req:
                aiter = next((w for w in listing(f"{args.frameworks}/amd-aiter/")
                              if w.startswith(f"amd_aiter-{aiter_req.group(1)}-{cp}")), None)
            short = re.search(r"\.g([0-9a-f]+)\.", wheel).group(1)
            with urllib.request.urlopen(f"https://api.github.com/repos/vllm-project/vllm/commits/{short}", timeout=60) as resp:
                sha = json.load(resp)["sha"]
            vision = first_loading(args, target, deps, "torchvision", versions_of("torchvision"))
            audio = first_loading(args, target, deps, "torchaudio", versions_of("torchaudio"))

            print("\nversions/amd.mk pins:")
            print(f"GO_FORWARD_TORCH       := {torch.replace(local, '+rocm$(GO_FORWARD_TORCH_ROCM)')}")
            print(f"GO_FORWARD_TORCHVISION := {(vision or '<none resolves>').replace(local, '+rocm$(GO_FORWARD_TORCH_ROCM)')}")
            print(f"GO_FORWARD_TORCHAUDIO  := {(audio or '<none resolves>').replace(local, '+rocm$(GO_FORWARD_TORCH_ROCM)')}")
            print(f"GO_FORWARD_VLLM_WHL   := $(GO_FORWARD_FRAMEWORKS)/vllm/{urllib.parse.quote(wheel)}")
            print(f"GO_FORWARD_VLLM_REF   := {sha}")
            print(f"GO_FORWARD_AITER_WHL  := $(GO_FORWARD_FRAMEWORKS)/amd-aiter/{urllib.parse.quote(aiter) if aiter else '<not published>'}")
            return 0

    print("no prebuilt vLLM wheel passes for these GPU targets; `make vllm` will compile from source")
    return 1


if __name__ == "__main__":
    sys.exit(main())
