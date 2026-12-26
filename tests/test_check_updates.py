"""Hermetic unit tests for .github/scripts/check_updates.py."""

from __future__ import annotations

import hashlib
import importlib.util
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
import urllib.request
from pathlib import Path
from unittest import mock

REPO_ROOT = Path(__file__).resolve().parents[1]
SCRIPT_PATH = REPO_ROOT / ".github" / "scripts" / "check_updates.py"

SPEC = importlib.util.spec_from_file_location("check_updates", SCRIPT_PATH)
assert SPEC and SPEC.loader
cu = importlib.util.module_from_spec(SPEC)
sys.modules["check_updates"] = cu
SPEC.loader.exec_module(cu)


class FakeHttpClient:
    """In-memory mock matching HttpClient's interface."""

    def __init__(self, responses: dict[str, cu.HttpResponse | Exception]) -> None:
        self.responses = responses
        self.calls: list[str] = []

    def get(self, url: str, headers: dict[str, str] | None = None) -> cu.HttpResponse:
        self.calls.append(url)
        if url not in self.responses:
            raise cu.HttpNotFoundError(url)
        val = self.responses[url]
        if isinstance(val, Exception):
            raise val
        return val

    def get_text(self, url: str, headers: dict[str, str] | None = None) -> str:
        return self.get(url, headers).text()

    def get_json(self, url: str, headers: dict[str, str] | None = None) -> object:
        return self.get(url, headers).json()

    def ghcr_pull_token(self, repository: str) -> str:
        return "fake-token"


def json_resp(obj: object, headers: dict[str, str] | None = None) -> cu.HttpResponse:
    return cu.HttpResponse(body=json.dumps(obj).encode("utf-8"), headers=headers or {})


def text_resp(text: str, headers: dict[str, str] | None = None) -> cu.HttpResponse:
    return cu.HttpResponse(body=text.encode("utf-8"), headers=headers or {})


def _base_pins() -> dict[str, str]:
    return {
        "FEDORA_VERSION": "45",
        "FEDORA_BUILD_BASE": "registry.fedoraproject.org/fedora:45@sha256:" + "1" * 64,
        "FEDORA_RUNTIME_BASE": "registry.fedoraproject.org/fedora-minimal:45@sha256:" + "2" * 64,
        "MESA_VERSION": "26.3.2-2.fc45",
        "MESA_KOJI": "https://kojipkgs.fedoraproject.org/packages/mesa",
        "MESA_SIGNING_KEY": "f577861e",
        "COPR_URL": "https://download.copr.fedorainfracloud.org/results/abn/amd-npu",
        "FLM_VERSION": "1.0.15-1.fc45",
        "HRX_VERSION": "0.3.0-8.fc45",
        "XRT_VERSION": "2.28.58-1.fc45",
        "LOOM_VERSION": "0.3.0",
        "LOOM_WHL_URL": "https://files.pythonhosted.org/packages/aa/hrx_loom-0.3.0-py3-none-manylinux_2_39_x86_64.whl",
        "LOOM_WHL_SHA256": "a" * 64,
        "INFINITY_VERSION": "0.0.80",
        "INFINITY_WHL_URL": "https://files.pythonhosted.org/packages/bb/infinity_emb-0.0.80-py3-none-any.whl",
        "INFINITY_WHL_SHA256": "b" * 64,
        "DIFFUSERS_VERSION": "0.43.0",
        "DIFFUSERS_WHL_URL": "https://files.pythonhosted.org/packages/cc/diffusers-0.43.0-py3-none-any.whl",
        "DIFFUSERS_WHL_SHA256": "c" * 64,
        "VLLM_OMNI_VERSION": "0.35.0rc1",
        "VLLM_OMNI_WHL_URL": "https://files.pythonhosted.org/packages/dd/vllm_omni-0.35.0rc1-py3-none-any.whl",
        "VLLM_OMNI_WHL_SHA256": "d" * 64,
        "GO_FORWARD_VER": "10.2.0",
        "ROCM_VERSION": "10.2.0",
        "GO_FORWARD_PY": "3.14",
        "GO_FORWARD_TORCH_ROCM": "10.2.0",
        "GO_FORWARD_TORCH": "2.14.0+rocm10.2.0",
        "GO_FORWARD_TORCHVISION": "0.29.0+rocm10.2.0",
        "GO_FORWARD_TORCHAUDIO": "2.11.0.3+rocm10.2.0",
        "GO_FORWARD_INDEX": "https://stable.repo.amd.com/rocm/whl-next/",
        "GO_FORWARD_FRAMEWORKS": "https://rocm.frameworks.amd.com/whl-multi-arch/vllm",
        "GO_FORWARD_VLLM_REF": "v0.35.0",
        "GO_FORWARD_AITER_WHL": "https://rocm.frameworks.amd.com/whl-multi-arch/vllm/amd-aiter/amd_aiter-0.1.24.post1-cp314-cp314-linux_x86_64.whl",
        "LUCEBOX_REPO": "Luce-Org/lucebox",
        "LUCEBOX_REF": "e" * 40,
        "GPU_TARGETS": "gfx1100;gfx1150;gfx1151;gfx1201",
        "FAMILY": "multiarch",
        "ARCH_TAG": "gfx1100-gfx1150-gfx1151-gfx1201",
    }


def _ghcr_manifest_pair(repo: str, tag: str, revision: str | None) -> dict[str, cu.HttpResponse]:
    cfg_digest = "sha256:" + hashlib.sha256(f"{repo}:{tag}:{revision}".encode()).hexdigest()
    labels = {}
    if revision is not None:
        labels["org.opencontainers.image.revision"] = revision
    return {
        f"https://ghcr.io/v2/roundhouse-is/{repo}/manifests/{tag}": json_resp(
            {"config": {"digest": cfg_digest}}
        ),
        f"https://ghcr.io/v2/roundhouse-is/{repo}/blobs/{cfg_digest}": json_resp(
            {"config": {"Labels": labels}}
        ),
    }


