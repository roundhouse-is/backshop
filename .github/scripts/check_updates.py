#!/usr/bin/env python3
"""Check upstream dependencies across backshop's three update tiers.

Tiers:
  1  Floating master/main engines (llamacpp, sdcpp, audiocpp on ROCm and Vulkan) vs GHCR labels
  2  Independent pins (Fedora digests, signed Koji Mesa, Copr NPU, PyPI wheels,
     and LUCEBOX_REF)
  3  Coupled stack (ROCm SDK, torch/torchvision/torchaudio, vLLM, AMD wheels,
     vLLM-Omni minor jumps, and FastFlowLM upstream vs Copr lag)

Modes:
  check             Check selected tiers and emit JSON, Markdown, and GITHUB_OUTPUT
  apply-tier2       Apply validated Tier 2 updates from JSON to pin files and docs
  affected-engines  Map changed pins between two git revisions to engine names
"""

from __future__ import annotations

import argparse
import base64
import hashlib
import json
import os
import re
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

STABLE_TARBALL_URL = "https://stable.repo.amd.com/rocm/core/tarball/"
NIGHTLY_TARBALL_URL = "https://nightly.repo.amd.com/rocm/core/tarball/"

PIN_FILES = (
    "versions/common.mk",
    "versions/amd.mk",
    "engines/lucebox/lucebox.mk",
)

DOC_SYNC_FILES = (
    "docs/reference/matrix-and-tags.md",
    "docs/reference/environment-variables.md",
)

CANONICAL_ENGINES = [
    "llamacpp",
    "llamacpp-vulkan",
    "sdcpp",
    "sdcpp-vulkan",
    "audiocpp",
    "audiocpp-vulkan",
    "flm",
    "flm-xrt",
    "pytorch",
    "infinity",
    "diffusers",
    "diffusers-video",
    "vllm",
    "vllm-omni",
    "lucebox",
    "loom",
    "loom-vulkan",
]

TIER1_SPECS = [
    ("llamacpp", "ggml-org/llama.cpp", "master", "llamacpp", "rocm"),
    ("llamacpp-vulkan", "ggml-org/llama.cpp", "master", "llamacpp", "vulkan"),
    ("sdcpp", "leejet/stable-diffusion.cpp", "master", "sdcpp", "rocm"),
    ("sdcpp-vulkan", "leejet/stable-diffusion.cpp", "master", "sdcpp", "vulkan"),
    ("audiocpp", "0xShug0/audio.cpp", "main", "audiocpp", "rocm"),
    ("audiocpp-vulkan", "0xShug0/audio.cpp", "main", "audiocpp", "vulkan"),
]

AFFECTED_MAP: dict[str, list[str] | str] = {
    "FEDORA_RUNTIME_BASE": "all",
    "FEDORA_VERSION": "all",
    "GO_FORWARD_VER": "all",
    "ROCM_VERSION": "all",
    "GPU_TARGETS": "all",
    "FEDORA_BUILD_BASE": [
        "llamacpp-vulkan",
        "sdcpp-vulkan",
        "audiocpp-vulkan",
        "flm",
        "flm-xrt",
        "loom",
        "loom-vulkan",
    ],
    "MESA_VERSION": ["llamacpp-vulkan", "sdcpp-vulkan", "audiocpp-vulkan", "loom-vulkan"],
    "MESA_KOJI": ["llamacpp-vulkan", "sdcpp-vulkan", "audiocpp-vulkan", "loom-vulkan"],
    "MESA_SIGNING_KEY": ["llamacpp-vulkan", "sdcpp-vulkan", "audiocpp-vulkan", "loom-vulkan"],
    "COPR_URL": ["flm", "flm-xrt"],
    "COPR_KEY_URL": ["flm", "flm-xrt"],
    "COPR_KEY_FPR": ["flm", "flm-xrt"],
    "ENABLE_CDNA": "all",
    "CDNA_TARGETS": "all",
    "GO_FORWARD_SERIES": "all",
    "FLM_VERSION": ["flm", "flm-xrt"],
    "HRX_VERSION": ["flm"],
    "XRT_VERSION": ["flm-xrt"],
    "LOOM_VERSION": ["loom", "loom-vulkan"],
    "LOOM_WHL_URL": ["loom", "loom-vulkan"],
    "LOOM_WHL_SHA256": ["loom", "loom-vulkan"],
    "GO_FORWARD_TORCH": [
        "pytorch",
        "infinity",
        "diffusers",
        "diffusers-video",
        "vllm",
        "vllm-omni",
    ],
    "GO_FORWARD_TORCHVISION": [
        "pytorch",
        "infinity",
        "diffusers",
        "diffusers-video",
        "vllm",
        "vllm-omni",
    ],
    "GO_FORWARD_TORCHAUDIO": [
        "pytorch",
        "infinity",
        "diffusers",
        "diffusers-video",
        "vllm",
        "vllm-omni",
    ],
    "GO_FORWARD_TORCH_ROCM": [
        "pytorch",
        "infinity",
        "diffusers",
        "diffusers-video",
        "vllm",
        "vllm-omni",
    ],
    "GO_FORWARD_PY": [
        "pytorch",
        "infinity",
        "diffusers",
        "diffusers-video",
        "vllm",
        "vllm-omni",
    ],
    "GO_FORWARD_INDEX": [
        "pytorch",
        "infinity",
        "diffusers",
        "diffusers-video",
        "vllm",
        "vllm-omni",
    ],
    "GO_FORWARD_FRAMEWORKS": ["vllm", "vllm-omni"],
    "GO_FORWARD_VLLM_REF": ["vllm", "vllm-omni"],
    "GO_FORWARD_VLLM_WHL": ["vllm", "vllm-omni"],
    "GO_FORWARD_VLLM_PATCH": ["vllm", "vllm-omni"],
    "GO_FORWARD_AITER_WHL": ["vllm", "vllm-omni"],
    "FLASH_ATTN_WHL": ["vllm", "vllm-omni"],
    "VLLM_OMNI_VERSION": ["vllm-omni"],
    "VLLM_OMNI_WHL_URL": ["vllm-omni"],
    "VLLM_OMNI_WHL_SHA256": ["vllm-omni"],
    "INFINITY_VERSION": ["infinity"],
    "INFINITY_WHL_URL": ["infinity"],
    "INFINITY_WHL_SHA256": ["infinity"],
    "INFINITY_TRANSFORMERS": ["infinity"],
    "DIFFUSERS_VERSION": ["diffusers", "diffusers-video"],
    "DIFFUSERS_WHL_URL": ["diffusers", "diffusers-video"],
    "DIFFUSERS_WHL_SHA256": ["diffusers", "diffusers-video"],
    "LUCEBOX_REF": ["lucebox"],
    "LUCEBOX_REPO": ["lucebox"],
    "LUCEBOX_ENABLE_BSA": ["lucebox"],
}

PIN_FILE_OF: dict[str, str] = {
    "FEDORA_BUILD_BASE": "versions/common.mk",
    "FEDORA_RUNTIME_BASE": "versions/common.mk",
    "MESA_VERSION": "versions/common.mk",
    "FLM_VERSION": "versions/amd.mk",
    "HRX_VERSION": "versions/amd.mk",
    "XRT_VERSION": "versions/amd.mk",
    "LOOM_VERSION": "versions/amd.mk",
    "LOOM_WHL_URL": "versions/amd.mk",
    "LOOM_WHL_SHA256": "versions/amd.mk",
    "INFINITY_VERSION": "versions/amd.mk",
    "INFINITY_WHL_URL": "versions/amd.mk",
    "INFINITY_WHL_SHA256": "versions/amd.mk",
    "DIFFUSERS_VERSION": "versions/amd.mk",
    "DIFFUSERS_WHL_URL": "versions/amd.mk",
    "DIFFUSERS_WHL_SHA256": "versions/amd.mk",
    "VLLM_OMNI_VERSION": "versions/amd.mk",
    "VLLM_OMNI_WHL_URL": "versions/amd.mk",
    "VLLM_OMNI_WHL_SHA256": "versions/amd.mk",
    "LUCEBOX_REF": "engines/lucebox/lucebox.mk",
}

