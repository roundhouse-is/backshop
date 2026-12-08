#!/usr/bin/env bash
# portable-tarball.sh: extract a self-contained ROCm + llama.cpp bundle from
# an image built by `make llamacpp` (binaries in /usr/local/bin, ROCm under
# $ROCM_PATH/lib).
#
# Nothing is installed on the host: extraction is `podman create` +
# `podman cp` (no `run`, no GPU), and RPATH patching and portability
# verification both happen inside throwaway containers.
#
# Invoked by the Makefile's `portable-tarball` target, which sets the env
# vars below; can also be run directly for debugging.
set -euo pipefail

PODMAN=${PODMAN:-podman}
SRC_IMG=${PORTABLE_SRC_IMG:?PORTABLE_SRC_IMG is required}
read -ra BINARIES <<<"${PORTABLE_BINARIES:-llama-server llama-cli llama-perplexity}"
DIST_DIR=${DIST_DIR:-dist}
FEDORA_VERSION=${FEDORA_VERSION:-44}
ARCH_TAG=${ARCH_TAG:-gfx1201}
# An image with its own ROCm on the default library path (the Makefile passes
# the matching rocm-runtime base) — pass 2's leak trap. Optional: if it is not
# built locally, pass 2 is skipped with a warning (pass 1 still runs).
LEAK_CHECK_IMG=${LEAK_CHECK_IMG:-}

PATCH_IMG="registry.fedoraproject.org/fedora-minimal:${FEDORA_VERSION}"

"$PODMAN" image exists "$SRC_IMG" || {
  echo "portable-tarball: image '$SRC_IMG' not found — build it first (e.g. make llamacpp REF=... GPU_TARGETS=...)" >&2
  exit 2
}

mkdir -p "$DIST_DIR"
stage=$(mktemp -d)
cid=""
cleanup() {
  [ -n "$cid" ] && "$PODMAN" rm -f "$cid" >/dev/null 2>&1 || true
  rm -rf "$stage"
}
trap cleanup EXIT

echo ">> extracting from $SRC_IMG (podman create + podman cp, no run, no GPU) ..."
cid=$("$PODMAN" create "$SRC_IMG")

rocm_path=$("$PODMAN" inspect "$SRC_IMG" --format '{{range .Config.Env}}{{println .}}{{end}}' | sed -n 's/^ROCM_PATH=//p' | head -1)
rocm_path=${rocm_path:-/opt/rocm}

got_any=0
for b in "${BINARIES[@]}"; do
  if "$PODMAN" cp "$cid:/usr/local/bin/$b" "$stage/$b" 2>/dev/null; then
    echo "   + $b"
    got_any=1
  else
    echo "   - $b (not present in image, skipped)"
  fi
done
[ "$got_any" = 1 ] || {
  echo "portable-tarball: none of [${BINARIES[*]}] found at /usr/local/bin in $SRC_IMG" >&2
  exit 2
}

# Provenance: the exact upstream commit this binary was built from (baked by
# engines/llamacpp/Containerfile.rocm as /etc/llamacpp-build-sha).
"$PODMAN" cp "$cid:/etc/llamacpp-build-sha" "$stage/llamacpp-build-sha" 2>/dev/null || echo unknown >"$stage/llamacpp-build-sha"

echo ">> copying $rocm_path/lib (full TheRock ROCm runtime closure: hip/rocblas/hipblas/hsa/comgr/rocsolver/rocroller + rocRoller's LLVM/clang-cpp + TheRock's rocm_sysdeps shims) ..."
"$PODMAN" cp "$cid:$rocm_path/lib" "$stage/lib"

# On SDKs that use kpack, librocblas loads its device code from ../.kpack.
"$PODMAN" cp "$cid:$rocm_path/.kpack" "$stage/.kpack" 2>/dev/null || true

"$PODMAN" rm -f "$cid" >/dev/null
cid=""

rocmver=$("$PODMAN" inspect "$SRC_IMG" --format '{{ index .Config.Labels "org.opencontainers.image.version" }}' 2>/dev/null || true)
rocmver=${rocmver:-unknown}
sha=$(head -c12 "$stage/llamacpp-build-sha" 2>/dev/null || echo unknown)

# --- RPATH patch, written as a script file (not an inline `bash -c` string)
# so $ORIGIN survives quoting untouched: patchelf must receive the literal
# string "$ORIGIN", not a shell-expanded empty value. --force-rpath writes the
# legacy DT_RPATH tag (searched by the loader BEFORE LD_LIBRARY_PATH) rather
# than DT_RUNPATH, so an inherited LD_LIBRARY_PATH cannot redirect the bundle
# to host ROCm.
cat >"$stage/.patch.sh" <<'EOS'
set -euo pipefail
microdnf install -y --setopt=install_weak_deps=False --nodocs patchelf >/dev/null
cd /work
for f in "$@"; do
  [ -f "$f" ] || continue
  patchelf --force-rpath --set-rpath '$ORIGIN/lib:$ORIGIN/lib/llvm/lib:$ORIGIN/lib/rocm_sysdeps/lib' "$f"
