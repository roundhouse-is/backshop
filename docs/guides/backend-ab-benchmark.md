---
type: Guide
title: Backend A/B Benchmarking
description: How to compare the ROCm and Vulkan llama.cpp backends fairly with make bench/ab, which host conditions to record first (GPU clocks, IOMMU, TuneD), and how to read the result.
status: stable
tags: [guide, benchmark, llama-bench, rocm, vulkan, gfx1151]
---

# Backend A/B Benchmarking

`make bench/ab` compares the two llama.cpp backends on one host: the ROCm and the Vulkan bench images at the same `REF`, against the same model, with the same `llama-bench` arguments. It is the tool behind the backend measurements in [ADR 0006](../adr/0006-vulkan-backend-and-amd-enablement-scope.md).

## 1. Running It

```sh
# ROCm bases for the GPU you test, once:
make rocm/fetch bases GPU_TARGETS=gfx1151

make bench/ab REF=b11515 GPU_TARGETS=gfx1151 \
     MODELS=/path/to/models MODEL=qwen3-4b/Qwen3-4B-Q4_K_M.gguf
```

What it does:

1. Uses the bench image of each backend at `REF` (`AB_ROCM_IMG`, `AB_VULKAN_IMG`), and builds whichever is missing with `make llamacpp/bench BACKEND=<b>`. Point either variable at another image to compare something else.
2. Records the host conditions (section 3) to `host.txt`, with each image's labels and llama.cpp commit.
3. Runs `llama-bench` in the ROCm image, waits `AB_COOLDOWN` seconds (default 10), then runs it in the Vulkan image. Each run is `-ngl 99 -fa 1 -ub <sweep> $(AB_BENCH_ARGS)`; the default arguments are `-p 512 -n 128 -d 0,4096,16384 -r 3`.
4. Fails a backend whose result shows no GPU, or Mesa's CPU driver (lavapipe), or the wrong backend: a silent CPU fallback must not pass for a slow GPU.

Results go to `bench-results/<UTC stamp>-<ref>/` (git-ignored): `host.txt`, `<backend>.json` (llama-bench JSON) and `<backend>.log` (the Markdown table and the backend's start-up log).

| Variable | Default | Purpose |
|---|---|---|
| `REF` | `master` | llama.cpp ref for both images |
| `MODELS`, `MODEL` | `/models`, required | Host model directory (mounted read-only) and the model path under it |
| `DEVICE` | `0` | `HIP_VISIBLE_DEVICES` for the ROCm run |
| `VK_DEVICE` | `DEVICE` | `GGML_VK_VISIBLE_DEVICES` for the Vulkan run; the Vulkan device order can differ from HIP's |
| `AB_UBATCH` | `256,512,1024` | Micro-batch sweep for both backends |
| `ROCM_UBATCH`, `VULKAN_UBATCH` | `AB_UBATCH` | Per-backend sweep |
| `AB_BENCH_ARGS` | `-p 512 -n 128 -d 0,4096,16384 -r 3` | The rest of the `llama-bench` arguments, identical for both |
| `AB_COOLDOWN` | `10` | Seconds between the two runs |
| `AB_DIR` | `bench-results` | Output root |

Device passthrough is rootless podman's: the ROCm run gets `/dev/kfd` and `/dev/dri`, the Vulkan run only `/dev/dri` with `--group-add keep-groups`, which needs the crun runtime (podman's default on Fedora). No `sudo` is involved and nothing on the host is changed.

## 2. Tune Each Backend Separately

The two backends do not peak at the same micro-batch. On a Strix Halo (gfx1151) laptop with Qwen3-4B Q4_K_M, Vulkan was fastest at ubatch 256 and ROCm at 1024. Comparing both at one ubatch measures the ubatch, not the backend, so the default sweeps 256, 512 and 1024 on both, and you compare each backend's best row at each depth.

Measured there at b11515 (each backend at its best ubatch):

| Measure | Vulkan (RADV) | ROCm (HIP) |
|---|---|---|
| Decode (tok/s) | 76 | 56 |
| Prefill at depth 0 (tok/s) | about 1700 | about 1700 |
| Prefill at 16k depth (tok/s) | 575 (ubatch 256) | 684 (ubatch 1024) |

## 3. Record the Host First

Three host settings can move the result on their own, and none is visible in a `llama-bench` table. `make bench/ab` records them, read-only, before the runs. Two results are comparable only when these match; set them as you need before running, because the target never changes them.

- **GPU clocks.** `power_dpm_force_performance_level` (`auto`, `high`, `profile_peak`, `manual`) and the active `pp_dpm_sclk` and `pp_dpm_mclk` levels decide how far the GPU clocks up. On a laptop the platform profile and power source cap the same clocks, and a hot chip throttles, so run on AC power and let the machine cool between sessions. `RADV_PROFILE_PSTATE` only applies while Mesa profiles, so it does not pin clocks for a benchmark.
- **IOMMU.** Whether the IOMMU is off, in passthrough (`iommu=pt`) or translating changes the cost of mapping memory for the GPU, which matters most on APUs where the model lives in system memory. The record lists the IOMMU kernel arguments and the number of IOMMU units.
- **TuneD and power profiles.** The TuneD profile (`throughput-performance`, `balanced`, `powersave`), the power-profiles-daemon profile, the CPU governor and the ACPI platform profile change CPU and memory behaviour, and on an APU the GPU shares that memory and power budget.

The record also has the kernel, the CPU and each AMD GPU's busy percentage before the run: a GPU that is not idle invalidates the comparison.

## 4. Reading the Result

- Compare decode (`tg`) and prefill (`pp`) per depth, each backend at its best ubatch.
- Check `host.txt`: the same llama.cpp commit in both images, the Mesa version of the Vulkan image, the ROCm version of the ROCm image, and the host conditions.
- A run that fails the GPU check is not a slow result; it is a broken one. The usual causes are a missing render node or group in the container, or a Mesa version that does not match the host's kernel driver or virtualization layer.

## 5. Related Pages

- [Runtime Performance Tuning Guide](runtime-tuning.md)
- [Backend Build Graph: ROCm, Vulkan and the NPU](../architecture/backends.md)
- [Runtime & Build Environment Variables Inventory](../reference/environment-variables.md)