PIN_VALIDATORS: dict[str, re.Pattern[str]] = {
    "FEDORA_BUILD_BASE": re.compile(
        r"^registry\.fedoraproject\.org/fedora:[0-9]+@sha256:[0-9a-f]{64}$"
    ),
    "FEDORA_RUNTIME_BASE": re.compile(
        r"^registry\.fedoraproject\.org/fedora-minimal:[0-9]+@sha256:[0-9a-f]{64}$"
    ),
    "MESA_VERSION": re.compile(r"^[0-9]+(\.[0-9]+)+-[0-9]+\.fc[0-9]+$"),
    "FLM_VERSION": re.compile(r"^[0-9]+(\.[0-9]+)+-[0-9]+\.fc[0-9]+$"),
    "HRX_VERSION": re.compile(r"^[0-9]+(\.[0-9]+)+-[0-9]+\.fc[0-9]+$"),
    "XRT_VERSION": re.compile(r"^[0-9]+(\.[0-9]+)+-[0-9]+\.fc[0-9]+$"),
    "LOOM_VERSION": re.compile(r"^[0-9]+\.[0-9]+\.[0-9]+(?:\.post[0-9]+)?$"),
    "INFINITY_VERSION": re.compile(r"^[0-9]+\.[0-9]+\.[0-9]+(?:\.post[0-9]+)?$"),
    "DIFFUSERS_VERSION": re.compile(r"^[0-9]+\.[0-9]+\.[0-9]+(?:\.post[0-9]+)?$"),
    "VLLM_OMNI_VERSION": re.compile(
        r"^[0-9]+\.[0-9]+\.[0-9]+(?:(?:a|b|rc)[0-9]+)?(?:\.post[0-9]+)?$"
    ),
    "LOOM_WHL_URL": re.compile(r"^https://files\.pythonhosted\.org/packages/\S+\.whl$"),
    "INFINITY_WHL_URL": re.compile(
        r"^https://files\.pythonhosted\.org/packages/\S+\.whl$"
    ),
    "DIFFUSERS_WHL_URL": re.compile(
        r"^https://files\.pythonhosted\.org/packages/\S+\.whl$"
    ),
    "VLLM_OMNI_WHL_URL": re.compile(
        r"^https://files\.pythonhosted\.org/packages/\S+\.whl$"
    ),
    "LOOM_WHL_SHA256": re.compile(r"^[0-9a-f]{64}$"),
    "INFINITY_WHL_SHA256": re.compile(r"^[0-9a-f]{64}$"),
    "DIFFUSERS_WHL_SHA256": re.compile(r"^[0-9a-f]{64}$"),
    "VLLM_OMNI_WHL_SHA256": re.compile(r"^[0-9a-f]{64}$"),
    "LUCEBOX_REF": re.compile(r"^[0-9a-f]{40}$"),
}

EVR_VERSION_PINS = {
    "MESA_VERSION",
    "FLM_VERSION",
    "HRX_VERSION",
    "XRT_VERSION",
}

PLAIN_VERSION_PINS = {
    "LOOM_VERSION",
    "INFINITY_VERSION",
    "DIFFUSERS_VERSION",
}

SHA256_PINS = {
    "LOOM_WHL_SHA256",
    "INFINITY_WHL_SHA256",
    "DIFFUSERS_WHL_SHA256",
    "VLLM_OMNI_WHL_SHA256",
}

DIGEST_RE = re.compile(r"^sha256:[0-9a-f]{64}$")
SHA40_RE = re.compile(r"^[0-9a-f]{40}$")
GA_RE = re.compile(r"^(\d+)\.(\d+)\.(\d+)$")
NIGHTLY_RE = re.compile(r"^(\d+)\.(\d+)\.(\d+)a(\d{8})$")
RPM_EVR_RE = re.compile(r"^([0-9][0-9.]*)-([0-9][0-9.]*)\.fc([0-9]+)$")
MAKE_ASSIGN_RE = re.compile(r"^([A-Za-z_][A-Za-z0-9_]*)\s*([:?]=)\s*(.*)$")
MAKE_VAR_RE = re.compile(r"\$\(([A-Za-z_][A-Za-z0-9_]*)\)")
PEP440_RE = re.compile(
    r"^v?(?:(?P<epoch>\d+)!)?"
    r"(?P<release>\d+(?:\.\d+)*)"
    r"(?:(?P<pre_l>a|alpha|b|beta|rc|c|pre|preview)(?P<pre_n>\d+))?"
    r"(?:\.post(?P<post_n>\d+))?"
    r"(?:\.dev(?P<dev_n>\d+))?"
    r"(?:\+(?P<local>[A-Za-z0-9._-]+))?$",
    re.IGNORECASE,
)


@dataclass
class HttpResponse:
    body: bytes
    headers: dict[str, str] = field(default_factory=dict)
    status: int = 200

    def text(self) -> str:
        return self.body.decode("utf-8", errors="replace")

    def json(self) -> Any:
        return json.loads(self.text())


class HttpNotFoundError(Exception):
    pass


class HttpClient:
    """Minimal stdlib HTTP client with optional GitHub/GHCR auth."""

    def __init__(
        self,
        timeout: int = 20,
        github_token: str | None = None,
        ghcr_token: str | None = None,
    ) -> None:
        self.timeout = timeout
        self.github_token = github_token or ""
        self.ghcr_token = ghcr_token or ""
        self._ghcr_tokens: dict[str, str] = {}

    def build_request(self, url: str, headers: dict[str, str] | None = None) -> urllib.request.Request:
        req_headers = {"User-Agent": "backshop-update-check/1.0"}
        if headers:
            req_headers.update(headers)
        parsed = urllib.parse.urlparse(url)
        if (
            parsed.hostname == "api.github.com"
            and self.github_token
            and "Authorization" not in req_headers
        ):
            req_headers["Authorization"] = f"Bearer {self.github_token}"
            req_headers.setdefault("Accept", "application/vnd.github+json")
        auth = None
        for k in list(req_headers):
            if k.lower() == "authorization":
                auth = req_headers.pop(k)
        req = urllib.request.Request(url, headers=req_headers)
        if auth:
            # Keep credentials off cross-host redirects (e.g. GHCR blob storage).
            req.add_unredirected_header("Authorization", auth)
        return req

    def get(self, url: str, headers: dict[str, str] | None = None) -> HttpResponse:
        req = self.build_request(url, headers)
        try:
            with urllib.request.urlopen(req, timeout=self.timeout) as resp:
                hdrs = {k.lower(): v for k, v in resp.headers.items()}
                return HttpResponse(body=resp.read(), headers=hdrs, status=resp.status)
        except urllib.error.HTTPError as exc:
            if exc.code == 404:
                raise HttpNotFoundError(url) from exc
            raise

    def get_text(self, url: str, headers: dict[str, str] | None = None) -> str:
        return self.get(url, headers).text()

    def get_json(self, url: str, headers: dict[str, str] | None = None) -> Any:
        return self.get(url, headers).json()

    def ghcr_pull_token(self, repository: str) -> str:
        if repository in self._ghcr_tokens:
            return self._ghcr_tokens[repository]
        url = f"https://ghcr.io/token?scope=repository:{urllib.parse.quote(repository, safe='/')}:pull"
        try:
            token = self.get_json(url)["token"]
        except (urllib.error.HTTPError, KeyError):
            if not self.ghcr_token:
                raise
            basic = base64.b64encode(f"token:{self.ghcr_token}".encode()).decode("ascii")
            token = self.get_json(url, {"Authorization": f"Basic {basic}"})["token"]
        self._ghcr_tokens[repository] = token
        return token


def parse_make_pins_from_texts(texts: list[str]) -> dict[str, str]:
    raw: dict[str, str] = {}
    for text in texts:
        for line in text.splitlines():
            stripped = line.strip()
            if not stripped or stripped.startswith("#"):
                continue
            m = MAKE_ASSIGN_RE.match(stripped)
            if not m:
                continue
            name, op, val = m.group(1), m.group(2), m.group(3).strip()
            if op == "?=" and name in raw:
                continue
            raw[name] = val

    def expand(name: str, seen: frozenset[str] = frozenset()) -> str:
        if name in seen:
            return ""
        val = raw.get(name, "")
        return MAKE_VAR_RE.sub(
            lambda m: expand(m.group(1), seen | {name}) if m.group(1) in raw else m.group(0),
            val,
        )

    return {k: expand(k) for k in raw}