done
for f in lib/*.so*; do
  [ -f "$f" ] || continue
  patchelf --force-rpath --set-rpath '$ORIGIN:$ORIGIN/llvm/lib:$ORIGIN/rocm_sysdeps/lib' "$f"
done
for f in lib/llvm/lib/*.so*; do
  [ -f "$f" ] || continue
  patchelf --force-rpath --set-rpath '$ORIGIN:$ORIGIN/..:$ORIGIN/../../rocm_sysdeps/lib' "$f"
done
for f in lib/rocm_sysdeps/lib/*.so*; do
  [ -f "$f" ] || continue
  patchelf --force-rpath --set-rpath '$ORIGIN:$ORIGIN/..:$ORIGIN/../../llvm/lib' "$f"
done
echo "RUNPATH patch complete"
EOS

echo ">> RUNPATH-patching (throwaway $PATCH_IMG, patchelf --force-rpath) ..."
"$PODMAN" run --rm -v "$stage":/work:Z "$PATCH_IMG" bash /work/.patch.sh "${BINARIES[@]}"

# --- portability verification ------------------------------------------------
# Every dependency must resolve, and every library the bundle carries must
# resolve from the bundle itself (/work), never from the host's library path.
# libgomp is a generic OpenMP runtime, not part of the ROCm closure; it is
# assumed present on the host and installed here only to reflect that.
cat >"$stage/.verify.sh" <<'EOS'
set -u
microdnf install -y --setopt=install_weak_deps=False --nodocs libgomp >/dev/null 2>&1 || true
cd /work
fail=0
for f in "$@"; do
  [ -f "$f" ] || continue
  out=$(env -i ldd "$f" 2>&1 || true)
  echo "-- $f --"
  echo "$out"
  if echo "$out" | grep -q "not found"; then
    echo "FAIL: $f has an unresolved dependency; bundle is not self-contained"
    fail=1
  fi
  leaks=$(echo "$out" | awk '$2 == "=>" {print $1, $3}' | while read -r name path; do
    for d in lib lib/llvm/lib lib/rocm_sysdeps/lib; do
      if [ -e "$d/$name" ]; then
        case "$path" in /work/*) ;; *) echo "  $name => $path" ;; esac
        break
      fi
    done
  done)
  if [ -n "$leaks" ]; then
    echo "FAIL: $f resolved bundled libraries from outside the bundle:"
    echo "$leaks"
    fail=1
  fi
done
exit "$fail"
EOS

echo ">> pass 1/2: closure completeness (throwaway $PATCH_IMG — no ROCm installed there, so every dep must resolve from the bundle itself) ..."
if ! "$PODMAN" run --rm -v "$stage":/work:Z "$PATCH_IMG" bash /work/.verify.sh "${BINARIES[@]}"; then
  echo "portable-tarball: FAILED — pass 1 (closure completeness). See ldd output above." >&2
  exit 1
fi

pass2_ran=0
if [ -z "$LEAK_CHECK_IMG" ] || ! "$PODMAN" image exists "$LEAK_CHECK_IMG" 2>/dev/null; then
  echo ">> pass 2/2 SKIPPED: no local image with real host-shaped ROCm libs to test against (set LEAK_CHECK_IMG, e.g. after 'make bases')."
else
  echo ">> pass 2/2: host-ROCm-leak check (throwaway $LEAK_CHECK_IMG, which has its own ROCm on the library path; RPATH must win over it) ..."
  if ! "$PODMAN" run --rm -v "$stage":/work:Z "$LEAK_CHECK_IMG" bash /work/.verify.sh "${BINARIES[@]}"; then
    echo "portable-tarball: FAILED — pass 2 (host-ROCm leak). See ldd output above." >&2
    exit 1
  fi
  pass2_ran=1
fi

rm -f "$stage/.patch.sh" "$stage/.verify.sh"

out_base="llamacpp-rocm-therock-${rocmver}-${sha}-${ARCH_TAG}-portable"
tar_name="${out_base}.tar.gz"
echo ">> packing $DIST_DIR/$tar_name ..."
tar -C "$stage" -czf "$DIST_DIR/$tar_name" .
( cd "$DIST_DIR" && sha256sum "$tar_name" >"$tar_name.sha256" )

passes="pass 1"
[ "$pass2_ran" = 1 ] && passes="passes 1+2"
echo ""
echo "portability VERIFIED — zero host-ROCm references ($passes above)"
echo "built: $DIST_DIR/$tar_name"
echo "       $DIST_DIR/$tar_name.sha256"
du -h "$DIST_DIR/$tar_name"
