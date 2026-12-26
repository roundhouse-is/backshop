---
type: Guide
title: FastFlowLM on the XDNA2 NPU
description: How to build and run the FastFlowLM image on the AMD XDNA2 NPU, what the host must provide (amdxdna driver, firmware, unlimited memlock), how to lay out the tag-addressed model directory, how to benchmark it, and who builds what.
status: stable
tags: [guide, npu, xdna2, fastflowlm, amdxdna, memlock, copr]
---

# FastFlowLM on the XDNA2 NPU

`make flm` (`FLM_RUNTIME=hrx` default, or `FLM_RUNTIME=xrt` / `make flm/xrt`) builds an image of FastFlowLM, an LLM server for the AMD XDNA2 NPU in Ryzen AI parts (Strix Point, Strix Halo and Krackan). The decision and the measurements are in [ADR 0007](../adr/0007-fastflowlm-npu-image.md). The image holds only the user space; the driver is the host's.

## 1. Who Builds What

| Who | Builds | Pins |
|---|---|---|
| Copr project `abn/amd-npu` | the RPMs `fastflowlm`, `fastflowlm-hrx`, `hrx` (`FLM_RUNTIME=hrx`, default), and `fastflowlm-xrt`, `xrt-base`, `xrt-npu`, `xrt-plugin-amdxdna` (`FLM_RUNTIME=xrt`) | its own sources |
| This project | the OCI image from those RPMs on the digest-pinned Fedora bases (`engines/flm/Containerfile.npu`, `make flm`, `make flm/xrt`) | the RPM builds and the Copr key fingerprint, in `versions/amd.mk` |
| A consumer | nothing; it runs the image | the image by digest |

Remaining media engines (whisper, Kokoro) are out of scope here. They live in a separate engines project built on these base images. (`stable-diffusion.cpp` builds here via `engines/sdcpp/`, and `audio.cpp` via `engines/audiocpp/`.)

## 2. The Image

```sh
make flm        # -> localhost/flm:1.0.15-1.fc45-hrx0.3.0-8.fc45 (hrx default, 241 MB); prints image id and digest
make flm/xrt    # -> localhost/flm:1.0.15-1.fc45-xrt2.28.58-1.fc45 (XRT runtime, 482 MB); prints image id and digest
```

- Base `fedora-minimal:45` by digest; no ROCm, no GPU libraries.
- `FLM_RUNTIME` selects one of two mutually exclusive runtime variants:
  - **`hrx` (`FLM_RUNTIME=hrx`, default, `241 MB`):** installs `fastflowlm`, `fastflowlm-hrx`, and `hrx` with no XRT packages (`readlink -f /usr/bin/flm` resolves to `/usr/bin/flm-hrx`).
  - **`xrt` (`FLM_RUNTIME=xrt` or `make flm/xrt`, `482 MB`):** installs `fastflowlm`, `fastflowlm-xrt`, `xrt-base`, `xrt-npu`, and `xrt-plugin-amdxdna` with no `hrx` packages (`readlink -f /usr/bin/flm` resolves to `/usr/bin/flm-xrt`), registers `/opt/xilinx/xrt/lib64/` and `/usr/lib64/flm/xrt/` via `ldconfig`, and checks `ldd` across `/usr/bin/flm-xrt` and `/usr/lib64/flm/xrt/*.so`. Use this variant when workloads or downstream engines need the full XRT user space (for example `xrt::kernel` / `d3:lite` execution paths).
- `FLM_VERSION` (`fastflowlm`, `fastflowlm-hrx`, `fastflowlm-xrt`), `HRX_VERSION`, and `XRT_VERSION` are exact Copr builds. The Copr key is fetched in `copr-key`, its fingerprint must equal `COPR_KEY_FPR`, and every RPM must be signed by it, or the build fails. See ADR 0007.
- Entrypoint `/usr/bin/flm`; `FLM_MODEL_PATH=/flm` and `FLM_DISABLE_UPDATE_CHECK=1` are baked in. Port 52625 is `flm`'s default; `make run` passes `--port`.
- Labels: `org.opencontainers.image.version`, `flm.version`, `flm.backend=npu`, `flm.runtime` (`hrx` or `xrt`), `hrx.version` (on `serve`) or `xrt.version` (on `serve-xrt`), and `copr.key-fingerprint`.
- The digest `make flm` prints is the local manifest digest. A registry digest exists only after the image is pushed; pin that one.

## 3. What the Host Provides

| Need | Detail |
|---|---|
| Kernel driver | the in-tree `amdxdna` module (it appears in `lsmod`); the image carries none, so a kernel update needs no rebuild |
| Firmware | the NPU firmware from `linux-firmware` (`/usr/lib/firmware/amdnpu/`); the driver loads it, and `flm validate` reports `all_fw_ok: false` when it is too old |
| Device node | `/dev/accel/accel0`, usually group `render`; rootless podman needs `--group-add keep-groups` (crun) unless the node is world-writable |
| memlock | `--ulimit memlock=-1:-1`: the driver pins the buffers it maps, and `flm` fails under a low limit |
| SELinux | `--security-opt label=disable`, or the model mount is unreadable (`Permission denied` on `config.json`) |

