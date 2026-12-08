#!/usr/bin/env bash
# A/B llama-bench run of the ROCm and Vulkan llama.cpp bench images against one
# model. Called by `make bench/ab`, which builds missing images and passes every
# input through the environment. Records the host conditions that move results
# (GPU clock policy, IOMMU, TuneD and power profile) before the runs, and fails
# a backend whose run did not land on a GPU. Results go to AB_DIR/<stamp>-<ref>/.
set -euo pipefail

: "${PODMAN:=podman}"
: "${MODELS:?}" "${MODEL:?}" "${REF_TAG:?}" "${AB_DIR:?}"
: "${ROCM_IMG:?}" "${VULKAN_IMG:?}"
: "${ROCM_FLAGS:?}" "${VULKAN_FLAGS:?}"
: "${DEVICE:=0}" "${VK_DEVICE:=$DEVICE}"
: "${ROCM_UBATCH:=256,512,1024}" "${VULKAN_UBATCH:=256,512,1024}"
: "${AB_BENCH_ARGS:=-p 512 -n 128 -d 0,4096,16384 -r 3}"
: "${AB_COOLDOWN:=10}"
: "${MESA_CACHE:=}"
: "${AB_BACKENDS:=rocm vulkan}"

[ -f "${MODELS}/${MODEL}" ] || { echo "model not found: ${MODELS}/${MODEL}" >&2; exit 2; }

out="${AB_DIR}/$(date -u +%Y%m%dT%H%M%SZ)-${REF_TAG}"
mkdir -p "$out"

read_first() { local f; for f in "$@"; do [ -r "$f" ] && { tr -d '\0' <"$f"; return; }; done; echo unknown; }
active_line() { [ -r "$1" ] && grep -m1 '\*' "$1" | tr -s ' ' || echo unknown; }

record_host() {
  echo "date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "kernel: $(uname -r)"
  echo "cpu: $(grep -m1 '^model name' /proc/cpuinfo 2>/dev/null | cut -d: -f2- | sed 's/^ //' || echo unknown)"
  echo "cpu governor: $(read_first /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor)"
  echo "platform profile: $(read_first /sys/firmware/acpi/platform_profile)"
  if command -v tuned-adm >/dev/null 2>&1; then
    echo "tuned: $(tuned-adm active 2>/dev/null | sed 's/^Current active profile: //' || echo unknown)"
  else
    echo "tuned: $(read_first /etc/tuned/active_profile)"
  fi
  if command -v powerprofilesctl >/dev/null 2>&1; then
    echo "power profile: $(powerprofilesctl get 2>/dev/null || echo unknown)"
  fi
  echo "iommu cmdline: $(tr ' ' '\n' </proc/cmdline | grep -iE 'iommu' | tr '\n' ' ' || true)"
  echo "iommu units: $(find /sys/class/iommu -mindepth 1 -maxdepth 1 2>/dev/null | wc -l)"
  local dev
  for dev in /sys/class/drm/card*/device; do
    [ "$(read_first "$dev/vendor")" = 0x1002 ] || continue
    echo "gpu $(basename "$(dirname "$dev")") ($(read_first "$dev/device")):"
    echo "  dpm level: $(read_first "$dev/power_dpm_force_performance_level")"
    echo "  sclk: $(active_line "$dev/pp_dpm_sclk")"
    echo "  mclk: $(active_line "$dev/pp_dpm_mclk")"
    echo "  power profile: $(active_line "$dev/pp_power_profile_mode")"
    echo "  busy before run: $(read_first "$dev/gpu_busy_percent")%"
  done
}

record_host | tee "$out/host.txt"

run_backend() {
  local backend=$1 img flags ub select want
  case "$backend" in
    rocm)   img=$ROCM_IMG;   flags=$ROCM_FLAGS;   ub=$ROCM_UBATCH;   select="HIP_VISIBLE_DEVICES=$DEVICE";      want=ROCm ;;
    vulkan) img=$VULKAN_IMG; flags=$VULKAN_FLAGS; ub=$VULKAN_UBATCH; select="GGML_VK_VISIBLE_DEVICES=$VK_DEVICE"; want=Vulkan ;;
    *) echo "unknown backend: $backend" >&2; return 2 ;;
  esac
  local extra=()
  if [ "$backend" = vulkan ] && [ -n "$MESA_CACHE" ]; then
    mkdir -p "$MESA_CACHE"
    extra=(-e MESA_SHADER_CACHE_DIR=/var/cache/mesa -v "${MESA_CACHE}:/var/cache/mesa")
  fi
  {
    echo "== $backend: $img"
    "$PODMAN" image inspect --format \
      'labels: version={{index .Labels "org.opencontainers.image.version"}} revision={{index .Labels "org.opencontainers.image.revision"}} mesa={{index .Labels "mesa.version"}}' \
      "$img" 2>/dev/null || true
    echo "llama.cpp commit: $("$PODMAN" run --rm --entrypoint cat "$img" /etc/llamacpp-build-sha 2>/dev/null || echo unknown)"
    echo "ubatch: $ub"
    echo "args: $AB_BENCH_ARGS"
  } | tee -a "$out/host.txt"

  # Word splitting of flags and bench args is intended; the extra array may be
  # empty, which set -u rejects on older bash without the guard.
  local rc=0
  # shellcheck disable=SC2086
  "$PODMAN" run --rm $flags -e "$select" ${extra[@]+"${extra[@]}"} \
    -v "${MODELS}:/models:ro" \
    --entrypoint /usr/local/bin/llama-bench \
    "$img" \
    -m "/models/${MODEL}" -ngl 99 -fa 1 -ub "$ub" $AB_BENCH_ARGS \
    -o json -oe md \
    >"$out/$backend.json" 2> >(tee "$out/$backend.log" >&2) || rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "FAIL $backend: podman run failed (exit $rc); see $out/$backend.log" >&2
    return 1
  fi

  local gpu backends
  gpu=$(grep -m1 -o '"gpu_info": *"[^"]*"' "$out/$backend.json" | sed 's/^"gpu_info": *"//; s/"$//' || true)
  backends=$(grep -m1 -o '"backends": *"[^"]*"' "$out/$backend.json" | sed 's/^"backends": *"//; s/"$//' || true)
  if [ -z "$gpu" ] || printf '%s' "$gpu" | grep -qiE 'llvmpipe|lavapipe'; then
    echo "FAIL $backend: no GPU in the run (gpu_info='$gpu'); llama.cpp fell back to the CPU" >&2
    return 1
  fi
  if [ -n "$backends" ] && ! printf '%s' "$backends" | grep -q "$want"; then
    echo "FAIL $backend: expected the $want backend, got '$backends'" >&2
    return 1
  fi
  echo "ok   $backend on: $gpu" | tee -a "$out/host.txt"
}

rc=0
first=1
for b in $AB_BACKENDS; do
  [ "$first" = 1 ] || sleep "$AB_COOLDOWN"
  first=0
  run_backend "$b" || rc=1
done
echo "results: $out"
exit "$rc"
