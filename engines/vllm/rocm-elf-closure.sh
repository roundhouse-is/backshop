#!/usr/bin/env bash
# Resolve the recursive ELF-NEEDED ROCm SDK closure for a Python venv into an
# output lib directory (AGENTS.md §3.6 item 2).
set -euo pipefail

VENV="${1:?usage: rocm-elf-closure.sh <venv> <rocm_path> <out_lib_dir>}"
ROCM_PATH="${2:?usage: rocm-elf-closure.sh <venv> <rocm_path> <out_lib_dir>}"
OUT_LIB="${3:?usage: rocm-elf-closure.sh <venv> <rocm_path> <out_lib_dir>}"

mkdir -p "$OUT_LIB"
SDKLIB="${ROCM_PATH}/lib"
declare -A DIROF
while IFS= read -r f; do
  b="$(basename "$f")"
  rel="${f#"$SDKLIB"/}"
  DIROF["$b"]="$(dirname "$rel")"
done < <(find "$SDKLIB" -name '*.so*')

declare -A SEEN
queue=()
enqueue_needed() { readelf -d "$1" 2>/dev/null | awk -F'[][]' '/NEEDED/{print $2}'; }

while IFS= read -r so; do
  while IFS= read -r n; do queue+=("$n"); done < <(enqueue_needed "$so")
done < <(find "$VENV" -name '*.so*' -type f)

while [ ${#queue[@]} -gt 0 ]; do
  n="${queue[0]}"
  queue=("${queue[@]:1}")
  [ -n "${SEEN["$n"]:-}" ] && continue
  SEEN["$n"]=1
  d="${DIROF[$n]:-}"
  [ -z "$d" ] && continue
  stem="${n%%.so*}"
  mkdir -p "${OUT_LIB}/${d}"
  cp -an "${SDKLIB}/${d}/${stem}".so* "${OUT_LIB}/${d}/" 2>/dev/null || true
  real="$(readlink -f "${SDKLIB}/${d}/${n}" 2>/dev/null || true)"
  [ -n "$real" ] && while IFS= read -r m; do queue+=("$m"); done < <(enqueue_needed "$real")
done

echo "== extra SDK .so backfilled for torch/vLLM (not in slim base) =="
find "$OUT_LIB" -name '*.so*' -type f -printf '%s\t%p\n' | sort -rn \
  | awk '{printf "%7.1f MB  %s\n",$1/1048576,$2}' | head -40
echo "== total extra .so =="
du -sh "$OUT_LIB"
