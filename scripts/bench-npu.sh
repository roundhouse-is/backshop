#!/usr/bin/env bash
# Short decode and time-to-first-token run of the FastFlowLM image on the XDNA2
# NPU. Called by `make bench/npu`, which passes every input through the
# environment. Starts `flm serve` in a named container, sends BENCH_RUNS
# non-streaming chat requests after a warm-up one and reads the timings flm
# reports in each response (prefill_duration_ttft, decoding_speed_tps).
#
# With BENCH_VULKAN_IMG set, it also runs llama-bench from the Vulkan llama.cpp
# bench image on the iGPU, first alone and then while the NPU decodes, to
# measure how much each slows the other. The NPU and the iGPU share the same
# memory bandwidth; the figures are what a mixed workload loses.
# Results go to BENCH_DIR/<stamp>/.
set -euo pipefail

: "${PODMAN:=podman}"
: "${FLM_IMG:?}" "${FLM_TAG:?}" "${NPU_MODELS:?}" "${NPU_FLAGS:?}" "${BENCH_DIR:?}"
: "${PORT:=8090}" "${BENCH_RUNS:=3}" "${BENCH_TOKENS:=128}" "${BENCH_START_TIMEOUT:=120}"
: "${BENCH_VULKAN_IMG:=}" "${VULKAN_FLAGS:=}" "${MODELS:=}" "${MODEL:=}" "${VK_DEVICE:=0}"
: "${BENCH_VULKAN_ARGS:=-p 0 -n 128 -r 5}"
: "${BENCH_PROMPT:=Write a long, detailed story about a lighthouse keeper and the ships that pass at night.}"

name="flm-bench-${PORT}"
vname="llamacpp-bench-${PORT}"

[ -d "$NPU_MODELS" ] || { echo "NPU_MODELS=${NPU_MODELS} is not a directory" >&2; exit 2; }
if [ -n "$BENCH_VULKAN_IMG" ]; then
  [ -n "$MODEL" ] && [ -f "${MODELS}/${MODEL}" ] || { echo "the Vulkan run needs a model: ${MODELS}/${MODEL} not found" >&2; exit 2; }
fi

out="${BENCH_DIR}/$(date -u +%Y%m%dT%H%M%SZ)"
mkdir -p "$out"

cleanup() {
  "$PODMAN" rm -f "$name" "$vname" >/dev/null 2>&1 || true
}
trap cleanup EXIT

echo "image: $FLM_IMG"
echo "model: $FLM_TAG"
echo "kernel: $(uname -r)"
echo "results: $out"

# Fail fast before serving: flm validate reports a low memlock limit (the common
# one), a missing kernel module, missing firmware or a missing device.
# shellcheck disable=SC2086
if ! "$PODMAN" run --rm $NPU_FLAGS "$FLM_IMG" validate --json \
      >"$out/validate.json" 2>"$out/validate.log"; then
  cat "$out/validate.json" "$out/validate.log" >&2
  echo "FAIL: flm validate reports the NPU stack is not ready (memlock_ok, kernel_ok, all_fw_ok, amd_device_found)" >&2
  exit 1
fi

# NPU_FLAGS is a space-separated list of podman options.
# shellcheck disable=SC2086
"$PODMAN" run --rm -d --name "$name" $NPU_FLAGS \
  -v "${NPU_MODELS}:/flm/models:ro" --network host \
  "$FLM_IMG" serve "$FLM_TAG" --host 127.0.0.1 --port "$PORT" >/dev/null

ready=0
for _ in $(seq 1 "$BENCH_START_TIMEOUT"); do
  if ! "$PODMAN" container exists "$name"; then break; fi
  if curl -fsS "http://127.0.0.1:${PORT}/v1/models" >/dev/null 2>&1; then ready=1; break; fi
  sleep 1
done
if [ "$ready" -ne 1 ]; then
  echo "FAIL: flm did not come up on 127.0.0.1:${PORT}" >&2
  "$PODMAN" logs "$name" 2>&1 | tail -20 >&2 || true
  exit 1
fi

body=$(printf '{"model":"%s","messages":[{"role":"user","content":"%s"}],"max_tokens":%s,"stream":false}' \
  "$FLM_TAG" "$BENCH_PROMPT" "$BENCH_TOKENS")

# npu_request: one chat request; prints "<ttft_s> <decode_tps> <tokens>".
npu_request() {
  local resp ttft tps toks
  resp=$(curl -fsS "http://127.0.0.1:${PORT}/v1/chat/completions" -H 'content-type: application/json' -d "$body") \
    || { echo "FAIL: chat request failed" >&2; return 1; }
  ttft=$(printf '%s' "$resp" | grep -o '"prefill_duration_ttft":[0-9.eE+-]*' | head -1 | cut -d: -f2)
  tps=$(printf '%s' "$resp" | grep -o '"decoding_speed_tps":[0-9.eE+-]*' | head -1 | cut -d: -f2)
  toks=$(printf '%s' "$resp" | grep -o '"completion_tokens":[0-9]*' | head -1 | cut -d: -f2)
  if [ -z "$ttft" ] || [ -z "$tps" ] || [ -z "$toks" ]; then
    echo "FAIL: no timings in the response: ${resp:0:300}" >&2
    return 1
  fi
  echo "$ttft $tps $toks"
}

