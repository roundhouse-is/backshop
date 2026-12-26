# AGENTS.md

Operational contract for backshop: inference engine images, AMD first class today with ROCm and Vulkan.

## Project

The project is backshop. It builds one image per engine under `engines/` on the bases the engines share under `bases/`, with the version pins split by lineage under `versions/` and the build graph split by concern under `mk/` (`docs/adr/0008-backshop-layout-by-engine.md`). AMD is first class today: ROCm and Vulkan (Mesa RADV) build and serve images for RDNA (RDNA3, RDNA3.5 and RDNA4). It provides lightweight, de-vendored, layer-cached OCI container images for compiling and serving inference runtimes: **llama.cpp**, **stable-diffusion.cpp** (`sdcpp`), **audio.cpp** (`audiocpp`), **vLLM**, **vLLM-Omni** (`vllm-omni`, layered on `vllm` with `VLLM_ROCM_USE_AITER=0`), and **lucebox** on the shared ROCm SDK lineage, **PyTorch** (`pytorch`) as a de-vendored Python base image, **Infinity** (`infinity_emb`) and **Diffusers** (`diffusers`, with a layered `-video` extension) on `pytorch`, llama.cpp, stable-diffusion.cpp, and audio.cpp on Vulkan, which carry no ROCm, **HRX Loom** (`engines/loom/`) on AMD GPUs via its bundled `libamdf` runtime (no ROCm SDK) and on Vulkan (Mesa RADV), and FastFlowLM on the AMD XDNA2 NPU (`engines/flm/Containerfile.npu`), which carries no GPU code and no driver. Remaining media engines (whisper, Kokoro) live in a separate downstream engines project built on these base images. The ROCm invariants below are unchanged by the wider scope (`docs/adr/0006-vulkan-backend-and-amd-enablement-scope.md`, `docs/adr/0007-fastflowlm-npu-image.md`). The working documentation lives in `docs/` as an OKF v0.2 bundle.

## Invariants

- Never run `sudo` or a host package manager unless explicitly requested.
- No AI slop: no marketing filler, no comments that merely restate code.
- Committed content is tool-agnostic and public-ready: no harness-specific files, no tokens, no hostnames, no absolute home paths.
- Docs move with the change. Any structural, architectural, or parameter change updates `docs/` in the same commit.
- Commits are logical units following Conventional Commits. Stage explicit paths, never `git add -A`.
- Automation over manual conformance: pre-commit hooks and `make check` own the quality gates.
- Parallel work happens in isolated worktrees, one scoped change per worktree.
- Scratch area `.agents/brain/` (`inbox/`, `outbox/`, `tasks/`, `assets/`) is local-only and gitignored.

### Load-Bearing Build Invariants

1. **Never remove `rocm-comgr`** (`docs/adr/0001-comgr-retention-gfx1201.md`): HIP device enumeration fails silently on gfx1201 without comgr, dropping to CPU.
2. **Never strip ROCm shared libraries** (`docs/adr/0003-forbid-elf-stripping-64k-pages.md`): ROCm `.so` files are 64K page-aligned; binutils `strip` resets them to 4K alignment, causing ELF loader rejection.
3. **Never bake `GPU_TARGETS` as an `ENV` in a base stage**: Inherited `ENV` shadows downstream `ARG` declarations in Docker/Podman scoping.
4. **Never delete files in a later layer to save space; scope them before they reach a shipped layer** (`docs/adr/0002-single-layer-rocblas-prune.md`): OverlayFS cannot reclaim parent layer bytes. Per-arch kernel data is scoped to `GPU_TARGETS` in the same `RUN` that unpacks the SDK.
5. **Retain `torch_shm_manager` in `torch/bin`** (`docs/guides/footprint-pruning.md`): Required for PyTorch multiprocessing IPC.
6. **Reassert de-vendored ROCm wheels** (`docs/adr/0004-vllm-devendor-pipeline.md`): PyPI backfills will undo ROCm wheels with CUDA/CPU variants if not reasserted with `--no-deps`.

## Automation and Conventions

