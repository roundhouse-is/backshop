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
index_dir() {
  local dir="$1" f b rel
  [ -d "$dir" ] || return 0
  while IFS= read -r f; do
    b="$(basename "$f")"
    [ -n "${DIROF[$b]:-}" ] && continue
    rel="${f#"$SDKLIB"/}"
    DIROF["$b"]="$(dirname "$rel")"
  done < <(find "$dir" -maxdepth 1 -name '*.so*')
}
# Index canonical runtime directories before nested subdirs (e.g. rdc/grpc,
# llvm/lib/x86_64-unknown-linux-gnu) so canonical paths always win.
for sub in "." "rocm_sysdeps/lib" "llvm/lib" "host-math/lib"; do
  index_dir "${SDKLIB}/${sub}"
done
while IFS= read -r f; do
  b="$(basename "$f")"
  [ -n "${DIROF[$b]:-}" ] && continue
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
  # Keep system GNU OpenMP (libgomp.so*) rather than TheRock LLVM's libgomp -> libomp shim.
  case "$n" in libgomp.so*) continue ;; esac
  [ -n "${SEEN["$n"]:-}" ] && continue
  SEEN["$n"]=1
  d="${DIROF[$n]:-}"
  [ -z "$d" ] && continue
  stem="${n%%.so*}"
  mkdir -p "${OUT_LIB}/${d}"
  real="$(readlink -f "${SDKLIB}/${d}/${n}" 2>/dev/null || true)"
  dir_real="$(readlink -f "${SDKLIB}/${d}" 2>/dev/null || true)"
  if [ -n "$real" ] && [ "$(dirname "$real")" = "$dir_real" ]; then
    cp -an "${SDKLIB}/${d}/${stem}".so* "${OUT_LIB}/${d}/" 2>/dev/null || true
  else
    cp -Ln "${SDKLIB}/${d}/${n}" "${OUT_LIB}/${d}/${n}" 2>/dev/null || true
  fi
  [ -n "$real" ] && while IFS= read -r m; do queue+=("$m"); done < <(enqueue_needed "$real")
done

broken="$(find "$OUT_LIB" -xtype l)"
if [ -n "$broken" ]; then
  echo "FATAL: broken symlinks in $OUT_LIB:" >&2
  printf '%s\n' "$broken" >&2
  exit 1
fi

echo "== extra SDK .so backfilled for torch/vLLM (not in slim base) =="
find "$OUT_LIB" -name '*.so*' -type f -printf '%s\t%p\n' | sort -rn \
  | awk '{printf "%7.1f MB  %s\n",$1/1048576,$2}' | head -40
echo "== total extra .so =="
du -sh "$OUT_LIB"
