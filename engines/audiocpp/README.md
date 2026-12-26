# audio.cpp (`engines/audiocpp/`)

[audio.cpp](https://github.com/0xShug0/audio.cpp) (`audiocpp_server`,
`audiocpp_cli`, `audiocpp_gguf`) compiled for AMD GPUs on ROCm
(HIP/hipBLASLt) or Vulkan (Mesa RADV), with no Python runtime or external
adapter.

## Build

```bash
# ROCm (defaults to GPU_TARGETS from versions/amd.mk and AUDIOCPP_REF=main)
make audiocpp AUDIOCPP_REF=main
make audiocpp GPU_TARGETS=gfx1201 AUDIOCPP_REF=<commit-or-tag>

# Vulkan (Mesa RADV, no ROCm)
make audiocpp BACKEND=vulkan AUDIOCPP_REF=<commit-or-tag>
make audiocpp/vulkan AUDIOCPP_REF=<commit-or-tag>

# Optional smaller model catalog (defaults to AUDIOCPP_MODEL_SET=full)
make audiocpp BACKEND=vulkan AUDIOCPP_MODEL_SET=custom AUDIOCPP_MODELS="ace_music;ace_step"
```

Both backends enable `ENGINE_ENABLE_CPU_ALL_VARIANTS=ON`, set
`GGML_BACKEND_DIR=/usr/local/lib64`, embed `model_specs/*.json`
(`AUDIOCPP_DEPLOYMENT_BUILD=ON`), and disable
`AUDIOCPP_BUILD_NATIVE_MODEL_MANAGER`. Shared `libggml*.so*` libraries and
backend plugins live in `/usr/local/lib64` (registered via
`/etc/ld.so.conf.d/audiocpp.conf` and `ldconfig`) so all three binaries share
one backend plugin without altering `LD_LIBRARY_PATH` or requiring symlinks in
`/usr/local/bin/`.

### ROCm tuning flags

- Defaults follow upstream `docs/build/HIP.md`: `GGML_HIP_NO_VMM=ON` (safe for
  mixed dGPU + iGPU `GPU_TARGETS`) and `ENGINE_ENABLE_CUDA_GRAPHS=ON`.
- On discrete-GPU-only builds, pass
  `AUDIOCPP_EXTRA_CMAKE_ARGS='-DGGML_HIP_NO_VMM=OFF'` to enable HIP VMM.
- On memory-constrained UMA iGPUs, pass
  `AUDIOCPP_EXTRA_CMAKE_ARGS='-DENGINE_ENABLE_CUDA_GRAPHS=OFF'` if graph warmup
  runs short of memory.
- The optional upstream `gfx1151_v1` HIP kernel implementation is compiled in
  and selected at runtime with `--backend hip --backend-impl gfx1151_v1`.

## Run

```bash
# Single model on ROCm device 0 (audiocpp_server requires --family with --model)
make audiocpp/run MODELS=/path/to/models MODEL=model.gguf AUDIOCPP_FAMILY=ace_music DEVICE=0 PORT=8090

# Single model on Vulkan (Mesa RADV)
make audiocpp/run BACKEND=vulkan MODELS=/path/to/models MODEL=model.gguf AUDIOCPP_FAMILY=ace_music DEVICE=0 PORT=8090

# Multi-model JSON config
make audiocpp/run BACKEND=vulkan MODELS=/path/to/models AUDIOCPP_CONFIG=server.json DEVICE=0 PORT=8090
```

`audiocpp/run` always passes `--backend hip` (ROCm) or `--backend vulkan`
(Vulkan) because `audiocpp_server` defaults to `--backend cuda`. For a Unix
domain socket, mount the socket directory via `PODMAN_RUN_ARGS` and pass
`--host unix:/path.sock` via `EXTRA_ARGS` (`--port` is ignored for `unix:`
hosts, though `audiocpp/run` still passes `--network host` and prints the TCP
hint). When both `AUDIOCPP_CONFIG` and `MODEL` are set, `AUDIOCPP_CONFIG` takes
precedence.

## Tested

| Backend | Build | Size | Smoke checks (from `/`) |
|---|---|---|---|
| Vulkan (Mesa `26.3.3-1.fc45`) | `0xShug0/audio.cpp` `7285c5ae` (`main`), `AUDIOCPP_MODEL_SET=full`, `gcc 16.2.1` | 747 MB | `audiocpp_server --version` reports `backends: cpu,vulkan`; `audiocpp_cli --list-devices` loads `/usr/local/lib64/libggml-cpu-haswell.so`; `audiocpp_gguf --help` exits 0; zero missing shared libraries |
| ROCm (`10.1.0a20260822`, `gfx1201` build) | `0xShug0/audio.cpp` `7285c5ae` (`main`), `AUDIOCPP_MODEL_SET=full`, `clang 23.0.0` | 1.46 GB | `audiocpp_server --version` reports `backends: cpu,hip`; `audiocpp_cli --list-devices` loads `/usr/local/lib64/libggml-hip.so` and `/usr/local/lib64/libggml-cpu-haswell.so`; `audiocpp_gguf --help` exits 0; zero missing shared libraries (tested with `libomp.so` copied from `rocm-build` because the pre-`943cd4b` local `10.1.0a20260822` runtime base predated `libomp.so` retention in `bases/rocm/Containerfile`) |

End-to-end GPU inference was not run during image verification (no idle GPU
attached to these smoke tests).