# mean_of FILE COLUMN
mean_of() { awk -v c="$2" '{s += $c; n++} END {if (n) printf "%.2f", s / n; else print "n/a"}' "$1"; }

npu_phase() {
  local label=$1 file=$2 i
  : >"$file"
  for i in $(seq 1 "$BENCH_RUNS"); do
    npu_request >>"$file" || return 1
    read -r t d k < <(tail -1 "$file")
    printf '  %s run %s: ttft %.3f s, decode %.1f tok/s, %s tokens\n' "$label" "$i" "$t" "$d" "$k"
  done
  printf '%s npu: ttft %s s, decode %s tok/s (mean of %s)\n' "$label" "$(mean_of "$file" 1)" "$(mean_of "$file" 2)" "$BENCH_RUNS" | tee -a "$out/summary.txt"
}

echo "== warm-up =="
npu_request >/dev/null || exit 1

echo "== NPU alone =="
npu_phase alone "$out/npu-alone.txt"

if [ -n "$BENCH_VULKAN_IMG" ]; then
  # The llama-bench run; the flags are word-split on purpose.
  # shellcheck disable=SC2206
  vk_cmd=("$PODMAN" run --rm --name "$vname" $VULKAN_FLAGS
    -e "GGML_VK_VISIBLE_DEVICES=${VK_DEVICE}" -v "${MODELS}:/models:ro"
    --entrypoint /usr/local/bin/llama-bench "$BENCH_VULKAN_IMG"
    -m "/models/${MODEL}" -ngl 99 -fa 1 $BENCH_VULKAN_ARGS -o json)
  # vulkan_tg FILE: mean llama-bench token-generation tok/s; fails on a CPU run.
  vulkan_tg() {
    python3 -I -c '
import json, sys
rows = json.load(open(sys.argv[1]))
tg = [r for r in rows if r.get("n_gen", 0) > 0 and r.get("n_prompt", 0) == 0]
if not tg:
    sys.exit("no token-generation row in " + sys.argv[1])
gpu = tg[0].get("gpu_info", "")
if not gpu or "llvmpipe" in gpu.lower() or "lavapipe" in gpu.lower():
    sys.exit("llama-bench ran without a GPU (gpu_info=%r)" % gpu)
print("%.2f" % (sum(r["avg_ts"] for r in tg) / len(tg)))
' "$1"
  }

  echo "== iGPU alone (Vulkan llama-bench) =="
  "${vk_cmd[@]}" >"$out/vulkan-alone.json" 2>"$out/vulkan-alone.log" \
    || { echo "FAIL: Vulkan llama-bench failed; see $out/vulkan-alone.log" >&2; exit 1; }
  vk_alone=$(vulkan_tg "$out/vulkan-alone.json")
  echo "alone vulkan: decode ${vk_alone} tok/s" | tee -a "$out/summary.txt"

  echo "== NPU and iGPU together =="
  "${vk_cmd[@]}" >"$out/vulkan-together.json" 2>"$out/vulkan-together.log" &
  vk_pid=$!
  : >"$out/npu-together.txt"
  while kill -0 "$vk_pid" 2>/dev/null; do
    npu_request >>"$out/npu-together.txt" || break
  done
  wait "$vk_pid" || { echo "FAIL: Vulkan llama-bench failed; see $out/vulkan-together.log" >&2; exit 1; }
  runs=$(wc -l <"$out/npu-together.txt")
  [ "$runs" -gt 0 ] || { echo "FAIL: no NPU request completed while the iGPU ran" >&2; exit 1; }
  printf 'together npu: ttft %s s, decode %s tok/s (mean of %s)\n' \
    "$(mean_of "$out/npu-together.txt" 1)" "$(mean_of "$out/npu-together.txt" 2)" "$runs" | tee -a "$out/summary.txt"
  vk_together=$(vulkan_tg "$out/vulkan-together.json")
  echo "together vulkan: decode ${vk_together} tok/s" | tee -a "$out/summary.txt"

  npu_alone=$(mean_of "$out/npu-alone.txt" 2)
  npu_together=$(mean_of "$out/npu-together.txt" 2)
  awk -v a="$npu_alone" -v b="$npu_together" -v c="$vk_alone" -v d="$vk_together" 'BEGIN {
    printf "interference: NPU decode %+.1f%%, iGPU decode %+.1f%%\n", (b - a) / a * 100, (d - c) / c * 100 }' \
    | tee -a "$out/summary.txt"
fi

echo "results: $out"