def derive_family(gpu_targets: str) -> str:
    def family_of(arch: str) -> str:
        if arch in {"gfx1100", "gfx1101", "gfx1102"}:
            return "gfx110X-all"
        if arch in {"gfx1200", "gfx1201"}:
            return "gfx120X-all"
        if arch in {"gfx1150", "gfx1151"}:
            return arch
        return "multiarch"

    families = sorted({family_of(t) for t in gpu_targets.split(";") if t})
    return families[0] if len(families) == 1 else "multiarch"


def load_pins(repo_root: Path) -> dict[str, str]:
    texts = [(repo_root / rel).read_text(encoding="utf-8") for rel in PIN_FILES]
    pins = parse_make_pins_from_texts(texts)
    targets = pins.get("GPU_TARGETS", "")
    pins["FAMILY"] = derive_family(targets)
    pins["ARCH_TAG"] = targets.replace(";", "-")
    return pins


def load_pins_from_git(repo_root: Path, rev: str) -> dict[str, str]:
    texts: list[str] = []
    for rel in PIN_FILES:
        proc = subprocess.run(
            ["git", "-C", str(repo_root), "show", f"{rev}:{rel}"],
            capture_output=True,
            text=True,
        )
        if proc.returncode == 0:
            texts.append(proc.stdout)
    return parse_make_pins_from_texts(texts)


def parse_pep440(version: str) -> tuple[Any, ...] | None:
    m = PEP440_RE.match(version.strip())
    if not m:
        return None
    epoch = int(m.group("epoch") or 0)
    release = tuple(int(p) for p in m.group("release").split("."))
    pre_l = m.group("pre_l")
    pre_n = m.group("pre_n")
    post_n = m.group("post_n")
    dev_n = m.group("dev_n")
    pre_map = {
        "a": 0,
        "alpha": 0,
        "b": 1,
        "beta": 1,
        "c": 2,
        "rc": 2,
        "pre": 2,
        "preview": 2,
    }
    if dev_n is not None and pre_l is None:
        stage = (0, int(dev_n))
    elif pre_l is not None:
        pre_rank = pre_map[pre_l.lower()]
        dev_part = (0, int(dev_n)) if dev_n is not None else (1, 0)
        stage = (1, pre_rank, int(pre_n), dev_part)
    elif post_n is not None:
        stage = (3, int(post_n))
    else:
        stage = (2, 0)
    # Pad release with trailing zeros only up to comparison? Tuples match cleanly for same-length semver;
    # normalize trailing zeros for exact PEP 440 equivalence (e.g. 1.0 == 1.0.0).
    rel_list = list(release)
    while len(rel_list) > 1 and rel_list[-1] == 0:
        rel_list.pop()
    return (epoch, tuple(rel_list), stage)


def is_prerelease_pep440(version: str) -> bool:
    m = PEP440_RE.match(version.strip())
    if not m:
        return True
    return m.group("pre_l") is not None or m.group("dev_n") is not None


def release_major_minor(version: str) -> tuple[int, int] | None:
    m = PEP440_RE.match(version.strip())
    if not m:
        return None
    parts = [int(p) for p in m.group("release").split(".")]
    if len(parts) < 2:
        return (parts[0], 0)
    return (parts[0], parts[1])


def parse_rpm_evr(evr: str) -> tuple[tuple[int, ...], tuple[int, ...], int] | None:
    m = RPM_EVR_RE.match(evr.strip())
    if not m:
        return None
    ver = tuple(int(p) for p in m.group(1).split("."))
    rel = tuple(int(p) for p in m.group(2).split("."))
    fc = int(m.group(3))
    return (ver, rel, fc)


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


def ghcr_image_revision(client: HttpClient, owner: str, repo: str, tag: str) -> str | None:
    repository = f"{owner}/{repo}"
    token = client.ghcr_pull_token(repository)
    hdr = {"Authorization": f"Bearer {token}"}
    accept = (
        "application/vnd.oci.image.index.v1+json, "
        "application/vnd.docker.distribution.manifest.list.v2+json, "
        "application/vnd.oci.image.manifest.v1+json, "
        "application/vnd.docker.distribution.manifest.v2+json"
    )
    try:
        man = client.get_json(
            f"https://ghcr.io/v2/{repository}/manifests/{tag}",
            {**hdr, "Accept": accept},
        )
    except HttpNotFoundError:
        return None
    if "manifests" in man and man["manifests"]:
        chosen = None
        for entry in man["manifests"]:
            plat = entry.get("platform") or {}
            if plat.get("os") == "linux" and plat.get("architecture") == "amd64":
                chosen = entry
                break
        chosen = chosen or man["manifests"][0]
        man = client.get_json(
            f"https://ghcr.io/v2/{repository}/manifests/{chosen['digest']}",
            {**hdr, "Accept": chosen.get("mediaType") or accept},
        )
    cfg_digest = man["config"]["digest"]
    cfg = client.get_json(f"https://ghcr.io/v2/{repository}/blobs/{cfg_digest}", hdr)
    labels = (cfg.get("config") or {}).get("Labels") or {}
    return labels.get("org.opencontainers.image.revision")


def check_tier1(pins: dict[str, str], owner: str, client: HttpClient) -> list[dict[str, Any]]:
    rocm_ver = pins.get("ROCM_VERSION") or pins["GO_FORWARD_VER"]
    arch_tag = pins["ARCH_TAG"]
    mesa_ver = pins["MESA_VERSION"]
    head_cache: dict[tuple[str, str], str] = {}
    items: list[dict[str, Any]] = []

    for engine, gh_repo, ref, ghcr_repo, backend in TIER1_SPECS:
        key = (gh_repo, ref)
        if key not in head_cache:
            head_cache[key] = client.get_json(
                f"https://api.github.com/repos/{gh_repo}/commits/{urllib.parse.quote(ref, safe='')}"
            )["sha"]
        upstream_sha = head_cache[key]
        if backend == "rocm":
            tag = f"rocm{rocm_ver}-{arch_tag}-{ref}"
        else:
            tag = f"vulkan-mesa{mesa_ver}-{ref}"
        published = ghcr_image_revision(client, owner, ghcr_repo, tag)
        stale = (not published) or (published == "unresolved") or (published != upstream_sha)
        items.append(
            {
                "engine": engine,
                "repo": gh_repo,
                "ref": ref,
                "image": f"ghcr.io/{owner}/{ghcr_repo}:{tag}",
                "published_revision": published,
                "upstream_revision": upstream_sha,
                "stale": stale,
            }
        )
    return items


def check_fedora_digest(client: HttpClient, repo: str, tag: str) -> str:
    accept = (
        "application/vnd.oci.image.index.v1+json, "
        "application/vnd.docker.distribution.manifest.list.v2+json"
    )
    resp = client.get(
        f"https://registry.fedoraproject.org/v2/{repo}/manifests/{tag}",
        {"Accept": accept},
    )
    digest = resp.headers.get("docker-content-digest") or (
        "sha256:" + hashlib.sha256(resp.body).hexdigest()
    )
    if not DIGEST_RE.match(digest):
        raise ValueError(f"invalid Fedora digest for {repo}:{tag}: {digest!r}")
    return digest