class TestCheckUpdates(unittest.TestCase):
    def test_load_pins_from_real_repo(self) -> None:
        pins = cu.load_pins(REPO_ROOT)
        self.assertEqual(pins["FAMILY"], "multiarch")
        self.assertEqual(pins["ARCH_TAG"], "gfx1100-gfx1150-gfx1151-gfx1201")
        self.assertTrue(pins["GO_FORWARD_TORCH"].endswith(f"+rocm{pins['GO_FORWARD_TORCH_ROCM']}"))
        self.assertTrue(pins["GO_FORWARD_AITER_WHL"].startswith("https://"))
        self.assertRegex(pins["LUCEBOX_REF"], r"^[0-9a-f]{40}$")
        self.assertRegex(pins["MESA_VERSION"], r"^[0-9]+(\.[0-9]+)+-[0-9]+\.fc[0-9]+$")

    def test_tier1_stale_fresh_missing_unresolved(self) -> None:
        pins = _base_pins()
        llama_head = "1" * 40
        sd_head = "2" * 40
        audio_head = "3" * 40
        responses: dict[str, cu.HttpResponse | Exception] = {
            "https://api.github.com/repos/ggml-org/llama.cpp/commits/master": json_resp({"sha": llama_head}),
            "https://api.github.com/repos/leejet/stable-diffusion.cpp/commits/master": json_resp({"sha": sd_head}),
            "https://api.github.com/repos/0xShug0/audio.cpp/commits/main": json_resp({"sha": audio_head}),
        }
        # llamacpp ROCm: fresh; llamacpp Vulkan: stale
        responses.update(_ghcr_manifest_pair("llamacpp", f"rocm10.2.0-{pins['ARCH_TAG']}-master", llama_head))
        responses.update(_ghcr_manifest_pair("llamacpp", "vulkan-mesa26.3.2-2.fc45-master", "9" * 40))
        # sdcpp ROCm: unresolved; sdcpp Vulkan: missing label
        responses.update(_ghcr_manifest_pair("sdcpp", f"rocm10.2.0-{pins['ARCH_TAG']}-master", "unresolved"))
        responses.update(_ghcr_manifest_pair("sdcpp", "vulkan-mesa26.3.2-2.fc45-master", None))
        # audiocpp ROCm: fresh; audiocpp Vulkan: stale
        responses.update(_ghcr_manifest_pair("audiocpp", f"rocm10.2.0-{pins['ARCH_TAG']}-main", audio_head))
        responses.update(_ghcr_manifest_pair("audiocpp", "vulkan-mesa26.3.2-2.fc45-main", "8" * 40))

        items = cu.check_tier1(pins, "roundhouse-is", FakeHttpClient(responses))
        by_engine = {i["engine"]: i for i in items}
        self.assertFalse(by_engine["llamacpp"]["stale"])
        self.assertTrue(by_engine["llamacpp-vulkan"]["stale"])
        self.assertTrue(by_engine["sdcpp"]["stale"])
        self.assertTrue(by_engine["sdcpp-vulkan"]["stale"])
        self.assertFalse(by_engine["audiocpp"]["stale"])
        self.assertTrue(by_engine["audiocpp-vulkan"]["stale"])

    def test_mesa_signed_numeric_order_and_rejections(self) -> None:
        koji = "https://kojipkgs.fedoraproject.org/packages/mesa"
        responses = {
            f"{koji}/": text_resp(
                '<a href="26.3.2/">26.3.2/</a> <a href="26.3.10/">26.3.10/</a> <a href="26.3.11/">26.3.11/</a>'
            ),
            # 26.3.11 has only fc44 (wrong release) and unsigned fc45
            f"{koji}/26.3.11/": text_resp('<a href="1.fc44/">1.fc44/</a> <a href="1.fc45/">1.fc45/</a>'),
            # 26.3.10: 2.fc45 missing mesa-filesystem; 1.fc45 has both signed RPMs
            f"{koji}/26.3.10/": text_resp('<a href="1.fc45/">1.fc45/</a> <a href="2.fc45/">2.fc45/</a>'),
            f"{koji}/26.3.10/2.fc45/data/signed/f577861e/x86_64/": text_resp(
                "mesa-vulkan-drivers-26.3.10-2.fc45.x86_64.rpm"
            ),
            f"{koji}/26.3.10/1.fc45/data/signed/f577861e/x86_64/": text_resp(
                "mesa-vulkan-drivers-26.3.10-1.fc45.x86_64.rpm mesa-filesystem-26.3.10-1.fc45.x86_64.rpm"
            ),
            f"{koji}/26.3.2/": text_resp('<a href="2.fc45/">2.fc45/</a>'),
            f"{koji}/26.3.2/2.fc45/data/signed/f577861e/x86_64/": text_resp(
                "mesa-vulkan-drivers-26.3.2-2.fc45.x86_64.rpm mesa-filesystem-26.3.2-2.fc45.x86_64.rpm"
            ),
        }
        got = cu.find_latest_signed_mesa(FakeHttpClient(responses), koji, "f577861e", "45")
        self.assertEqual(got, "26.3.10-1.fc45")

    def test_copr_npu_requires_succeeded_chroot(self) -> None:
        responses = {
            "https://copr.fedorainfracloud.org/api_3/package/list?ownername=abn&projectname=amd-npu&with_latest_succeeded_build=true": json_resp(
                {
                    "items": [
                        {
                            "name": "fastflowlm",
                            "builds": {"latest_succeeded": {"id": 100, "source_package": {"version": "1.0.16-1"}}},
                        },
                        {
                            "name": "hrx",
                            "builds": {"latest_succeeded": {"id": 101, "source_package": {"version": "0.3.0-9"}}},
                        },
                        {
                            "name": "xrt",
                            "builds": {"latest_succeeded": {"id": 102, "source_package": {"version": "2.28.58-1"}}},
                        },
                    ]
                }
            ),
            "https://copr.fedorainfracloud.org/api_3/build-chroot?build_id=100&chrootname=fedora-45-x86_64": json_resp(
                {"state": "failed"}
            ),
            "https://copr.fedorainfracloud.org/api_3/build-chroot?build_id=101&chrootname=fedora-45-x86_64": json_resp(
                {"state": "succeeded"}
            ),
            "https://copr.fedorainfracloud.org/api_3/build-chroot?build_id=102&chrootname=fedora-45-x86_64": json_resp(
                {"state": "succeeded"}
            ),
        }
        got = cu.find_latest_copr_npu(
            FakeHttpClient(responses),
            "https://download.copr.fedorainfracloud.org/results/abn/amd-npu",
            "45",
        )
        self.assertNotIn("FLM_VERSION", got)
        self.assertEqual(got["HRX_VERSION"], "0.3.0-9.fc45")
        self.assertEqual(got["XRT_VERSION"], "2.28.58-1.fc45")

    def test_vllm_omni_same_minor_tier2_and_new_minor_tier3(self) -> None:
        sha_final = "f" * 40 + "0" * 24
        sha_next = "9" * 64
        responses = {
            "https://pypi.org/pypi/vllm-omni/json": json_resp(
                {
                    "releases": {
                        "0.35.0rc1": [
                            {
                                "filename": "vllm_omni-0.35.0rc1-py3-none-any.whl",
                                "url": "https://files.pythonhosted.org/packages/1/vllm_omni-0.35.0rc1-py3-none-any.whl",
                                "digests": {"sha256": "d" * 64},
                            }
                        ],
                        "0.35.0": [
                            {
                                "filename": "vllm_omni-0.35.0-py3-none-any.whl",
                                "url": "https://files.pythonhosted.org/packages/2/vllm_omni-0.35.0-py3-none-any.whl",
                                "digests": {"sha256": sha_final},
                            }
                        ],
                        "0.36.0": [
                            {
                                "filename": "vllm_omni-0.36.0-py3-none-any.whl",
                                "url": "https://files.pythonhosted.org/packages/3/vllm_omni-0.36.0-py3-none-any.whl",
                                "digests": {"sha256": sha_next},
                            }
                        ],
                    }
                }
            )
        }
        best, newer = cu.find_pypi_wheel(
            FakeHttpClient(responses),
            "vllm-omni",
            "-py3-none-any.whl",
            allow_prerelease=True,
            target_minor=(0, 35),
        )
        assert best is not None and newer is not None
        self.assertEqual(best["version"], "0.35.0")
        self.assertEqual(best["sha256"], sha_final)
        self.assertEqual(newer["version"], "0.36.0")

    def test_tier2_full_and_apply_idempotent_and_safe_doc_sync(self) -> None:
        pins = _base_pins()
        new_build_dig = "sha256:" + "3" * 64
        new_rt_dig = "sha256:" + "4" * 64
        new_loom_sha = "5" * 64
        new_lb_sha = "6" * 40
        koji = pins["MESA_KOJI"]
        responses: dict[str, cu.HttpResponse | Exception] = {
            "https://registry.fedoraproject.org/v2/fedora/manifests/45": cu.HttpResponse(
                b"{}", {"docker-content-digest": new_build_dig}
            ),
            "https://registry.fedoraproject.org/v2/fedora-minimal/manifests/45": cu.HttpResponse(
                b"{}", {"docker-content-digest": new_rt_dig}
            ),
            f"{koji}/": text_resp('<a href="26.3.2/">26.3.2/</a>'),
            f"{koji}/26.3.2/": text_resp('<a href="2.fc45/">2.fc45/</a>'),
            f"{koji}/26.3.2/2.fc45/data/signed/f577861e/x86_64/": text_resp(
                "mesa-vulkan-drivers-26.3.2-2.fc45.x86_64.rpm mesa-filesystem-26.3.2-2.fc45.x86_64.rpm"
            ),
            "https://copr.fedorainfracloud.org/api_3/package/list?ownername=abn&projectname=amd-npu&with_latest_succeeded_build=true": json_resp(
                {"items": []}
            ),
            "https://pypi.org/pypi/hrx-loom/json": json_resp(
                {
                    "releases": {
                        "0.4.0": [
                            {
                                "filename": "hrx_loom-0.4.0-py3-none-manylinux_2_39_x86_64.whl",
                                "url": "https://files.pythonhosted.org/packages/99/hrx_loom-0.4.0-py3-none-manylinux_2_39_x86_64.whl",
                                "digests": {"sha256": new_loom_sha},
                            }
                        ]
                    }
                }
            ),
            "https://pypi.org/pypi/infinity-emb/json": json_resp({"releases": {}}),
            "https://pypi.org/pypi/diffusers/json": json_resp({"releases": {}}),
            "https://pypi.org/pypi/vllm-omni/json": json_resp(
                {
                    "releases": {
                        "0.36.0": [
                            {
                                "filename": "vllm_omni-0.36.0-py3-none-any.whl",
                                "url": "https://files.pythonhosted.org/packages/88/vllm_omni-0.36.0-py3-none-any.whl",
                                "digests": {"sha256": "7" * 64},
                            }
                        ]
                    }
                }
            ),
            "https://api.github.com/repos/Luce-Org/lucebox/commits/HEAD": json_resp({"sha": new_lb_sha}),
            f"https://api.github.com/repos/Luce-Org/lucebox/compare/{pins['LUCEBOX_REF']}...{new_lb_sha}": json_resp(
                {"ahead_by": 3}
            ),
        }
        updates, _, omni_newer = cu.check_tier2(pins, FakeHttpClient(responses))
        self.assertEqual(updates["LOOM_VERSION"]["new"], "0.4.0")
        self.assertEqual(updates["LOOM_WHL_SHA256"]["new"], new_loom_sha)
        self.assertEqual(updates["LUCEBOX_REF"]["new"], new_lb_sha)
        self.assertNotIn("VLLM_OMNI_VERSION", updates)
        assert omni_newer is not None and omni_newer["version"] == "0.36.0"

        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            (root / "versions").mkdir()
            (root / "engines/lucebox").mkdir(parents=True)
            (root / "docs/reference").mkdir(parents=True)
            (root / "versions/common.mk").write_text(
                f"FEDORA_BUILD_BASE   := {pins['FEDORA_BUILD_BASE']}\n"
                f"FEDORA_RUNTIME_BASE := {pins['FEDORA_RUNTIME_BASE']}\n"
                f"MESA_VERSION        ?= {pins['MESA_VERSION']}\n",
                encoding="utf-8",
            )
            (root / "versions/amd.mk").write_text(
                f"LOOM_VERSION    ?= {pins['LOOM_VERSION']}\n"
                f"LOOM_WHL_URL    ?= {pins['LOOM_WHL_URL']}\n"
                f"LOOM_WHL_SHA256 ?= {pins['LOOM_WHL_SHA256']}\n",
                encoding="utf-8",
            )
            (root / "engines/lucebox/lucebox.mk").write_text(
                f"LUCEBOX_REF ?= {pins['LUCEBOX_REF']}\n",
                encoding="utf-8",
            )
            (root / "docs/reference/matrix-and-tags.md").write_text(
                f"build: sha256:{'1'*8}...\n"
                f"rt: sha256:{'2'*8}...\n"
                "loom: localhost/loom:rocm-0.3.0\n"
                "hrx: localhost/flm:1.0.15-1.fc45-hrx0.3.0-8.fc45\n"
                f"lb: {pins['LUCEBOX_REF']}\n",
                encoding="utf-8",
            )
            (root / "docs/reference/environment-variables.md").write_text(
                "loom: `0.3.0` hrx: `0.3.0-8.fc45`\n",
                encoding="utf-8",
            )

            modified = cu.apply_tier2(root, {"tier2": updates})
            self.assertIn("versions/common.mk", modified)
            self.assertIn("versions/amd.mk", modified)
            self.assertIn("engines/lucebox/lucebox.mk", modified)

            mat = (root / "docs/reference/matrix-and-tags.md").read_text(encoding="utf-8")
            self.assertIn(f"sha256:{'3'*8}...", mat)
            self.assertIn("rocm-0.4.0", mat)
            self.assertIn("hrx0.3.0-8.fc45", mat)
            self.assertIn(new_lb_sha, mat)

            env_doc = (root / "docs/reference/environment-variables.md").read_text(encoding="utf-8")
            self.assertIn("`0.4.0`", env_doc)
            self.assertIn("`0.3.0-8.fc45`", env_doc)

            # Applying again must produce zero edits.
            self.assertEqual(cu.apply_tier2(root, {"tier2": updates}), [])

    def test_apply_tier2_rejects_invalid_values(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            with self.assertRaises(ValueError):
                cu.apply_tier2(root, {"tier2": {"LOOM_WHL_SHA256": {"old": "a" * 64, "new": "not-a-sha"}}})
            with self.assertRaises(ValueError):
                cu.apply_tier2(root, {"tier2": {"GO_FORWARD_TORCH": {"old": "1", "new": "2"}}})

    def test_tier3_rocm_torch_vllm_flm(self) -> None:
        pins = _base_pins()
        responses: dict[str, cu.HttpResponse | Exception] = {
            cu.STABLE_TARBALL_URL: text_resp(
                'therock-dist-linux-multiarch-10.2.0.tar.gz '
                'therock-dist-linux-multiarch-10.3.0.tar.gz '
                'therock-dist-linux-multiarch-11.0.0.tar.gz'
            ),
            f"{pins['GO_FORWARD_INDEX']}torch/": text_resp(
                '<a href="torch-2.15.0%2Brocm10.2.0-cp314-cp314-linux_x86_64.whl">x</a>'
            ),
            f"{pins['GO_FORWARD_INDEX']}torchvision/": text_resp(
                '<a href="torchvision-0.30.0%2Brocm10.2.0-cp314-cp314-linux_x86_64.whl">x</a>'
            ),
            f"{pins['GO_FORWARD_INDEX']}torchaudio/": text_resp(
                '<a href="torchaudio-2.11.1%2Brocm10.2.0-cp314-cp314-linux_x86_64.whl">x</a>'
            ),
            "https://api.github.com/repos/vllm-project/vllm/releases?per_page=10": json_resp(
                [{"tag_name": "v0.36.0", "prerelease": False, "draft": False}]
            ),
            "https://raw.githubusercontent.com/vllm-project/vllm/v0.36.0/pyproject.toml": text_resp(
                'dependencies = ["torch == 2.15.0"]\n'
            ),
            f"{pins['GO_FORWARD_FRAMEWORKS']}/vllm/": text_resp(
                '<a href="vllm-0.36.0%2Brocm10.3.0-cp314-cp314-linux_x86_64.whl">v</a>'
            ),
            f"{pins['GO_FORWARD_FRAMEWORKS']}/amd-aiter/": text_resp(
                '<a href="amd_aiter-0.1.25-cp314-cp314-linux_x86_64.whl">a</a>'
            ),
            "https://api.github.com/repos/FastFlowLM/FastFlowLM/releases?per_page=5": json_resp(
                [{"tag_name": "v1.0.16", "prerelease": False, "draft": False}]
            ),
        }
        t3 = cu.check_tier3(pins, FakeHttpClient(responses), omni_newer_minor={"version": "0.36.0"})
        self.assertTrue(t3["rocm_sdk_update"])
        self.assertEqual(t3["rocm_sdk_latest"], "10.3.0")
        comps = {f["component"] for f in t3["findings"]}
        self.assertIn("ROCm SDK (same major)", comps)
        self.assertIn("ROCm SDK (new major)", comps)
        self.assertIn("torch", comps)
        self.assertIn("vLLM release", comps)
        self.assertIn("AMD prebuilt vLLM wheel", comps)
        self.assertIn("amd-aiter wheel", comps)
        self.assertIn("vLLM-Omni (new minor)", comps)
        self.assertIn("FastFlowLM upstream vs Copr", comps)

    def test_tier3_torch_minor_bump_held_until_triplet_and_vllm_ready(self) -> None:
        pins = _base_pins()

        def base_responses(
            tv_html: str, ta_html: str, vllm_pyproject: str
        ) -> dict[str, cu.HttpResponse | Exception]:
            return {
                cu.STABLE_TARBALL_URL: text_resp("therock-dist-linux-multiarch-10.2.0.tar.gz"),
                f"{pins['GO_FORWARD_INDEX']}torch/": text_resp(
                    '<a href="torch-2.15.0%2Brocm10.2.0-cp314-cp314-linux_x86_64.whl">x</a>'
                ),
                f"{pins['GO_FORWARD_INDEX']}torchvision/": text_resp(tv_html),
                f"{pins['GO_FORWARD_INDEX']}torchaudio/": text_resp(ta_html),
                "https://api.github.com/repos/vllm-project/vllm/releases?per_page=10": json_resp(
                    [{"tag_name": "v0.35.0", "prerelease": False, "draft": False}]
                ),
                "https://raw.githubusercontent.com/vllm-project/vllm/v0.35.0/pyproject.toml": text_resp(
                    vllm_pyproject
                ),
                f"{pins['GO_FORWARD_FRAMEWORKS']}/vllm/": text_resp(""),
                f"{pins['GO_FORWARD_FRAMEWORKS']}/amd-aiter/": text_resp(""),
                "https://api.github.com/repos/FastFlowLM/FastFlowLM/releases?per_page=5": json_resp(
                    [{"tag_name": "v1.0.15", "prerelease": False, "draft": False}]
                ),
                "https://pypi.org/pypi/vllm-omni/json": json_resp({"releases": {}}),
            }

        # Case A: missing torchvision/torchaudio and vLLM still pins torch 2.14.0
        t3_a = cu.check_tier3(
            pins,
            FakeHttpClient(base_responses("", "", 'dependencies = ["torch == 2.14.0"]\n')),
            omni_newer_minor=None,
            copr_flm_version="1.0.15-1.fc45",
        )
        self.assertEqual([f["component"] for f in t3_a["findings"]], [])
        self.assertEqual(len(t3_a["blocked"]), 1)
        self.assertEqual(t3_a["blocked"][0]["component"], "torch")
        self.assertIn("torchvision", t3_a["blocked"][0]["note"])
        self.assertIn("torchaudio", t3_a["blocked"][0]["note"])
        self.assertIn("vLLM v0.35.0 pins torch 2.14", t3_a["blocked"][0]["note"])
        summary_a = cu.render_summary({"tier3": t3_a})
        self.assertIn("Held / Waiting on Upstream", summary_a)
        self.assertIn("torch", summary_a)

        # Case B: complete triplet, but vLLM still pins torch 2.14.0
        tv_new = '<a href="torchvision-0.30.0%2Brocm10.2.0-cp314-cp314-linux_x86_64.whl">x</a>'
        ta_new = '<a href="torchaudio-2.11.1%2Brocm10.2.0-cp314-cp314-linux_x86_64.whl">x</a>'
        t3_b = cu.check_tier3(
            pins,
            FakeHttpClient(base_responses(tv_new, ta_new, 'dependencies = ["torch == 2.14.0"]\n')),
            omni_newer_minor=None,
            copr_flm_version="1.0.15-1.fc45",
        )
        self.assertEqual([f["component"] for f in t3_b["findings"]], [])
        self.assertEqual(len(t3_b["blocked"]), 1)
        self.assertIn("vLLM v0.35.0 pins torch 2.14", t3_b["blocked"][0]["note"])
        self.assertNotIn("torchvision", t3_b["blocked"][0]["note"])
        self.assertNotIn("torchaudio", t3_b["blocked"][0]["note"])

        # Case C: complete triplet and vLLM pins torch 2.15.0 (ignoring comment) -> actionable
        t3_c = cu.check_tier3(
            pins,
            FakeHttpClient(
                base_responses(
                    tv_new,
                    ta_new,
                    '# "torch == 2.13.0"\ndependencies = ["torch == 2.15.0"]\n',
                )
            ),
            omni_newer_minor=None,
            copr_flm_version="1.0.15-1.fc45",
        )
        self.assertEqual(t3_c["blocked"], [])
        comps_c = {f["component"] for f in t3_c["findings"]}
        self.assertEqual(comps_c, {"torch", "torchvision", "torchaudio"})

        # Case D: same-minor torch patch bump (2.14.0 -> 2.14.1) is never held
        patch_resp = base_responses("", "", 'dependencies = ["torch == 2.14.0"]\n')
        patch_resp[f"{pins['GO_FORWARD_INDEX']}torch/"] = text_resp(
            '<a href="torch-2.14.1%2Brocm10.2.0-cp314-cp314-linux_x86_64.whl">x</a>'
        )
        t3_d = cu.check_tier3(
            pins, FakeHttpClient(patch_resp), copr_flm_version="1.0.15-1.fc45"
        )
        self.assertEqual(t3_d["blocked"], [])
        self.assertEqual([f["component"] for f in t3_d["findings"]], ["torch"])

        # Case E: +rocm suffix mismatch holds torch bump when ROCm SDK updates
        rocm_resp = base_responses(tv_new, ta_new, 'dependencies = ["torch == 2.15.0"]\n')
        rocm_resp[cu.STABLE_TARBALL_URL] = text_resp("therock-dist-linux-multiarch-10.3.0.tar.gz")
        rocm_resp[f"{pins['GO_FORWARD_INDEX']}torch/"] = text_resp(
            '<a href="torch-2.15.0%2Brocm10.3.0-cp314-cp314-linux_x86_64.whl">x</a>'
        )
        t3_e = cu.check_tier3(
            pins, FakeHttpClient(rocm_resp), copr_flm_version="1.0.15-1.fc45"
        )
        self.assertEqual(len(t3_e["blocked"]), 1)
        self.assertIn("torchvision", t3_e["blocked"][0]["note"])
        self.assertIn("torchaudio", t3_e["blocked"][0]["note"])

        # Case F: main() with blocked-only sets tier3_has_updates=false and skips issue.md
        with tempfile.TemporaryDirectory() as td:
            gh_out = Path(td) / "github_output"
            issue_md = Path(td) / "issue.md"
            with (
                mock.patch.object(cu, "load_pins", return_value=pins),
                mock.patch.object(
                    cu,
                    "HttpClient",
                    return_value=FakeHttpClient(
                        base_responses("", "", 'dependencies = ["torch == 2.14.0"]\n')
                    ),
                ),
                mock.patch.dict(os.environ, {"GITHUB_OUTPUT": str(gh_out)}, clear=False),
            ):
                rc = cu.main(
                    [
                        "--mode",
                        "check",
                        "--tier",
                        "3",
                        "--owner",
                        "roundhouse-is",
                        "--issue-body-out",
                        str(issue_md),
                    ]
                )
            self.assertEqual(rc, 0)
            self.assertIn("tier3_has_updates=false\n", gh_out.read_text(encoding="utf-8"))
            self.assertFalse(issue_md.exists())

    def test_tier3_flm_uses_copr_latest_succeeded(self) -> None:
        pins = _base_pins()
        responses: dict[str, cu.HttpResponse | Exception] = {
            cu.STABLE_TARBALL_URL: text_resp("therock-dist-linux-multiarch-10.2.0.tar.gz"),
            f"{pins['GO_FORWARD_INDEX']}torch/": text_resp(""),
            f"{pins['GO_FORWARD_INDEX']}torchvision/": text_resp(""),
            f"{pins['GO_FORWARD_INDEX']}torchaudio/": text_resp(""),
            "https://api.github.com/repos/vllm-project/vllm/releases?per_page=10": json_resp(
                [{"tag_name": "v0.35.0", "prerelease": False, "draft": False}]
            ),
            f"{pins['GO_FORWARD_FRAMEWORKS']}/vllm/": text_resp(""),
            f"{pins['GO_FORWARD_FRAMEWORKS']}/amd-aiter/": text_resp(""),
            "https://api.github.com/repos/FastFlowLM/FastFlowLM/releases?per_page=5": json_resp(
                [{"tag_name": "v1.0.17", "prerelease": False, "draft": False}]
            ),
            "https://pypi.org/pypi/vllm-omni/json": json_resp({"releases": {}}),
        }
        t3_built = cu.check_tier3(
            pins, FakeHttpClient(responses), copr_flm_version="1.0.17-1.fc45"
        )
        self.assertNotIn(
            "FastFlowLM upstream vs Copr", {f["component"] for f in t3_built["findings"]}
        )
        t3_lag = cu.check_tier3(
            pins, FakeHttpClient(responses), copr_flm_version="1.0.15-1.fc45"
        )
        self.assertIn(
            "FastFlowLM upstream vs Copr", {f["component"] for f in t3_lag["findings"]}
        )
        # Older Copr version must not downgrade effective current version.
        t3_older = cu.check_tier3(
            pins, FakeHttpClient(responses), copr_flm_version="1.0.14-1.fc45"
        )
        flm_finding = next(
            f for f in t3_older["findings"] if f["component"] == "FastFlowLM upstream vs Copr"
        )
        self.assertEqual(flm_finding["current"], "1.0.15-1.fc45")

    def test_affected_engines_mapping_and_git_comment_only(self) -> None:
        base = {"MESA_VERSION": "26.3.2-2.fc45", "LUCEBOX_REF": "a" * 40, "FEDORA_RUNTIME_BASE": "x"}
        self.assertEqual(cu.affected_engines(base, {**base, "MESA_VERSION": "26.3.3-1.fc45"}), "llamacpp-vulkan sdcpp-vulkan audiocpp-vulkan loom-vulkan")
        self.assertEqual(cu.affected_engines(base, {**base, "LUCEBOX_REF": "b" * 40}), "lucebox")
        self.assertEqual(
            cu.affected_engines(base, {**base, "MESA_VERSION": "26.3.3-1.fc45", "LUCEBOX_REF": "b" * 40}),
            "llamacpp-vulkan sdcpp-vulkan audiocpp-vulkan lucebox loom-vulkan",
        )
        self.assertEqual(cu.affected_engines(base, {**base, "FEDORA_RUNTIME_BASE": "y"}), "all")
        self.assertEqual(cu.affected_engines(base, dict(base)), "")

        with tempfile.TemporaryDirectory() as td:
            repo = Path(td)
            subprocess.run(["git", "init", "-q"], cwd=repo, check=True)
            subprocess.run(["git", "config", "user.email", "t@example.invalid"], cwd=repo, check=True)
            subprocess.run(["git", "config", "user.name", "t"], cwd=repo, check=True)
            (repo / "versions").mkdir()
            common = repo / "versions/common.mk"
            common.write_text("# comment 1\nMESA_VERSION ?= 26.3.2-2.fc45\n", encoding="utf-8")
            subprocess.run(["git", "add", "."], cwd=repo, check=True)
            subprocess.run(["git", "commit", "-q", "-m", "c1"], cwd=repo, check=True)
            c1 = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=repo, text=True).strip()
            common.write_text("# comment 2\nMESA_VERSION ?= 26.3.2-2.fc45\n", encoding="utf-8")
            subprocess.run(["git", "add", "."], cwd=repo, check=True)
            subprocess.run(["git", "commit", "-q", "-m", "c2"], cwd=repo, check=True)
            c2 = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=repo, text=True).strip()
            self.assertEqual(
                cu.affected_engines(cu.load_pins_from_git(repo, c1), cu.load_pins_from_git(repo, c2)),
                "",
            )

    def test_http_client_strips_auth_on_redirect(self) -> None:
        client = cu.HttpClient(github_token="gh-secret")
        req = client.build_request(
            "https://ghcr.io/v2/roundhouse-is/llamacpp/blobs/sha256:abc",
            {"Authorization": "Bearer ghcr-tok"},
        )
        self.assertIn("Authorization", req.unredirected_hdrs)
        self.assertNotIn("Authorization", req.headers)
        redirected = urllib.request.HTTPRedirectHandler().redirect_request(
            req,
            None,
            307,
            "Temporary Redirect",
            {},
            "https://pkg-containers.githubusercontent.com/blob?sig=1",
        )
        assert redirected is not None
        self.assertNotIn("Authorization", redirected.headers)
        self.assertNotIn("Authorization", redirected.unredirected_hdrs)

        gh_req = client.build_request("https://api.github.com/repos/a/b/commits/HEAD")
        self.assertEqual(gh_req.unredirected_hdrs.get("Authorization"), "Bearer gh-secret")
        self.assertNotIn("Authorization", gh_req.headers)

    def test_apply_tier2_against_real_repo_docs_and_prewrite_validation(self) -> None:
        real_pins = cu.load_pins(REPO_ROOT)
        new_loom_sha = "1" * 64
        new_build = "registry.fedoraproject.org/fedora:45@sha256:" + "a" * 64
        new_rt = "registry.fedoraproject.org/fedora-minimal:45@sha256:" + "b" * 64
        updates = {
            "FEDORA_BUILD_BASE": {"old": real_pins["FEDORA_BUILD_BASE"], "new": new_build},
            "FEDORA_RUNTIME_BASE": {"old": real_pins["FEDORA_RUNTIME_BASE"], "new": new_rt},
            "MESA_VERSION": {"old": real_pins["MESA_VERSION"], "new": "26.3.9-1.fc45"},
            "FLM_VERSION": {"old": real_pins["FLM_VERSION"], "new": "1.0.99-1.fc45"},
            "LOOM_VERSION": {"old": real_pins["LOOM_VERSION"], "new": "0.4.0"},
            "LOOM_WHL_SHA256": {"old": real_pins["LOOM_WHL_SHA256"], "new": new_loom_sha},
            "VLLM_OMNI_VERSION": {"old": "0.35.0", "new": "0.35.1"},
        }
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            for rel in (*cu.PIN_FILES, *cu.DOC_SYNC_FILES):
                dst = root / rel
                dst.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(REPO_ROOT / rel, dst)

            # Verify invalid old value fails BEFORE writing versions/*.mk.
            orig_common = (root / "versions/common.mk").read_text(encoding="utf-8")
            with self.assertRaises(ValueError):
                cu.apply_tier2(
                    root,
                    {
                        "tier2": {
                            "FEDORA_BUILD_BASE": {"old": "no-digest-here", "new": new_build},
                        }
                    },
                )
            self.assertEqual((root / "versions/common.mk").read_text(encoding="utf-8"), orig_common)
            with self.assertRaises(ValueError):
                cu.apply_tier2(
                    root,
                    {
                        "tier2": {
                            "LOOM_WHL_SHA256": {"old": "short", "new": new_loom_sha},
                        }
                    },
                )

            # Rewrite VLLM_OMNI_VERSION to final 0.35.0 to test non-clobbering of vLLM refs.
            amd_text = (root / "versions/amd.mk").read_text(encoding="utf-8")
            (root / "versions/amd.mk").write_text(
                amd_text.replace(real_pins["VLLM_OMNI_VERSION"], "0.35.0", 1), encoding="utf-8"
            )
            cu.apply_tier2(root, {"tier2": updates})
            mat = (root / "docs/reference/matrix-and-tags.md").read_text(encoding="utf-8")
            self.assertIn("localhost/loom:rocm-0.4.0-import", mat)
            self.assertIn("localhost/loom:vulkan-mesa26.3.9-1.fc45-0.4.0-import", mat)
            self.assertIn("localhost/llamacpp:vulkan-mesa26.3.9-1.fc45-b11515", mat)
            self.assertIn("localhost/flm:1.0.99-1.fc45-hrx0.3.0-8.fc45", mat)
            self.assertIn(f"{new_loom_sha[:16]}...", mat)
            # vLLM refs must NOT be corrupted by VLLM_OMNI_VERSION 0.35.0 -> 0.35.1.
            self.assertIn("v0.35.0", mat)
            self.assertIn("0.34.0/0.35.0", mat)
            # HRX version must NOT be corrupted by LOOM_VERSION 0.3.0 -> 0.4.0.
            self.assertIn("hrx0.3.0-8.fc45", mat)
            self.assertIn("0.3.0-8.fc45", mat)

    def test_vllm_omni_final_does_not_bounce_to_rc_and_post_validators(self) -> None:
        pins = _base_pins()
        pins["VLLM_OMNI_VERSION"] = "0.35.0"
        responses: dict[str, cu.HttpResponse | Exception] = {
            "https://pypi.org/pypi/vllm-omni/json": json_resp(
                {
                    "releases": {
                        "0.35.0": [
                            {
                                "filename": "vllm_omni-0.35.0-py3-none-any.whl",
                                "url": "https://files.pythonhosted.org/packages/1/vllm_omni-0.35.0-py3-none-any.whl",
                                "digests": {"sha256": "1" * 64},
                            }
                        ],
                        "0.35.1rc1": [
                            {
                                "filename": "vllm_omni-0.35.1rc1-py3-none-any.whl",
                                "url": "https://files.pythonhosted.org/packages/2/vllm_omni-0.35.1rc1-py3-none-any.whl",
                                "digests": {"sha256": "2" * 64},
                            }
                        ],
                    }
                }
            ),
        }
        updates, rows, _ = cu.check_tier2(pins, FakeHttpClient(responses))
        self.assertNotIn("VLLM_OMNI_VERSION", updates)
        omni_row = next(r for r in rows if r["pin"] == "VLLM_OMNI_VERSION")
        self.assertFalse(omni_row["changed"])
        # .postN versions must pass PIN_VALIDATORS.
        self.assertIsNotNone(cu.PIN_VALIDATORS["DIFFUSERS_VERSION"].match("0.43.0.post1"))
        self.assertIsNotNone(cu.PIN_VALIDATORS["VLLM_OMNI_VERSION"].match("0.35.0.post1"))
        self.assertIsNotNone(cu.PIN_VALIDATORS["LOOM_VERSION"].match("0.3.0.post2"))

    def test_tier2_isolates_source_errors_and_compare_404(self) -> None:
        pins = _base_pins()
        new_lb_sha = "8" * 40
        responses: dict[str, cu.HttpResponse | Exception] = {
            "https://registry.fedoraproject.org/v2/fedora/manifests/45": RuntimeError("boom"),
            "https://registry.fedoraproject.org/v2/fedora-minimal/manifests/45": cu.HttpResponse(
                b"{}", {"docker-content-digest": "sha256:" + "9" * 64}
            ),
            "https://api.github.com/repos/Luce-Org/lucebox/commits/HEAD": json_resp({"sha": new_lb_sha}),
            # /compare intentionally omitted -> raises HttpNotFoundError (404)
        }
        updates, rows, _ = cu.check_tier2(pins, FakeHttpClient(responses))
        self.assertIn("FEDORA_RUNTIME_BASE", updates)
        self.assertEqual(updates["LUCEBOX_REF"]["new"], new_lb_sha)
        by_pin = {r["pin"]: r for r in rows}
        self.assertIn("check failed: boom", by_pin["FEDORA_BUILD_BASE"]["note"])
        self.assertEqual(by_pin["MESA_VERSION"]["note"], "check failed: " + f"{pins['MESA_KOJI']}/")
        self.assertEqual(by_pin["LUCEBOX_REF"]["note"], "commit count unavailable")

    def test_affected_map_covers_all_version_file_vars(self) -> None:
        non_rebuild = {
            "STABLE_VER",
            "STABLE_PY",
            "STABLE_TORCH",
            "STABLE_TORCHVISION",
            "STABLE_TORCHAUDIO",
            "STABLE_INDEX_BASE",
            "STABLE_VLLM_REF",
            "empty",
            "space",
            "GPU_TARGETS_ORIGIN",
            "ROCM_SERIES",
            "LINE_IS_GOFORWARD",
            "family_of",
            "GPU_FAMILIES",
            "FAMILY",
        }
        texts = [
            (REPO_ROOT / "versions/common.mk").read_text(encoding="utf-8"),
            (REPO_ROOT / "versions/amd.mk").read_text(encoding="utf-8"),
        ]
        found_vars = set(cu.parse_make_pins_from_texts(texts))
        missing = sorted(found_vars - set(cu.AFFECTED_MAP) - non_rebuild)
        self.assertEqual(missing, [], f"unmapped version vars: {missing}")

    def test_rocm_nightly_ghcr_index_and_main_github_output(self) -> None:
        pins = _base_pins()
        # Nightly ROCm SDK selection
        nightly_html = (
            "therock-dist-linux-multiarch-10.4.0a20261218.tar.gz "
            "therock-dist-linux-multiarch-10.4.0a20261219.tar.gz "
            "therock-dist-linux-multiarch-11.0.0a20261220.tar.gz"
        )
        latest, newer_major = cu.find_latest_rocm_sdk(
            FakeHttpClient({cu.NIGHTLY_TARBALL_URL: text_resp(nightly_html)}),
            "multiarch",
            "10.4.0a20261218",
        )
        self.assertEqual(latest, "10.4.0a20261219")
        self.assertIsNone(newer_major)

        # Multi-arch OCI index path in ghcr_image_revision
        amd64_man_digest = "sha256:" + "c" * 64
        cfg_digest = "sha256:" + "d" * 64
        idx_client = FakeHttpClient(
            {
                "https://ghcr.io/v2/roundhouse-is/llamacpp/manifests/master": json_resp(
                    {
                        "manifests": [
                            {"platform": {"os": "linux", "architecture": "arm64"}, "digest": "sha256:" + "a" * 64},
                            {"platform": {"os": "linux", "architecture": "amd64"}, "digest": amd64_man_digest},
                        ]
                    }
                ),
                f"https://ghcr.io/v2/roundhouse-is/llamacpp/manifests/{amd64_man_digest}": json_resp(
                    {"config": {"digest": cfg_digest}}
                ),
                f"https://ghcr.io/v2/roundhouse-is/llamacpp/blobs/{cfg_digest}": json_resp(
                    {"config": {"Labels": {"org.opencontainers.image.revision": "e" * 40}}}
                ),
            }
        )
        self.assertEqual(cu.ghcr_image_revision(idx_client, "roundhouse-is", "llamacpp", "master"), "e" * 40)

        # main() writes GITHUB_OUTPUT cleanly for Tier 1
        llama_head = "f" * 40
        t1_responses: dict[str, cu.HttpResponse | Exception] = {
            "https://api.github.com/repos/ggml-org/llama.cpp/commits/master": json_resp({"sha": llama_head}),
            "https://api.github.com/repos/leejet/stable-diffusion.cpp/commits/master": json_resp({"sha": "2" * 40}),
            "https://api.github.com/repos/0xShug0/audio.cpp/commits/main": json_resp({"sha": "3" * 40}),
        }
        t1_responses.update(_ghcr_manifest_pair("llamacpp", f"rocm{pins['ROCM_VERSION']}-{pins['ARCH_TAG']}-master", llama_head))
        t1_responses.update(_ghcr_manifest_pair("llamacpp", f"vulkan-mesa{pins['MESA_VERSION']}-master", "0" * 40))
        t1_responses.update(_ghcr_manifest_pair("sdcpp", f"rocm{pins['ROCM_VERSION']}-{pins['ARCH_TAG']}-master", "2" * 40))
        t1_responses.update(_ghcr_manifest_pair("sdcpp", f"vulkan-mesa{pins['MESA_VERSION']}-master", "2" * 40))
        t1_responses.update(_ghcr_manifest_pair("audiocpp", f"rocm{pins['ROCM_VERSION']}-{pins['ARCH_TAG']}-main", "3" * 40))
        t1_responses.update(_ghcr_manifest_pair("audiocpp", f"vulkan-mesa{pins['MESA_VERSION']}-main", "3" * 40))

        with tempfile.TemporaryDirectory() as td:
            gh_out = Path(td) / "github_output"
            with (
                mock.patch.object(cu, "load_pins", return_value=pins),
                mock.patch.object(cu, "HttpClient", return_value=FakeHttpClient(t1_responses)),
                mock.patch.dict(os.environ, {"GITHUB_OUTPUT": str(gh_out)}, clear=False),
            ):
                rc = cu.main(["--mode", "check", "--tier", "1", "--owner", "roundhouse-is"])
            self.assertEqual(rc, 0)
            out_text = gh_out.read_text(encoding="utf-8")
            self.assertIn("tier1_engines=llamacpp-vulkan\n", out_text)
            self.assertIn("tier2_has_updates=false\n", out_text)
            self.assertIn("tier3_has_updates=false\n", out_text)


if __name__ == "__main__":
    unittest.main()