- `make` is the single entry point and defaults to the help menu (`make help`).
- `make init` installs git pre-commit/commit-msg hooks and the `okf` CLI.
- `make check` is the full gate: runs all pre-commit hooks (hygiene, formats, shellcheck, hadolint, actionlint, the make dry-run matrix, and OKF validation).
- `make test` runs the OKF v0.2 bundle validation (`okf validate docs/`) and the make dry-run matrix (`tests/make-matrix.sh`). The matrix is hermetic: it unsets the pins and caller-facing knobs, puts `git` and `podman` stubs on `PATH`, and moves a developer's `local.mk` aside and back, so it needs no network, GPU or images.
- CI (`.github/workflows/build-and-release.yml`) validates inputs against strict patterns before use and passes them only through `env`, keeps rootless podman storage on `/mnt`, removes `therock/dist/*.tar.gz` after `make bases`, flattens release assets before uploading, and accepts `workflow_call` from `.github/workflows/check-updates.yml` (3-tier upstream monitor via `.github/scripts/check_updates.py`) and `.github/workflows/build-on-pin-merge.yml` (rebuilds affected engines when pin files change on `main`). Jobs serialize publishes per target/engine/release tag (`cancel-in-progress: false`) and isolate dry-runs (`cancel-in-progress: true`); `.github/scripts/check_release_freshness.py` guards both GHCR pushes (`--mode oci-push`, using `dev.backshop.ci.{run_id,run_attempt,repo_sha}` labels) and GitHub Releases (`--mode release`, including `make_latest`) with fail-closed API/registry checks. Non-ROCm engines (`llamacpp-vulkan`, `sdcpp-vulkan`, `audiocpp-vulkan`, `flm`, `flm-xrt`, `loom`, `loom-vulkan`) skip the ROCm fetch and bases; `loom` and `loom-vulkan` build both `serve` and `import`. `.github/workflows/ci.yml` cancels superseded PR runs, keeps `main` pushes uncancelled, and runs `tests/make-matrix.sh`, `tests/test_check_updates.py`, `tests/test_release_freshness.py`, `engines/diffusers/tests/test_diffusers_serve.py`, `okf validate docs/`, and an end-to-end `action.yml` test on `push` and `pull_request`.
- `make print-<VAR>` prints a resolved variable; `make -n <target>` shows the full podman command with every build arg.
- Escape hatches: `PODMAN_BUILD_ARGS` appends to every `podman build`, `PODMAN_RUN_ARGS` and `EXTRA_ARGS` append to an engine run before and after the image name, and a gitignored `local.mk` holds personal defaults. Quote a value with spaces.
- `make fmt` / `make lint` enforce file formatting and non-mutating checks.
- Build targets: `make bases`, `make llamacpp` (`BACKEND=rocm|vulkan`, `VARIANT=serve|bench|video`, plus `make llamacpp/video`), `make sdcpp` (`BACKEND=rocm|vulkan`), `make audiocpp` (`BACKEND=rocm|vulkan`, plus `make audiocpp/vulkan`), `make flm` (`FLM_RUNTIME=hrx|xrt`) and `make flm/xrt`, `make loom` (`BACKEND=rocm|vulkan`, `VARIANT=serve|import`, plus `make loom/import`), `make vllm` (`VARIANT=serve|video`, plus `make vllm/video`), `make vllm-omni` (after `make vllm`), `make pytorch`, `make lucebox`, `make infinity` (after `make pytorch`), `make diffusers` (`VARIANT=serve|video`, plus `make diffusers/video`, after `make pytorch`), `make recipes`, `make recipe/<name>`, `make recipe RECIPE=<path>`.
- Runtime targets: `llamacpp/run`, `sdcpp/run`, `audiocpp/run`, `vllm/run`, `vllm-omni/run`, `diffusers/run`, `lucebox/run`, `flm/run` and `loom/run`; `make run` dispatches to `llamacpp/run` (or `flm/run` with `BACKEND=npu`). `make shell IMG=<image>` opens a shell in a built image, defaulting to `BUILD_IMAGE`.
- Benchmark targets: `make bench/ab REF=... MODEL=...` (`scripts/bench-ab.sh`) and `make bench/npu` (`scripts/bench-npu.sh`, `WITH_VULKAN=1` adds the iGPU interference run).
- Website targets: `make site`, `make site/serve`, `make site/clean` (`docs/guides/website.md`).

## Verification

A change is done only when `make check` passes with real captured output. The local scratch area (`.agents/brain/`) holds temporary artifacts and notes and is never committed.

## Documentation

- [Overview](docs/overview.md)
- [Architecture](docs/architecture/index.md)
- [Architecture Decision Records (ADRs)](docs/adr/index.md)
- [Operator Guides](docs/guides/index.md)
- [Reference Specifications](docs/reference/index.md)