def find_latest_signed_mesa(
    client: HttpClient, mesa_koji: str, signing_key: str, fedora_ver: str
) -> str | None:
    base = mesa_koji.rstrip("/")
    html = client.get_text(f"{base}/")
    versions = sorted(
        set(re.findall(r'href="(\d+\.\d+\.\d+)/"', html)),
        key=lambda v: tuple(int(p) for p in v.split(".")),
        reverse=True,
    )
    candidates: list[tuple[tuple[tuple[int, ...], tuple[int, ...], int], str, str]] = []
    fc_pat = re.compile(rf'href="([^"/]+\.fc{re.escape(fedora_ver)})/"')
    for ver in versions[:10]:
        try:
            ver_html = client.get_text(f"{base}/{ver}/")
        except HttpNotFoundError:
            continue
        for rel in set(fc_pat.findall(ver_html)):
            evr = f"{ver}-{rel}"
            parsed = parse_rpm_evr(evr)
            if parsed:
                candidates.append((parsed, ver, rel))
    candidates.sort(key=lambda item: item[0], reverse=True)
    for _, ver, rel in candidates:
        evr = f"{ver}-{rel}"
        signed_url = f"{base}/{ver}/{rel}/data/signed/{signing_key}/x86_64/"
        try:
            signed_html = client.get_text(signed_url)
        except HttpNotFoundError:
            continue
        need_driver = f"mesa-vulkan-drivers-{evr}.x86_64.rpm"
        need_fs = f"mesa-filesystem-{evr}.x86_64.rpm"
        if need_driver in signed_html and need_fs in signed_html:
            return evr
    return None


def find_latest_copr_npu(
    client: HttpClient, copr_url: str, fedora_ver: str
) -> dict[str, str]:
    m = re.search(r"/results/([^/]+)/([^/]+)/?$", copr_url.strip())
    if not m:
        raise ValueError(f"cannot parse owner/project from COPR_URL: {copr_url!r}")
    owner, project = m.group(1), m.group(2)
    chroot = f"fedora-{fedora_ver}-x86_64"
    pkg_list = client.get_json(
        f"https://copr.fedorainfracloud.org/api_3/package/list"
        f"?ownername={urllib.parse.quote(owner)}"
        f"&projectname={urllib.parse.quote(project)}"
        f"&with_latest_succeeded_build=true"
    )
    mapping = {
        "fastflowlm": "FLM_VERSION",
        "hrx": "HRX_VERSION",
        "xrt": "XRT_VERSION",
    }
    found: dict[str, str] = {}
    for item in pkg_list.get("items") or []:
        pin_name = mapping.get(item.get("name", ""))
        if not pin_name:
            continue
        lb = (item.get("builds") or {}).get("latest_succeeded") or {}
        build_id = lb.get("id")
        src_ver = (lb.get("source_package") or {}).get("version")
        if not build_id or not src_ver:
            continue
        try:
            bc = client.get_json(
                f"https://copr.fedorainfracloud.org/api_3/build-chroot"
                f"?build_id={build_id}&chrootname={chroot}"
            )
        except HttpNotFoundError:
            continue
        if bc.get("state") != "succeeded":
            continue
        evr = f"{src_ver}.fc{fedora_ver}"
        if parse_rpm_evr(evr):
            found[pin_name] = evr
    return found


def find_pypi_wheel(
    client: HttpClient,
    package: str,
    suffix: str,
    *,
    allow_prerelease: bool = False,
    target_minor: tuple[int, int] | None = None,
) -> tuple[dict[str, str] | None, dict[str, str] | None]:
    """Return (best_match, newer_minor_match) for a PyPI package."""
    data = client.get_json(f"https://pypi.org/pypi/{package}/json")
    same_matches: list[tuple[tuple[Any, ...], str, dict[str, str]]] = []
    newer_minor: list[tuple[tuple[Any, ...], str, dict[str, str]]] = []
    norm_pkg = package.replace("-", "_")

    for ver, files in (data.get("releases") or {}).items():
        key = parse_pep440(ver)
        if key is None:
            continue
        is_pre = is_prerelease_pep440(ver)
        if re.search(r"\.dev\d+", ver, re.IGNORECASE):
            continue
        chosen_file = None
        for f in files or []:
            if f.get("yanked"):
                continue
            fname = f.get("filename", "")
            if fname.startswith(f"{norm_pkg}-") and fname.endswith(suffix):
                sha = (f.get("digests") or {}).get("sha256", "")
                if re.fullmatch(r"[0-9a-f]{64}", sha) and f.get("url"):
                    chosen_file = {
                        "version": ver,
                        "url": f["url"],
                        "sha256": sha,
                        "prerelease": str(is_pre).lower(),
                    }
                    break
        if not chosen_file:
            continue
        if target_minor is None:
            if is_pre and not allow_prerelease:
                continue
            same_matches.append((key, ver, chosen_file))
        else:
            mm = release_major_minor(ver)
            if mm == target_minor:
                if is_pre and not allow_prerelease:
                    continue
                same_matches.append((key, ver, chosen_file))
            elif mm is not None and mm > target_minor:
                newer_minor.append((key, ver, chosen_file))

    best = max(same_matches, key=lambda x: x[0])[2] if same_matches else None
    newer_stable = [x for x in newer_minor if x[2]["prerelease"] == "false"]
    newer_pool = newer_stable or newer_minor
    newer = max(newer_pool, key=lambda x: x[0])[2] if newer_pool else None
    return best, newer