### Check the stack without loading a model

```sh
podman run --rm --device /dev/accel/accel0 --ulimit memlock=-1:-1 \
  localhost/flm:1.0.15-1.fc45-hrx0.3.0-8.fc45 validate --json
```

It reports the kernel, firmware, column count, memlock limit and a final `"ready"`. Without a device it prints `"amd_device_found": false`, `"ready": false` and exits 1, so it runs anywhere. `flm --version` prints `FLM v1.0.15`.

`make run BACKEND=npu` (the same target as `make flm/run`) and `make bench/npu` check the device node first and stop with a message that names the `amdxdna` driver when it is missing, and check the model directory the same way. They then run `flm validate --json` in the container before serving, so a low memlock limit, a missing driver or missing firmware fails fast with the JSON that names it.

## 4. Model Directory

FastFlowLM models are addressed by tag (`llama3.2:1b`) and stored as one directory of four files:

```text
<models dir>/
  Llama-3.2-1B-NPU2/
    config.json
    model.q4nx
    tokenizer.json
    tokenizer_config.json
```

(A multimodal model adds files such as `vision_weight.q4nx`.) `flm list` shows the tags and the directory each maps to. The directory is mounted read-only at `/flm/models`, where `FLM_MODEL_PATH=/flm` makes `flm` look (`<FLM_MODEL_PATH>/models/<dir>`). To fetch a model, mount the directory read-write once:

```sh
podman run --rm --security-opt label=disable -v ~/.config/flm/models:/flm/models \
  localhost/flm:1.0.15-1.fc45-hrx0.3.0-8.fc45 pull llama3.2:1b
```

`NPU_MODELS` (default `~/.config/flm/models`, where `flm` keeps models on the host) names the host directory for `make run` and `make bench/npu`.

## 5. Running

```sh
make flm/run FLM_TAG=llama3.2:1b NPU_MODELS=/path/to/models PORT=8090
# Add FLM_RUNTIME=xrt to serve from the XRT image instead of the default hrx image.
# `make run BACKEND=npu` dispatches to the same target.
curl -s 127.0.0.1:8090/v1/chat/completions -H 'content-type: application/json' \
  -d '{"model":"llama3.2:1b","messages":[{"role":"user","content":"Hi"}],"max_tokens":32}'
```

The server speaks the OpenAI API. The non-streaming response reports `prefill_duration_ttft`, `prefill_speed_tps`, `decoding_speed_tps` and `decoding_duration` in `usage`. `flm` holds an NPU lock while it generates; run one server per NPU.

## 6. Benchmark

```sh
make bench/npu FLM_TAG=llama3.2:1b NPU_MODELS=/path/to/models          # NPU alone
make bench/npu WITH_VULKAN=1 REF=b11515 MODELS=/path/to/gguf-dir MODEL=model.gguf   # plus the iGPU
```

`scripts/bench-npu.sh` starts `flm serve` in a named container, sends a warm-up request, then `BENCH_RUNS` (3) requests of `BENCH_TOKENS` (128) tokens, and prints each run's time to first token and decode tok/s from the server's own timings. With `WITH_VULKAN=1` it then runs `llama-bench` from the Vulkan bench image on the iGPU alone, and again while it sends NPU requests, and prints how much each lost. A Vulkan run that landed on lavapipe or no GPU fails. Results go to `bench-results/npu/<stamp>/` (git-ignored). Use the same models and a settled power profile when comparing runs; see [Backend A/B Benchmarking](backend-ab-benchmark.md) for the host conditions to record.

## 7. Troubleshooting

| Symptom | Cause |
|---|---|
| `make run` prints `NPU device ... not found` | no XDNA2 NPU, `amdxdna` not loaded, or firmware missing; check `dmesg` for `amdxdna` |
| `Memlock limit is too low` | the run lacks `--ulimit memlock=-1:-1` |
| `flm validate is not ready` | the preflight in `make run`/`make bench/npu` failed; the JSON names the cause (`memlock_ok`, `kernel_ok`, `all_fw_ok`, `amd_device_found`) |
| `Permission denied` on the model files | SELinux label; add `--security-opt label=disable` |
| `[hrx] device init FAILED` | the container has no `/dev/accel/accel0`, or the user cannot open it |
| `Failed to open file: /flm/models/<dir>` | the tag's directory is missing; `pull` it or check the layout in section 4 |
| the build fails at the key step | the Copr key changed; verify the new fingerprint independently, then update `COPR_KEY_FPR` |
| the build fails with `404` on an RPM | that build left the Copr repository; pick a newer `FLM_VERSION`, `HRX_VERSION`, or `XRT_VERSION` |

## 8. Related Pages

- [ADR 0007: FastFlowLM Image for the XDNA2 NPU](../adr/0007-fastflowlm-npu-image.md)
- [Backend Build Graph: ROCm, Vulkan and the NPU](../architecture/backends.md)
- [Version Matrix & Container Tag Specification](../reference/matrix-and-tags.md)
