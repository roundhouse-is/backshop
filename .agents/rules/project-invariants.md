# Project Rules & Invariants

These rules extend global engineering standards for this project (backshop: inference engine images, AMD first class with ROCm and Vulkan, vendors added only once tested on real hardware):

1. **Load-Bearing Invariants (`AGENTS.md`)**:
   - Never remove `rocm-comgr` (causes silent CPU fallback on gfx1201).
   - Never run `strip` on ROCm shared libraries (breaks 64K page alignment).
   - Never bake `GPU_TARGETS` as an `ENV` in a base image (shadows build args).
   - Never delete files in a later layer to save space; scope rocBLAS kernels to `GPU_TARGETS` in the unshipped `prune` stage.
   - Retain `torch_shm_manager` in `torch/bin` for multiprocessing IPC.
   - Reassert de-vendored wheels after transitive PyPI dependency backfills.

2. **Registry & Layer Discipline**:
   - No individual layer exceeding 5.5 GB uncompressed (~1.8 GB compressed).
   - Purge transitive CUDA/NVIDIA wheels and CDNA caches on RDNA builds.

3. **Documentation (OKF v0.2)**:
   - All documentation in `docs/` conforms to OKF v0.2 (`okf validate docs/`).
   - Every concept file carries valid YAML frontmatter with `type`, `title`, and `status` (`index.md` and `log.md` files are not concepts and are exempt).
   - Relative links only; no absolute `/home/` paths or file-scheme URIs.
   - Evolution of docs is tracked in `docs/log.md`.