def check_tier2(
    pins: dict[str, str], client: HttpClient
) -> tuple[dict[str, dict[str, str]], list[dict[str, Any]], dict[str, Any] | None]:
    """Return (updates_by_pin, detail_rows, vllm_omni_newer_minor)."""
    updates: dict[str, dict[str, str]] = {}
    rows: list[dict[str, Any]] = []
    fedora_ver = pins["FEDORA_VERSION"]

    def record(pin: str, current: str, latest: str, source: str, extra: str = "") -> None:
        changed = latest != current
        if changed:
            updates[pin] = {"old": current, "new": latest, "source": source}
        rows.append(
            {
                "pin": pin,
                "current": current,
                "latest": latest,
                "changed": changed,
                "source": source,
                "note": extra,
            }
        )

    # Fedora digests
    for pin_name, repo in (
        ("FEDORA_BUILD_BASE", "fedora"),
        ("FEDORA_RUNTIME_BASE", "fedora-minimal"),
    ):
        try:
            digest = check_fedora_digest(client, repo, fedora_ver)
            latest = f"registry.fedoraproject.org/{repo}:{fedora_ver}@{digest}"
            record(pin_name, pins[pin_name], latest, "registry.fedoraproject.org")
        except Exception as exc:  # noqa: BLE001
            rows.append(
                {
                    "pin": pin_name,
                    "current": pins[pin_name],
                    "latest": pins[pin_name],
                    "changed": False,
                    "source": "registry.fedoraproject.org",
                    "note": f"check failed: {exc}",
                }
            )

    # Mesa Koji signed
    try:
        latest_mesa = find_latest_signed_mesa(
            client, pins["MESA_KOJI"], pins["MESA_SIGNING_KEY"], fedora_ver
        )
        if latest_mesa:
            cur_evr = parse_rpm_evr(pins["MESA_VERSION"])
            new_evr = parse_rpm_evr(latest_mesa)
            if cur_evr and new_evr and new_evr > cur_evr:
                record("MESA_VERSION", pins["MESA_VERSION"], latest_mesa, "koji-signed")
            else:
                record("MESA_VERSION", pins["MESA_VERSION"], pins["MESA_VERSION"], "koji-signed")
        else:
            rows.append(
                {
                    "pin": "MESA_VERSION",
                    "current": pins["MESA_VERSION"],
                    "latest": pins["MESA_VERSION"],
                    "changed": False,
                    "source": "koji-signed",
                    "note": "no signed fc build returned",
                }
            )
    except Exception as exc:  # noqa: BLE001
        rows.append(
            {
                "pin": "MESA_VERSION",
                "current": pins["MESA_VERSION"],
                "latest": pins["MESA_VERSION"],
                "changed": False,
                "source": "koji-signed",
                "note": f"check failed: {exc}",
            }
        )

    # Copr NPU
    try:
        copr_latest = find_latest_copr_npu(client, pins["COPR_URL"], fedora_ver)
    except Exception as exc:  # noqa: BLE001
        copr_latest = {}
        copr_err = f"check failed: {exc}"
    else:
        copr_err = "no succeeded fc build returned"
    for pin_name in ("FLM_VERSION", "HRX_VERSION", "XRT_VERSION"):
        current = pins[pin_name]
        latest = copr_latest.get(pin_name)
        if not latest:
            rows.append(
                {
                    "pin": pin_name,
                    "current": current,
                    "latest": current,
                    "changed": False,
                    "source": "copr",
                    "note": copr_err,
                }
            )
            continue
        cur_evr = parse_rpm_evr(current)
        new_evr = parse_rpm_evr(latest)
        if cur_evr and new_evr and new_evr > cur_evr:
            record(pin_name, current, latest, "copr")
        else:
            record(pin_name, current, current, "copr")

    # PyPI wheels (strict triplet updates)
    wheel_specs = [
        ("hrx-loom", "LOOM", "-py3-none-manylinux_2_39_x86_64.whl", False, None),
        ("infinity-emb", "INFINITY", "-py3-none-any.whl", False, None),
        ("diffusers", "DIFFUSERS", "-py3-none-any.whl", False, None),
    ]
    for pkg, prefix, suffix, allow_pre, t_minor in wheel_specs:
        cur_ver = pins[f"{prefix}_VERSION"]
        try:
            best, _ = find_pypi_wheel(
                client, pkg, suffix, allow_prerelease=allow_pre, target_minor=t_minor
            )
        except Exception as exc:  # noqa: BLE001
            rows.append(
                {
                    "pin": f"{prefix}_VERSION",
                    "current": cur_ver,
                    "latest": cur_ver,
                    "changed": False,
                    "source": f"pypi:{pkg}",
                    "note": f"check failed: {exc}",
                }
            )
            continue
        if not best:
            rows.append(
                {
                    "pin": f"{prefix}_VERSION",
                    "current": cur_ver,
                    "latest": cur_ver,
                    "changed": False,
                    "source": f"pypi:{pkg}",
                    "note": "no matching wheel",
                }
            )
            continue
        cur_key = parse_pep440(cur_ver)
        new_key = parse_pep440(best["version"])
        if cur_key and new_key and new_key > cur_key:
            record(f"{prefix}_VERSION", cur_ver, best["version"], f"pypi:{pkg}")
            updates[f"{prefix}_WHL_URL"] = {
                "old": pins[f"{prefix}_WHL_URL"],
                "new": best["url"],
                "source": f"pypi:{pkg}",
            }
            updates[f"{prefix}_WHL_SHA256"] = {
                "old": pins[f"{prefix}_WHL_SHA256"],
                "new": best["sha256"],
                "source": f"pypi:{pkg}",
            }
        else:
            record(f"{prefix}_VERSION", cur_ver, cur_ver, f"pypi:{pkg}")

    # vLLM-Omni: same major.minor as GO_FORWARD_VLLM_REF -> Tier 2 (rc -> final allowed;
    # prereleases allowed only while the pinned version is itself a prerelease).
    vllm_minor = release_major_minor(pins["GO_FORWARD_VLLM_REF"])
    cur_omni = pins["VLLM_OMNI_VERSION"]
    omni_newer_minor: dict[str, Any] | None = None
    try:
        omni_best, omni_newer_minor = find_pypi_wheel(
            client,
            "vllm-omni",
            "-py3-none-any.whl",
            allow_prerelease=is_prerelease_pep440(cur_omni),
            target_minor=vllm_minor,
        )
        if omni_best:
            cur_key = parse_pep440(cur_omni)
            new_key = parse_pep440(omni_best["version"])
            if cur_key and new_key and new_key > cur_key:
                record("VLLM_OMNI_VERSION", cur_omni, omni_best["version"], "pypi:vllm-omni")
                updates["VLLM_OMNI_WHL_URL"] = {
                    "old": pins["VLLM_OMNI_WHL_URL"],
                    "new": omni_best["url"],
                    "source": "pypi:vllm-omni",
                }
                updates["VLLM_OMNI_WHL_SHA256"] = {
                    "old": pins["VLLM_OMNI_WHL_SHA256"],
                    "new": omni_best["sha256"],
                    "source": "pypi:vllm-omni",
                }
            else:
                record("VLLM_OMNI_VERSION", cur_omni, cur_omni, "pypi:vllm-omni")
        else:
            record("VLLM_OMNI_VERSION", cur_omni, cur_omni, "pypi:vllm-omni", "no matching wheel")
    except Exception as exc:  # noqa: BLE001
        rows.append(
            {
                "pin": "VLLM_OMNI_VERSION",
                "current": cur_omni,
                "latest": cur_omni,
                "changed": False,
                "source": "pypi:vllm-omni",
                "note": f"check failed: {exc}",
            }
        )

    # Lucebox commit pin
    lb_repo = pins["LUCEBOX_REPO"]
    lb_cur = pins["LUCEBOX_REF"]
    try:
        lb_head = client.get_json(f"https://api.github.com/repos/{lb_repo}/commits/HEAD")["sha"]
        note = ""
        if lb_head != lb_cur and SHA40_RE.match(lb_cur):
            try:
                cmp_data = client.get_json(
                    f"https://api.github.com/repos/{lb_repo}/compare/{lb_cur}...{lb_head}"
                )
                note = f"+{cmp_data.get('ahead_by', '?')} commits"
            except Exception:  # noqa: BLE001
                note = "commit count unavailable"
        record("LUCEBOX_REF", lb_cur, lb_head, f"github:{lb_repo}", note)
    except Exception as exc:  # noqa: BLE001
        rows.append(
            {
                "pin": "LUCEBOX_REF",
                "current": lb_cur,
                "latest": lb_cur,
                "changed": False,
                "source": f"github:{lb_repo}",
                "note": f"check failed: {exc}",
            }
        )

    return updates, rows, omni_newer_minor


def find_latest_rocm_sdk(client: HttpClient, family: str, current: str) -> tuple[str, str | None]:
    """Return (latest_same_major, newer_major_latest_ga)."""
    fam = re.escape(family)
    newer_major = None
    if GA_RE.match(current):
        html = client.get_text(STABLE_TARBALL_URL)
        pattern = re.compile(rf"""therock-dist-linux-{fam}-(\d+\.\d+\.\d+)\.tar\.gz(?=["'<>\s]|$)""")
        candidates = set(pattern.findall(html))
        cur_key = parse_ga(current)
        same_major = [
            v for v in candidates if parse_ga(v)[0] == cur_key[0] and parse_ga(v) > cur_key
        ]
        other_major = [v for v in candidates if parse_ga(v)[0] > cur_key[0]]
        latest = max(same_major, key=parse_ga) if same_major else current
        newer_major = max(other_major, key=parse_ga) if other_major else None
        return latest, newer_major

    if NIGHTLY_RE.match(current):
        html = client.get_text(NIGHTLY_TARBALL_URL)
        pattern = re.compile(
            rf"""therock-dist-linux-{fam}-(\d+\.\d+\.\d+a\d{{8}})\.tar\.gz(?=["'<>\s]|$)"""
        )
        candidates = set(pattern.findall(html))
        cur_key = parse_nightly(current)
        same_major = [
            v
            for v in candidates
            if parse_nightly(v)[0] == cur_key[0] and parse_nightly(v) > cur_key
        ]
        latest = max(same_major, key=parse_nightly) if same_major else current
        return latest, None

    raise ValueError(f"unsupported ROCm version format: {current!r}")


def _list_whl_links(client: HttpClient, url: str) -> list[str]:
    html = client.get_text(url)
    return sorted(
        {urllib.parse.unquote(m) for m in re.findall(r'href="(?:[^"]*/)?([^"/]+\.whl)"', html)}
    )


def _fetch_vllm_torch_minor(client: HttpClient, ref: str) -> tuple[int, int] | None:
    """Return the (major, minor) torch version pinned in vLLM's pyproject.toml."""
    quoted = urllib.parse.quote(ref, safe="/")
    try:
        text = client.get_text(
            f"https://raw.githubusercontent.com/vllm-project/vllm/{quoted}/pyproject.toml"
        )
    except Exception:  # noqa: BLE001
        return None
    m = re.search(
        r"""(?m)^[^#\n]*["']torch\s*(?:==|>=)\s*([0-9]+\.[0-9]+(?:\.[0-9]+)?)""", text
    )
    if not m:
        return None
    return release_major_minor(m.group(1))


def check_tier3(
    pins: dict[str, str],
    client: HttpClient,
    omni_newer_minor: dict[str, Any] | None = None,
    copr_flm_version: str | None = None,
) -> dict[str, Any]:
    findings: list[dict[str, str]] = []
    blocked: list[dict[str, str]] = []
    rocm_cur = pins["GO_FORWARD_VER"]
    rocm_latest, rocm_newer_major = find_latest_rocm_sdk(client, pins["FAMILY"], rocm_cur)
    rocm_sdk_update = rocm_latest != rocm_cur
    if rocm_sdk_update:
        kind = "GA" if GA_RE.match(rocm_cur) else "nightly"
        findings.append(
            {
                "component": "ROCm SDK (same major)",
                "current": rocm_cur,
                "latest": rocm_latest,
                "note": f"{kind} tarball available for {pins['FAMILY']}",
            }
        )
    if rocm_newer_major:
        findings.append(
            {
                "component": "ROCm SDK (new major)",
                "current": rocm_cur,
                "latest": rocm_newer_major,
                "note": "major bump requires manual ABI validation",
            }
        )

    # vLLM upstream release (fetched before torch check so we can inspect its torch pin)
    cur_vllm = pins["GO_FORWARD_VLLM_REF"]
    target_vllm_ref = cur_vllm
    vllm_findings: list[dict[str, str]] = []
    try:
        rels = client.get_json("https://api.github.com/repos/vllm-project/vllm/releases?per_page=10")
        stable = [r for r in rels if not r.get("prerelease") and not r.get("draft")]
        if stable:
            top_tag = max(stable, key=lambda r: parse_pep440(r["tag_name"]) or (0,))["tag_name"]
            cv, tv = parse_pep440(cur_vllm), parse_pep440(top_tag)
            if cv and tv and tv > cv:
                target_vllm_ref = top_tag
                vllm_findings.append(
                    {
                        "component": "vLLM release",
                        "current": cur_vllm,
                        "latest": top_tag,
                        "note": "check torch pin in vLLM pyproject.toml",
                    }
                )
    except Exception as exc:  # noqa: BLE001
        vllm_findings.append(
            {"component": "vLLM release", "current": cur_vllm, "latest": "?", "note": str(exc)}
        )

    # PyTorch / torchvision / torchaudio on whl-next
    cp = "cp" + pins["GO_FORWARD_PY"].replace(".", "")
    torch_rocm = pins["GO_FORWARD_TORCH_ROCM"]
    index = pins["GO_FORWARD_INDEX"].rstrip("/") + "/"
    rocm_targets = {torch_rocm}
    if rocm_sdk_update:
        rocm_targets.add(rocm_latest)
    torch_stack: dict[str, tuple[str, str | None, bool, str | None]] = {}
    for pkg, pin_key in (
        ("torch", "GO_FORWARD_TORCH"),
        ("torchvision", "GO_FORWARD_TORCHVISION"),
        ("torchaudio", "GO_FORWARD_TORCHAUDIO"),
    ):
        cur_val = pins[pin_key]
        cur_ver = parse_pep440(cur_val)
        try:
            wheels = _list_whl_links(client, f"{index}{pkg}/")
        except Exception as exc:  # noqa: BLE001
            torch_stack[pkg] = (cur_val, None, False, str(exc))
            findings.append(
                {
                    "component": pkg,
                    "current": cur_val,
                    "latest": "?",
                    "note": f"index check failed: {exc}",
                }
            )
            continue
        candidates: list[tuple[tuple[Any, ...], str]] = []
        for w in wheels:
            if f"-{cp}-{cp}-linux_x86_64.whl" not in w:
                continue
            ver = w.split("-")[1]
            if any(ver.endswith(f"+rocm{rv}") for rv in rocm_targets):
                pv = parse_pep440(ver)
                if pv:
                    candidates.append((pv, ver))
        top_ver = None
        is_newer = False
        if candidates:
            top_key, top_ver = max(candidates, key=lambda x: x[0])
            is_newer = bool(cur_ver and top_key > cur_ver)
        torch_stack[pkg] = (cur_val, top_ver, is_newer, None)

    cur_torch, top_torch, torch_newer, _ = torch_stack["torch"]
    hold_torch_stack = False
    if torch_newer and top_torch:
        cur_mm = release_major_minor(cur_torch)
        new_mm = release_major_minor(top_torch)
        if cur_mm and new_mm and new_mm > cur_mm:
            reasons: list[str] = []
            rocm_suffix = "+" + top_torch.split("+", 1)[1] if "+" in top_torch else ""
            tv_info = torch_stack["torchvision"]
            ta_info = torch_stack["torchaudio"]
            tv_ready = tv_info[2] and bool(tv_info[1]) and tv_info[1].endswith(rocm_suffix)
            ta_ready = ta_info[2] and bool(ta_info[1]) and ta_info[1].endswith(rocm_suffix)
            if tv_info[3] is None and not tv_ready:
                reasons.append("no matching torchvision on whl-next")
            if ta_info[3] is None and not ta_ready:
                reasons.append("no matching torchaudio on whl-next")
            vllm_torch_mm = _fetch_vllm_torch_minor(client, target_vllm_ref)
            if vllm_torch_mm is not None and vllm_torch_mm < new_mm:
                reasons.append(f"vLLM {target_vllm_ref} pins torch {vllm_torch_mm[0]}.{vllm_torch_mm[1]}")
            if reasons:
                hold_torch_stack = True
                blocked.append(
                    {
                        "component": "torch",
                        "current": cur_torch,
                        "latest": top_torch,
                        "note": "held: " + "; ".join(reasons),
                    }
                )
    if not hold_torch_stack:
        for pkg in ("torch", "torchvision", "torchaudio"):
            cur_val, top_ver, is_newer, err = torch_stack[pkg]
            if err is None and is_newer and top_ver:
                findings.append(
                    {
                        "component": pkg,
                        "current": cur_val,
                        "latest": top_ver,
                        "note": "verify vLLM torch ABI compatibility before bumping",
                    }
                )

    findings.extend(vllm_findings)

    # AMD prebuilt vLLM & amd-aiter wheels
    fw = pins["GO_FORWARD_FRAMEWORKS"].rstrip("/")
    try:
        vllm_whls = [
            w
            for w in _list_whl_links(client, f"{fw}/vllm/")
            if f"-{cp}-{cp}-linux_x86_64.whl" in w
        ]
        if vllm_whls:
            newest_w = max(vllm_whls, key=lambda w: parse_pep440(w.split("-")[1]) or (0,))
            w_ver = parse_pep440(newest_w.split("-")[1])
            c_ver = parse_pep440(cur_vllm)
            if w_ver and c_ver and w_ver >= c_ver:
                findings.append(
                    {
                        "component": "AMD prebuilt vLLM wheel",
                        "current": cur_vllm,
                        "latest": newest_w,
                        "note": "run `make vllm-candidates` to validate",
                    }
                )
    except Exception:  # noqa: BLE001
        pass

    cur_aiter = urllib.parse.unquote(pins["GO_FORWARD_AITER_WHL"].rsplit("/", 1)[-1])
    try:
        aiter_whls = [
            w
            for w in _list_whl_links(client, f"{fw}/amd-aiter/")
            if f"-{cp}-{cp}-linux_x86_64.whl" in w
        ]
        if aiter_whls:
            newest_a = max(aiter_whls, key=lambda w: parse_pep440(w.split("-")[1]) or (0,))
            a_ver = parse_pep440(newest_a.split("-")[1])
            ca_ver = parse_pep440(cur_aiter.split("-")[1]) if "-" in cur_aiter else None
            if a_ver and ca_ver and a_ver > ca_ver:
                findings.append(
                    {
                        "component": "amd-aiter wheel",
                        "current": cur_aiter,
                        "latest": newest_a,
                        "note": "update alongside vLLM wheel",
                    }
                )
    except Exception:  # noqa: BLE001
        pass

    # vLLM-Omni newer minor series (if not already computed by check_tier2)
    if omni_newer_minor is None:
        vllm_minor = release_major_minor(pins["GO_FORWARD_VLLM_REF"])
        _, omni_newer_minor = find_pypi_wheel(
            client,
            "vllm-omni",
            "-py3-none-any.whl",
            allow_prerelease=is_prerelease_pep440(pins["VLLM_OMNI_VERSION"]),
            target_minor=vllm_minor,
        )
    if omni_newer_minor:
        findings.append(
            {
                "component": "vLLM-Omni (new minor)",
                "current": pins["VLLM_OMNI_VERSION"],
                "latest": omni_newer_minor["version"],
                "note": "paired with a newer vLLM minor series",
            }
        )

    # FastFlowLM upstream vs Copr lag (use latest succeeded Copr build if newer than pin)
    flm_cur = pins["FLM_VERSION"]
    if copr_flm_version is None:
        try:
            copr_flm_version = find_latest_copr_npu(
                client, pins["COPR_URL"], pins["FEDORA_VERSION"]
            ).get("FLM_VERSION")
        except Exception:  # noqa: BLE001
            copr_flm_version = None
    effective_flm = flm_cur
    if copr_flm_version:
        pin_flm_key = parse_pep440(flm_cur.split("-", 1)[0])
        copr_flm_key = parse_pep440(copr_flm_version.split("-", 1)[0])
        if pin_flm_key and copr_flm_key and copr_flm_key > pin_flm_key:
            effective_flm = copr_flm_version
    flm_upstream_cur = effective_flm.split("-", 1)[0]
    try:
        flm_rels = client.get_json(
            "https://api.github.com/repos/FastFlowLM/FastFlowLM/releases?per_page=5"
        )
        stable_flm = [r for r in flm_rels if not r.get("prerelease") and not r.get("draft")]
        if stable_flm:
            top_flm = max(stable_flm, key=lambda r: parse_pep440(r["tag_name"]) or (0,))["tag_name"]
            cf, tf = parse_pep440(flm_upstream_cur), parse_pep440(top_flm)
            if cf and tf and tf > cf:
                findings.append(
                    {
                        "component": "FastFlowLM upstream vs Copr",
                        "current": effective_flm,
                        "latest": top_flm,
                        "note": "check Copr build status in abn/amd-npu",
                    }
                )
    except Exception as exc:  # noqa: BLE001
        findings.append(
            {
                "component": "FastFlowLM upstream vs Copr",
                "current": effective_flm,
                "latest": "?",
                "note": str(exc),
            }
        )

    return {
        "rocm_sdk_update": rocm_sdk_update,
        "rocm_sdk_latest": rocm_latest,
        "findings": findings,
        "blocked": blocked,
    }


def _ordered_engines(engines: set[str]) -> list[str]:
    return [e for e in CANONICAL_ENGINES if e in engines]


def affected_engines(old_pins: dict[str, str], new_pins: dict[str, str]) -> str:
    keys = set(old_pins) | set(new_pins)
    changed = {k for k in keys if old_pins.get(k) != new_pins.get(k)}
    selected: set[str] = set()
    for var in changed:
        target = AFFECTED_MAP.get(var)
        if target is None:
            continue
        if target == "all":
            return "all"
        selected.update(target)
    return " ".join(_ordered_engines(selected))


def _replace_make_pin(text: str, name: str, new_value: str) -> str:
    pat = re.compile(rf"^({re.escape(name)}\s*[:?]=\s*).*$", re.MULTILINE)
    new_text, count = pat.subn(rf"\g<1>{new_value}", text)
    if count != 1:
        raise ValueError(f"expected exactly 1 assignment for {name}, found {count}")
    return new_text


def _sync_doc_pin(text: str, pin: str, old: str, new: str) -> str:
    if pin in {"FEDORA_BUILD_BASE", "FEDORA_RUNTIME_BASE"}:
        old_dig = old.split("@sha256:", 1)[1]
        new_dig = new.split("@sha256:", 1)[1]
        text = text.replace(old, new)
        text = text.replace(f"sha256:{old_dig[:8]}...", f"sha256:{new_dig[:8]}...")
        text = text.replace(f"sha256:{old_dig[:8]}", f"sha256:{new_dig[:8]}")
        return text
    if pin == "LUCEBOX_REF":
        return text.replace(old, new)
    if pin in SHA256_PINS:
        text = text.replace(old, new)
        text = text.replace(f"{old[:16]}...", f"{new[:16]}...")
        return text
    if pin in EVR_VERSION_PINS:
        pat = re.compile(rf"(?<![0-9.]){re.escape(old)}(?![0-9.])")
        return pat.sub(new, text)
    if pin in PLAIN_VERSION_PINS:
        # Match standalone X.Y.Z (including -import suffixes) without clobbering EVRs like hrx0.3.0-8.fc45.
        pat = re.compile(rf"(?<![0-9.v]){re.escape(old)}(?![0-9.]|-[0-9])")
        return pat.sub(new, text)
    if pin == "VLLM_OMNI_VERSION":
        # Avoid touching vLLM refs such as v0.35.0 or "vLLM 0.34.0/0.35.0".
        pat = re.compile(rf"(?<!v)(?<!vLLM )(?<![0-9./]){re.escape(old)}(?![0-9.]|-[0-9]|[ab]|rc)")
        return pat.sub(new, text)
    return text


def apply_tier2(repo_root: Path, plan: dict[str, Any]) -> list[str]:
    tier2: dict[str, dict[str, str]] = plan.get("tier2") or {}
    if not tier2:
        return []

    # Validate every update (old and new) before writing any file.
    for pin, entry in tier2.items():
        if pin not in PIN_FILE_OF or pin not in PIN_VALIDATORS:
            raise ValueError(f"disallowed Tier 2 pin: {pin!r}")
        old_val = entry.get("old", "")
        new_val = entry["new"]
        if not PIN_VALIDATORS[pin].match(new_val):
            raise ValueError(f"invalid value for {pin}: {new_val!r}")
        if pin in {"FEDORA_BUILD_BASE", "FEDORA_RUNTIME_BASE"} and "@sha256:" not in old_val:
            raise ValueError(f"invalid old value for {pin}: {old_val!r}")
        if pin in SHA256_PINS and not re.fullmatch(r"[0-9a-f]{64}", old_val):
            raise ValueError(f"invalid old value for {pin}: {old_val!r}")

    modified: list[str] = []
    by_file: dict[str, list[tuple[str, str]]] = {}
    for pin, entry in tier2.items():
        by_file.setdefault(PIN_FILE_OF[pin], []).append((pin, entry["new"]))

    for rel, changes in by_file.items():
        path = repo_root / rel
        original = path.read_text(encoding="utf-8")
        updated = original
        for pin, new_val in changes:
            updated = _replace_make_pin(updated, pin, new_val)
        if updated != original:
            path.write_text(updated, encoding="utf-8")
            modified.append(rel)

    for rel in DOC_SYNC_FILES:
        path = repo_root / rel
        if not path.exists():
            continue
        original = path.read_text(encoding="utf-8")
        updated = original
        for pin, entry in tier2.items():
            updated = _sync_doc_pin(updated, pin, entry["old"], entry["new"])
        if updated != original:
            path.write_text(updated, encoding="utf-8")
            modified.append(rel)

    return modified


def render_summary(result: dict[str, Any]) -> str:
    lines = ["## Backshop Update Check", ""]
    if "tier1" in result:
        lines.extend(["### Tier 1: Floating `master`/`main` Engines", ""])
        lines.append("| Engine | Published Revision | Upstream HEAD | Status |")
        lines.append("|---|---|---|---|")
        for item in result["tier1"]:
            pub = (item["published_revision"] or "missing")[:12]
            up = item["upstream_revision"][:12]
            status = "stale" if item["stale"] else "current"
            lines.append(f"| `{item['engine']}` | `{pub}` | `{up}` | {status} |")
        lines.append("")

    if "tier2_rows" in result:
        lines.extend(["### Tier 2: Independent Pins", ""])
        lines.append("| Pin | Current | Latest | Status | Source |")
        lines.append("|---|---|---|---|---|")
        for row in result["tier2_rows"]:
            cur = row["current"]
            lat = row["latest"]
            if "@sha256:" in cur:
                cur = cur.split("@", 1)[1][:15] + "..."
            if "@sha256:" in lat:
                lat = lat.split("@", 1)[1][:15] + "..."
            status = "update" if row["changed"] else "current"
            note = f" ({row['note']})" if row.get("note") else ""
            lines.append(f"| `{row['pin']}` | `{cur}` | `{lat}` | {status}{note} | {row['source']} |")
        lines.append("")

    if "tier3" in result:
        lines.extend(["### Tier 3: Coupled Stack (Manual Review)", ""])
        findings = result["tier3"]["findings"]
        if not findings:
            lines.append("No coupled stack updates detected.")
        else:
            lines.append("| Component | Current | Latest | Note |")
            lines.append("|---|---|---|---|")
            for f in findings:
                lines.append(
                    f"| {f['component']} | `{f['current']}` | `{f['latest']}` | {f['note']} |"
                )
        blocked = result["tier3"].get("blocked") or []
        if blocked:
            lines.extend(["", "#### Held / Waiting on Upstream", ""])
            lines.append("| Component | Current | Latest | Reason |")
            lines.append("|---|---|---|---|")
            for b in blocked:
                lines.append(
                    f"| {b['component']} | `{b['current']}` | `{b['latest']}` | {b['note']} |"
                )
        lines.append("")

    return "\n".join(lines).rstrip() + "\n"


def render_pr_body(result: dict[str, Any]) -> str:
    tier2 = result.get("tier2") or {}
    lines = [
        "Automated Tier 2 pin refresh.",
        "",
        "| Pin | Old | New | Source |",
        "|---|---|---|---|",
    ]
    for pin, entry in tier2.items():
        old_v = entry["old"].split("@", 1)[1][:15] + "..." if "@sha256:" in entry["old"] else entry["old"]
        new_v = entry["new"].split("@", 1)[1][:15] + "..." if "@sha256:" in entry["new"] else entry["new"]
        lines.append(f"| `{pin}` | `{old_v}` | `{new_v}` | {entry['source']} |")
    engines = result.get("tier2_engines", "")
    lines.extend(
        [
            "",
            f"Merging triggers `build-on-pin-merge.yml` for: `{engines or 'none'}`.",
        ]
    )
    return "\n".join(lines) + "\n"


def render_issue_body(result: dict[str, Any]) -> str:
    findings = (result.get("tier3") or {}).get("findings") or []
    lines = [
        "Tracked coupled stack updates requiring manual ABI/runtime verification.",
        "",
        "| Component | Current | Latest | Note |",
        "|---|---|---|---|",
    ]
    for f in findings:
        lines.append(f"| {f['component']} | `{f['current']}` | `{f['latest']}` | {f['note']} |")
    lines.extend(
        [
            "",
            "### Checklist",
            "- [ ] Verify torch/vLLM ABI pairing (`make vllm-candidates` or `pyproject.toml`).",
            "- [ ] Check failed or pending Copr builds before bumping NPU pins.",
            "- [ ] Update `versions/amd.mk` and `docs/` together in one PR.",
        ]
    )
    return "\n".join(lines) + "\n"


def parse_tiers(spec: str) -> set[int]:
    if spec == "all":
        return {1, 2, 3}
    tiers: set[int] = set()
    for part in spec.split(","):
        p = part.strip()
        if p not in {"1", "2", "3"}:
            raise ValueError(f"invalid tier selector: {spec!r}")
        tiers.add(int(p))
    return tiers


def write_github_outputs(outputs: dict[str, str]) -> None:
    gh_out = os.environ.get("GITHUB_OUTPUT")
    if not gh_out:
        return
    with open(gh_out, "a", encoding="utf-8") as fh:
        for k, v in outputs.items():
            fh.write(f"{k}={v}\n")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--mode",
        choices=("check", "apply-tier2", "affected-engines"),
        default="check",
    )
    parser.add_argument("--repo-root", type=Path, default=Path("."))
    parser.add_argument("--tier", default="all", help="all, 1, 2, 3, or comma-separated (e.g. 2,3)")
    parser.add_argument("--owner", default="roundhouse-is", help="GHCR owner/org name")
    parser.add_argument("--plan", type=Path, help="JSON plan for apply-tier2")
    parser.add_argument("--base", help="Base git ref for affected-engines")
    parser.add_argument("--head", help="Head git ref for affected-engines")
    parser.add_argument("--json-out", type=Path)
    parser.add_argument("--summary-out", type=Path)
    parser.add_argument("--pr-body-out", type=Path)
    parser.add_argument("--issue-body-out", type=Path)
    args = parser.parse_args(argv)

    if args.mode == "apply-tier2":
        if not args.plan:
            parser.error("--plan is required for --mode apply-tier2")
        plan = json.loads(args.plan.read_text(encoding="utf-8"))
        modified = apply_tier2(args.repo_root, plan)
        print(f"modified: {', '.join(modified) if modified else 'none'}")
        return 0

    if args.mode == "affected-engines":
        if not args.base or not args.head:
            parser.error("--base and --head are required for --mode affected-engines")
        old_pins = load_pins_from_git(args.repo_root, args.base)
        new_pins = load_pins_from_git(args.repo_root, args.head)
        engines = affected_engines(old_pins, new_pins)
        print(engines)
        write_github_outputs({"engines": engines})
        return 0

    tiers = parse_tiers(args.tier)
    pins = load_pins(args.repo_root)
    client = HttpClient(
        github_token=os.environ.get("GITHUB_TOKEN"),
        ghcr_token=os.environ.get("GHCR_TOKEN"),
    )

    result: dict[str, Any] = {}
    outputs: dict[str, str] = {
        "tier1_engines": "",
        "tier2_has_updates": "false",
        "tier2_engines": "",
        "tier3_has_updates": "false",
        "rocm_sdk_update": "false",
        "rocm_sdk_latest": "",
    }
    omni_newer_minor: dict[str, Any] | None = None

    if 1 in tiers:
        t1 = check_tier1(pins, args.owner.lower(), client)
        result["tier1"] = t1
        stale = [item["engine"] for item in t1 if item["stale"]]
        outputs["tier1_engines"] = " ".join(stale)

    if 2 in tiers:
        t2_updates, t2_rows, omni_newer_minor = check_tier2(pins, client)
        result["tier2"] = t2_updates
        result["tier2_rows"] = t2_rows
        if t2_updates:
            simulated = dict(pins)
            for k, entry in t2_updates.items():
                simulated[k] = entry["new"]
            t2_engines = affected_engines(pins, simulated)
            result["tier2_engines"] = t2_engines
            outputs["tier2_has_updates"] = "true"
            outputs["tier2_engines"] = t2_engines

    if 3 in tiers:
        copr_flm: str | None = None
        if "tier2_rows" in result:
            copr_flm = next(
                (r["latest"] for r in result["tier2_rows"] if r["pin"] == "FLM_VERSION"),
                None,
            )
        t3 = check_tier3(
            pins,
            client,
            omni_newer_minor=omni_newer_minor,
            copr_flm_version=copr_flm,
        )
        result["tier3"] = t3
        outputs["tier3_has_updates"] = "true" if t3["findings"] else "false"
        outputs["rocm_sdk_update"] = "true" if t3["rocm_sdk_update"] else "false"
        outputs["rocm_sdk_latest"] = t3["rocm_sdk_latest"]

    summary = render_summary(result)
    print(summary, end="")

    if args.json_out:
        args.json_out.write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")
    if args.summary_out:
        args.summary_out.write_text(summary, encoding="utf-8")
    if args.pr_body_out and outputs["tier2_has_updates"] == "true":
        args.pr_body_out.write_text(render_pr_body(result), encoding="utf-8")
    if args.issue_body_out and outputs["tier3_has_updates"] == "true":
        args.issue_body_out.write_text(render_issue_body(result), encoding="utf-8")

    write_github_outputs(outputs)
    return 0


if __name__ == "__main__":
    sys.exit(main())
