#!/usr/bin/env bash
# Dry-run matrix for the Makefile: resolves variables and runs build targets
# against a podman stub that only records its arguments. No network, no GPU,
# no images. Run from the repo root (pre-commit `make-matrix` hook).
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1
tmp=$(mktemp -d)
# The Makefile includes a gitignored local.mk when present. Move a developer's
# copy aside for the local.mk checks and put it back on exit.
local_mk_backup="$tmp/local.mk.orig"
had_local_mk=0
if [ -f local.mk ]; then mv local.mk "$local_mk_backup"; had_local_mk=1; fi
# A fake SDK tarball lets the base targets run against the podman stub; never
# touch a real one.
created_tarball=
cleanup() {
  rm -f local.mk
  if [ "$had_local_mk" = 1 ]; then mv "$local_mk_backup" local.mk; fi
  if [ -n "$created_tarball" ]; then rm -f "$created_tarball"; fi
  rm -rf "$tmp"
  return 0
}
trap cleanup EXIT INT TERM

# Variables a caller may have exported would change every resolved default.
unset ROCM_VERSION GPU_TARGETS FAMILY ENABLE_CDNA LUCEBOX_GPU_TARGETS REF VARIANT BACKEND MESA_VERSION IMG MODEL MODELS DEVICE \
  ALLOW_UNRESOLVED MESA_CACHE VK_DEVICE ROCM_UBATCH VULKAN_UBATCH \
  AB_ROCM_IMG AB_VULKAN_IMG AB_UBATCH AB_BENCH_ARGS AB_COOLDOWN AB_DIR \
  FLM_VERSION HRX_VERSION XRT_VERSION FLM_RUNTIME FLM_IMG FLM_TAG NPU_MODELS NPU_DEVICE WITH_VULKAN BENCH_RUNS BENCH_TOKENS BENCH_NPU_DIR PORT \
  LOOM_VERSION LOOM_WHL_URL LOOM_WHL_SHA256 LOOM_VARIANT LOOM_IMG LOOM_DEVICE \
  SDCPP_REPO SDCPP_REF SD_EXTRA_CMAKE_ARGS SDCPP_IMG \
  AUDIOCPP_REPO AUDIOCPP_REF AUDIOCPP_MODEL_SET AUDIOCPP_MODELS AUDIOCPP_EXTRA_CMAKE_ARGS AUDIOCPP_IMG AUDIOCPP_FAMILY AUDIOCPP_CONFIG \
  INFINITY_VERSION INFINITY_WHL_URL INFINITY_WHL_SHA256 INFINITY_TRANSFORMERS INFINITY_BASE_IMG INFINITY_IMG \
  RECIPES_DIR RECIPE VLLM_VARIANT \
  IMAGE_REGISTRY TRITON_CACHE EXTRA_ARGS PODMAN_RUN_ARGS PODMAN_BUILD_ARGS VLLM_WHL

# podman stub: records its arguments; PODMAN_FAIL makes matching calls fail;
# PODMAN_OUT is printed on stdout (a canned llama-bench result).
cat >"$tmp/podman" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$PODMAN_LOG"
case "$*" in *"${PODMAN_FAIL:-@never@}"*) exit 1 ;; esac
[ -z "${PODMAN_OUT:-}" ] || printf '%s\n' "$PODMAN_OUT"
EOF
# git stub: keeps the CACHEBUST ref lookup offline. It prints GIT_OUT (canned
# ls-remote lines) when set; otherwise the lookup resolves to the ref itself.
cat >"$tmp/git" <<'EOF'
#!/bin/sh
[ -z "${GIT_LOG:-}" ] || printf '%s\n' "$*" >>"$GIT_LOG"
[ -z "${GIT_OUT:-}" ] || printf '%s\n' "$GIT_OUT"
exit 0
EOF
chmod +x "$tmp/podman" "$tmp/git"
export PODMAN_LOG="$tmp/podman.log"
export PATH="$tmp:$PATH"

fails=0
pass() { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); }

# expect_var NAME EXPECTED [make args...]
expect_var() {
  local name=$1 want=$2; shift 2
  local got
  got=$(make -s --no-print-directory "print-$name" "$@" 2>&1)
  if [ "$got" = "$want" ]; then pass "$name=$want ($*)"; else fail "$name: want '$want' got '$got' ($*)"; fi
}

# run_target TARGET EXPECTED_EXIT [make args...]: real run with the podman stub
run_target() {
  local target=$1 want=$2; shift 2
  : >"$PODMAN_LOG"
  make -s --no-print-directory "$target" PODMAN="$tmp/podman" "$@" >"$tmp/out" 2>&1
  local rc=$?
  if [ "$rc" = "$want" ]; then pass "make $target -> exit $rc ($*)"; else fail "make $target: want exit $want got $rc ($*)"; cat "$tmp/out"; fi
}

log_has() { if grep -q -- "$2" "$PODMAN_LOG"; then pass "$1"; else fail "$1: '$2' not in podman args"; fi; }
out_has() { if grep -q -- "$2" "$tmp/out"; then pass "$1"; else fail "$1: '$2' not in output"; fi; }

echo "== default Tier 2 pin validation =="
PIN_FEDORA_BUILD=$(make -s --no-print-directory print-FEDORA_BUILD_BASE)
PIN_FEDORA_RUNTIME=$(make -s --no-print-directory print-FEDORA_RUNTIME_BASE)
PIN_MESA=$(make -s --no-print-directory print-MESA_VERSION)
PIN_FLM=$(make -s --no-print-directory print-FLM_VERSION)
PIN_HRX=$(make -s --no-print-directory print-HRX_VERSION)
PIN_XRT=$(make -s --no-print-directory print-XRT_VERSION)
PIN_LOOM=$(make -s --no-print-directory print-LOOM_VERSION)
PIN_INFINITY=$(make -s --no-print-directory print-INFINITY_VERSION)
PIN_DIFFUSERS=$(make -s --no-print-directory print-DIFFUSERS_VERSION)
PIN_VLLM_OMNI=$(make -s --no-print-directory print-VLLM_OMNI_VERSION)
PIN_LUCEBOX=$(make -s --no-print-directory print-LUCEBOX_REF)
for pair in \
  "FEDORA_BUILD_BASE|$PIN_FEDORA_BUILD|^registry\.fedoraproject\.org/fedora:[0-9]+@sha256:[0-9a-f]{64}$" \
  "FEDORA_RUNTIME_BASE|$PIN_FEDORA_RUNTIME|^registry\.fedoraproject\.org/fedora-minimal:[0-9]+@sha256:[0-9a-f]{64}$" \
  "MESA_VERSION|$PIN_MESA|^[0-9]+(\.[0-9]+)+-[0-9]+\.fc[0-9]+$" \
  "FLM_VERSION|$PIN_FLM|^[0-9]+(\.[0-9]+)+-[0-9]+\.fc[0-9]+$" \
  "HRX_VERSION|$PIN_HRX|^[0-9]+(\.[0-9]+)+-[0-9]+\.fc[0-9]+$" \
  "XRT_VERSION|$PIN_XRT|^[0-9]+(\.[0-9]+)+-[0-9]+\.fc[0-9]+$" \
  "LOOM_VERSION|$PIN_LOOM|^[0-9]+\.[0-9]+\.[0-9]+(\.post[0-9]+)?$" \
  "INFINITY_VERSION|$PIN_INFINITY|^[0-9]+\.[0-9]+\.[0-9]+(\.post[0-9]+)?$" \
  "DIFFUSERS_VERSION|$PIN_DIFFUSERS|^[0-9]+\.[0-9]+\.[0-9]+(\.post[0-9]+)?$" \
  "VLLM_OMNI_VERSION|$PIN_VLLM_OMNI|^[0-9]+\.[0-9]+\.[0-9]+((a|b|rc)[0-9]+)?(\.post[0-9]+)?$" \
  "LUCEBOX_REF|$PIN_LUCEBOX|^[0-9a-f]{40}$"; do
  name=${pair%%|*}
  rest=${pair#*|}
  val=${rest%%|*}
  re=${rest#*|}
  if printf '%s' "$val" | grep -qxE "$re"; then
    pass "$name format valid ($val)"
  else
    fail "$name format invalid: '$val' does not match $re"
  fi
done

echo "== SDK family follows GPU_TARGETS =="
expect_var FAMILY multiarch
expect_var FAMILY gfx120X-all GPU_TARGETS='gfx1200;gfx1201'
expect_var FAMILY gfx110X-all GPU_TARGETS='gfx1100;gfx1101'
expect_var FAMILY gfx1150 GPU_TARGETS=gfx1150
expect_var FAMILY multiarch GPU_TARGETS='gfx1150;gfx1151'
expect_var FAMILY gfx120X-all GPU_TARGETS=gfx1201 FAMILY=gfx120X-all
expect_var ROCM_URL https://stable.repo.amd.com/rocm/core/tarball/therock-dist-linux-multiarch-10.2.0.tar.gz
expect_var ROCM_URL https://stable.repo.amd.com/rocm/core/tarball/therock-dist-linux-gfx120X-all-10.2.0.tar.gz GPU_TARGETS=gfx1201
expect_var ROCM_URL https://nightly.repo.amd.com/rocm/core/tarball/therock-dist-linux-multiarch-10.4.0a20261215.tar.gz ROCM_VERSION=10.4.0a20261215
expect_var ROCM_URL https://rocm.nightlies.amd.com/tarball-multi-arch/therock-dist-linux-multiarch-7.15.0a20260728.tar.gz ROCM_VERSION=7.15.0a20260728
expect_var ROCM_URL https://rocm.nightlies.amd.com/tarball/therock-dist-linux-gfx1150-7.13.0a20260515.tar.gz ROCM_VERSION=7.13.0a20260515 GPU_TARGETS=gfx1150
expect_var RUNTIME_IMAGE localhost/rocm-runtime:10.2.0-gfx1201 GPU_TARGETS=gfx1201

echo "== ENABLE_CDNA is honoured and idempotent =="
cdna='gfx1201;gfx908;gfx90a;gfx942'
expect_var GPU_TARGETS "$cdna" GPU_TARGETS=gfx1201 ENABLE_CDNA=1
expect_var GPU_TARGETS "$cdna" GPU_TARGETS="$cdna" ENABLE_CDNA=1

echo "== ROCm series selects the torch line =="
expect_var LINE_IS_GOFORWARD 1
expect_var LINE_IS_GOFORWARD 1 ROCM_VERSION=7.15.0a20260718
expect_var LINE_IS_GOFORWARD 1 ROCM_VERSION=10.4.0a20261215
expect_var LINE_IS_GOFORWARD 0 ROCM_VERSION=7.13.0a20260515
expect_var LINE_IS_GOFORWARD 0 ROCM_VERSION=7.10.0

echo "== fork names from any host =="
expect_var LLAMACPP_FORK_TAG ''
expect_var LLAMACPP_FORK_TAG -charlie12345-ROCmFPX LLAMACPP_REPO=charlie12345/ROCmFPX
expect_var VLLM_FORK_TAG -group-vllm-x VLLM_REPO=https://git.example.org/group/vllm-x.git
expect_var VLLM_FORK_TAG -group-vllm-x VLLM_REPO=git@git.example.org:group/vllm-x.git

echo "== IMAGE_REGISTRY retags without moving any default =="
expect_var IMG localhost/llamacpp:rocm10.2.0-gfx1201-master GPU_TARGETS=gfx1201
expect_var IMG registry.example/llamacpp:rocm10.2.0-gfx1201-master GPU_TARGETS=gfx1201 IMAGE_REGISTRY=registry.example
expect_var RUNTIME_IMAGE localhost/rocm-runtime:10.2.0-gfx1201 GPU_TARGETS=gfx1201
expect_var RUNTIME_IMAGE registry.example/rocm-runtime:10.2.0-gfx1201 GPU_TARGETS=gfx1201 IMAGE_REGISTRY=registry.example
run_target clean-images 0 IMAGE_REGISTRY=registry.example
log_has "clean-images follows the registry" "reference=registry.example/rocm-runtime"
log_has "clean-images covers flm" "reference=registry.example/flm"
log_has "clean-images covers loom" "reference=registry.example/loom"
log_has "clean-images covers sdcpp" "reference=registry.example/sdcpp"
log_has "clean-images covers audiocpp" "reference=registry.example/audiocpp"
log_has "clean-images covers diffusers" "reference=registry.example/diffusers"
log_has "clean-images covers vllm-omni" "reference=registry.example/vllm-omni"

echo "== personal overrides (local.mk) =="
if [ -f local.mk ]; then
  fail "a developer's local.mk was not moved aside"
else
  pass "local.mk is moved aside for the run"
fi
printf 'IMAGE_REGISTRY := registry.local\nGPU_TARGETS := gfx1201\nMODELS := /srv/models\nNPU_MODELS := /srv/flm\nEXTRA_ARGS := --alias personal\n' >local.mk
expect_var IMAGE_REGISTRY registry.local
expect_var GPU_TARGETS gfx1201
expect_var FAMILY gfx120X-all
expect_var MODELS /srv/models
expect_var NPU_MODELS /srv/flm
expect_var IMG registry.local/llamacpp:rocm10.2.0-gfx1201-master
if git check-ignore -q local.mk; then pass "local.mk is gitignored"; else fail "local.mk is gitignored"; fi
# A local.mk value must not beat a command-line or environment value, and the
# derived family must follow the target set that wins.
expect_var FAMILY gfx1151 GPU_TARGETS=gfx1151
expect_var GPU_TARGETS gfx1151 GPU_TARGETS=gfx1151
# The local.mk registry still applies; the command line wins on the target set.
expect_var IMG registry.local/llamacpp:rocm10.2.0-gfx1151-master GPU_TARGETS=gfx1151
# ?= works now that local.mk is read before the pins.
printf 'GPU_TARGETS ?= gfx1201\n' >local.mk
expect_var GPU_TARGETS gfx1201
expect_var FAMILY gfx120X-all
# ENABLE_CDNA in local.mk still expands the target set, which it could not before.
printf 'ENABLE_CDNA := 1\n' >local.mk
expect_var GPU_TARGETS 'gfx1100;gfx1150;gfx1151;gfx1201;gfx908;gfx90a;gfx942'
rm -f local.mk
expect_var IMAGE_REGISTRY localhost
expect_var GPU_TARGETS 'gfx1100;gfx1150;gfx1151;gfx1201'

echo "== llama.cpp =="
sha=3d65c90d04d337e88f2b1f7f0061f40a5324e662
run_target llamacpp 0 GPU_TARGETS=gfx1201 REF=deadbeef
log_has "serve builds no examples" "LLAMA_BUILD_EXAMPLES=OFF"
log_has "serve passes no extra targets" "LLAMA_EXTRA_TARGETS= "
log_has "cachebust resolves a bare SHA to itself" "CACHEBUST=deadbeef"
log_has "rocm llamacpp labels short SHA unresolved" "LLAMACPP_COMMIT=unresolved"
log_has "rocm llamacpp uses --pull=never" "--pull=never"
run_target llamacpp 2 GPU_TARGETS=gfx1201 REF=--upload-pack=x
out_has "rocm llamacpp refuses ref starting with -" "must not start with"
GIT_OUT="$(printf '%s\trefs/heads/master' "$sha")" \
  run_target llamacpp 0 GPU_TARGETS=gfx1201 REF=master
log_has "rocm llamacpp passes resolved 40-char commit" "LLAMACPP_COMMIT=$sha"
run_target llamacpp 0 GPU_TARGETS=gfx1201 REF=deadbeef VARIANT=bench
log_has "bench adds the benchmark tools" "LLAMA_EXTRA_TARGETS=llama-batched-bench"
run_target llamacpp 0 GPU_TARGETS=gfx1201 REF=deadbeef VARIANT=bench LLAMA_BUILD_EXAMPLES=ON
log_has "every tool and example on request" "LLAMA_BUILD_EXAMPLES=ON"
log_has "bench image tag" "llamacpp:rocm10.2.0-gfx1201-deadbeef-bench"
expect_var IMG localhost/llamacpp:rocm10.2.0-gfx1201-deadbeef-video GPU_TARGETS=gfx1201 REF=deadbeef VARIANT=video
run_target llamacpp 0 GPU_TARGETS=gfx1201 REF=deadbeef VARIANT=video
log_has "rocm video targets video stage" "--target video"
log_has "rocm video image tag" "--tag localhost/llamacpp:rocm10.2.0-gfx1201-deadbeef-video"
log_has "rocm video passes no extra targets" "LLAMA_EXTRA_TARGETS= "
log_has "rocm video builds no examples" "LLAMA_BUILD_EXAMPLES=OFF"
run_target llamacpp/video 0 GPU_TARGETS=gfx1201 REF=deadbeef
log_has "llamacpp/video targets video stage" "--target video --tag localhost/llamacpp:rocm10.2.0-gfx1201-deadbeef-video"
run_target llamacpp-video 0 GPU_TARGETS=gfx1201 REF=deadbeef
log_has "llamacpp-video aliases llamacpp/video" "--target video --tag localhost/llamacpp:rocm10.2.0-gfx1201-deadbeef-video"
run_target llamacpp 2 GPU_TARGETS=gfx1201 REF=deadbeef VARIANT=bad
out_has "rocm llamacpp refuses an unknown variant" "VARIANT must be serve, bench or video"

echo "== llama.cpp on Vulkan (Mesa RADV) =="
expect_var IMG "localhost/llamacpp:vulkan-mesa${PIN_MESA}-master" BACKEND=vulkan
expect_var IMG localhost/llamacpp:vulkan-mesa26.2.4-1.fc45-b11515-bench BACKEND=vulkan MESA_VERSION=26.2.4-1.fc45 REF=b11515 VARIANT=bench
expect_var IMG "localhost/llamacpp:vulkan-mesa${PIN_MESA}-charlie12345-ROCmFPX-main" BACKEND=vulkan LLAMACPP_REPO=charlie12345/ROCmFPX REF=main
run_target llamacpp 0 BACKEND=vulkan REF=$sha
log_has "vulkan builds its own Containerfile from its own context" "--file engines/llamacpp/Containerfile.vulkan engines/llamacpp$"
log_has "vulkan build base is pinned by digest" "BUILD_IMAGE=registry.fedoraproject.org/fedora:45@sha256:"
log_has "vulkan runtime base is pinned by digest" "RUNTIME_IMAGE=registry.fedoraproject.org/fedora-minimal:45@sha256:"
log_has "vulkan passes the Mesa pin" "MESA_VERSION=${PIN_MESA}"
log_has "a full SHA becomes the revision label" "LLAMACPP_COMMIT=$sha"
log_has "serve passes no extra targets" "LLAMA_EXTRA_TARGETS= "
if grep -q -- "rocm" "$PODMAN_LOG"; then fail "vulkan needs no ROCm base or arg"; else pass "vulkan needs no ROCm base or arg"; fi
run_target llamacpp 2 BACKEND=vulkan REF=master
out_has "an unresolved ref fails by default" "cannot resolve REF"
run_target llamacpp 2 BACKEND=vulkan REF=deadbeef
out_has "a short SHA does not resolve" "cannot resolve REF"
run_target llamacpp 0 BACKEND=vulkan REF=master ALLOW_UNRESOLVED=1
log_has "ALLOW_UNRESOLVED labels the image unresolved" "LLAMACPP_COMMIT=unresolved"
run_target llamacpp 2 BACKEND=vulkan REF=--upload-pack=x
out_has "a ref starting with - is refused" "must not start with"
GIT_OUT="$(printf '1111111111111111111111111111111111111111\trefs/tags/b11515\n%s\trefs/tags/b11515^{}' "$sha")" \
  run_target llamacpp 0 BACKEND=vulkan REF=b11515
log_has "an annotated tag is peeled to its commit" "LLAMACPP_COMMIT=$sha"
: >"$tmp/git.log"
GIT_LOG="$tmp/git.log" GIT_OUT="$(printf '%s\trefs/pull/123/head' "$sha")" \
  run_target llamacpp 0 BACKEND=vulkan REF=refs/pull/123/head
log_has "refs/pull/123/head resolves its commit" "LLAMACPP_COMMIT=$sha"
if grep -qE '(^| )refs/pull/123/head( |$)' "$tmp/git.log" && ! grep -q "refs/refs/" "$tmp/git.log"; then
  pass "cachebust queries full refs/ refspec without duplication"
else
  fail "cachebust passed malformed refs/ refspec: $(cat "$tmp/git.log")"
fi
: >"$tmp/git.log"
GIT_LOG="$tmp/git.log" GIT_OUT="$(printf '1111111111111111111111111111111111111111\trefs/tags/v1.0\n%s\trefs/tags/v1.0^{}' "$sha")" \
  run_target llamacpp 0 BACKEND=vulkan REF=refs/tags/v1.0
log_has "refs/tags/v1.0 annotated tag is peeled to its commit" "LLAMACPP_COMMIT=$sha"
if grep -qE '(^| )refs/tags/v1\.0\^\{\}( |$)' "$tmp/git.log"; then
  pass "cachebust peels full refs/tags/ refspec"
else
  fail "cachebust did not request peeled refs/tags/ refspec: $(cat "$tmp/git.log")"
fi
: >"$tmp/git.log"
GIT_LOG="$tmp/git.log" GIT_OUT="$(printf '%s\trefs/pull/123/head' "$sha")" \
  run_target llamacpp 0 BACKEND=vulkan REF=pull/123/head
log_has "pull/123/head resolves its commit" "LLAMACPP_COMMIT=$sha"
if grep -qE '(^| )refs/pull/123/head( |$)' "$tmp/git.log"; then
  pass "cachebust queries refs/pull/123/head for shorthand PR ref"
else
  fail "cachebust did not query refs/pull/123/head: $(cat "$tmp/git.log")"
fi
GIT_OUT="$(printf '%s\trefs/tags/b11515' "$sha")" run_target llamacpp/bench 0 BACKEND=vulkan REF=b11515
log_has "vulkan bench adds the benchmark tools" "LLAMA_EXTRA_TARGETS=llama-batched-bench"
log_has "vulkan bench tag" "--tag localhost/llamacpp:vulkan-mesa${PIN_MESA}-b11515-bench"
expect_var IMG "localhost/llamacpp:vulkan-mesa${PIN_MESA}-b11515-video" BACKEND=vulkan REF=b11515 VARIANT=video
GIT_OUT="$(printf '%s\trefs/tags/b11515' "$sha")" run_target llamacpp/video 0 BACKEND=vulkan REF=b11515
log_has "vulkan video targets video stage" "--target video"
log_has "vulkan video tag" "--tag localhost/llamacpp:vulkan-mesa${PIN_MESA}-b11515-video"
log_has "vulkan video uses Containerfile.vulkan" "--file engines/llamacpp/Containerfile.vulkan"
run_target llamacpp 2 BACKEND=vulkan REF=$sha VARIANT=bad
out_has "vulkan llamacpp refuses an unknown variant" "VARIANT must be serve, bench or video"
run_target llamacpp 2 BACKEND=cuda REF=master
out_has "an unknown backend is refused" "BACKEND must be one of"
run_target portable-tarball 2 BACKEND=vulkan
out_has "portable tarballs are ROCm only" "ROCm runtime closure"
run_target recipe/halobox 0 BACKEND=vulkan
log_has "llama.cpp recipes stay on ROCm" "--file engines/llamacpp/Containerfile.rocm engines/llamacpp$"
log_has "halobox defaults to master" "LLAMACPP_REF=master"
mkdir -p "$tmp/ext-recipes"
cat > "$tmp/ext-recipes/myfork.mk" <<'MK'
# Description: External test recipe
RECIPE_LINEAGE := llamacpp
RECIPE_REPO    := example/myfork
RECIPE_REF     ?= deadbeef
RECIPE_GPU_TARGETS ?= gfx1201
MK
run_target recipes 0 "RECIPES_DIR=$tmp/ext-recipes"
out_has "recipes lists external RECIPES_DIR" "recipe/myfork"
run_target recipe/myfork 0 "RECIPES_DIR=$tmp/ext-recipes"
log_has "recipe/<name> uses RECIPES_DIR" "LLAMACPP_REPO=example/myfork.*LLAMACPP_REF=deadbeef"
run_target recipe 0 "RECIPE=$tmp/ext-recipes/myfork.mk"
log_has "make recipe RECIPE=... builds external spec" "LLAMACPP_REPO=example/myfork.*LLAMACPP_REF=deadbeef"
run_target recipe 2
out_has "make recipe without RECIPE= fails" "RECIPE=<path/to/recipe.mk> is required"
run_target recipe 2 "RECIPE=$tmp/ext-recipes/missing.mk"
out_has "make recipe with missing file fails" "not found"
gh_out="$tmp/github-output"
: > "$PODMAN_LOG"
if ACTION_DIR="$PWD" GITHUB_WORKSPACE="$tmp" GITHUB_OUTPUT="$gh_out" \
   INPUT_RECIPE="ext-recipes/myfork.mk" INPUT_IMAGE_REGISTRY="ghcr.io/roundhouse-is" \
   INPUT_BASE_REGISTRY="ghcr.io/roundhouse-is" \
   bash scripts/ci-recipe.sh >/dev/null 2>&1; then
  pass "ci-recipe.sh builds external recipe"
else
  fail "ci-recipe.sh builds external recipe"
fi
if grep -q '^image=ghcr.io/roundhouse-is/llamacpp:.*-example-myfork-deadbeef$' "$gh_out"; then
  pass "ci-recipe.sh writes image output with fork and ref"
else
  fail "ci-recipe.sh writes image output with fork and ref"
fi
if ACTION_DIR="$PWD" GITHUB_WORKSPACE="$tmp" INPUT_RECIPE="ext-recipes/myfork.mk" INPUT_REF="--bad" \
   bash scripts/ci-recipe.sh >/dev/null 2>&1; then
  fail "ci-recipe.sh rejects ref starting with -"
else
  pass "ci-recipe.sh rejects ref starting with -"
fi
run_target run 0 BACKEND=vulkan MODEL=m.gguf MESA_CACHE="$tmp/mesa"
if grep -q -- "/var/cache/mesa:z" "$PODMAN_LOG"; then fail "no :z relabel under label=disable"; else pass "no :z relabel under label=disable"; fi
log_has "vulkan run passes the render nodes" "--device /dev/dri --group-add keep-groups"
log_has "vulkan run selects the device for ggml-vulkan" "GGML_VK_VISIBLE_DEVICES=0"
if grep -q -- "/dev/kfd" "$PODMAN_LOG"; then fail "vulkan run has no /dev/kfd"; else pass "vulkan run has no /dev/kfd"; fi
run_target run 0 MODEL=m.gguf
log_has "rocm run passes /dev/kfd" "--device /dev/kfd --device /dev/dri"
log_has "rocm run selects the device for HIP" "HIP_VISIBLE_DEVICES=0"

echo "== operator escape hatches =="
run_target shell 0
log_has "shell opens the toolchain base by default" "run --rm -it --entrypoint /bin/bash localhost/rocm-build:"
run_target shell 0 IMG=localhost/llamacpp:rocm10.2.0-gfx1201-deadbeef
log_has "shell takes IMG" "--entrypoint /bin/bash localhost/llamacpp:rocm10.2.0-gfx1201-deadbeef"
run_target shell 0 PODMAN_RUN_ARGS="--ipc host"
log_has "shell takes the container flags" "run --rm -it --ipc host --entrypoint /bin/bash"

run_target run 0 MODEL=m.gguf 'EXTRA_ARGS=--alias extra --no-webui' 'PODMAN_RUN_ARGS=--ipc host --shm-size 1g'
log_has "run passes PODMAN_RUN_ARGS before the image" "--ipc host --shm-size 1g localhost/llamacpp:"
log_has "run appends EXTRA_ARGS after the server flags" "--ctx-size 8192 --alias extra --no-webui"

run_target llamacpp 0 GPU_TARGETS=gfx1201 REF=deadbeef 'PODMAN_BUILD_ARGS=--network host --pull never'
log_has "PODMAN_BUILD_ARGS reaches the llama.cpp build" "--network host --pull never --file engines/llamacpp/Containerfile.rocm"
run_target llamacpp 0 BACKEND=vulkan REF=master ALLOW_UNRESOLVED=1 'PODMAN_BUILD_ARGS=--pull never'
log_has "PODMAN_BUILD_ARGS reaches the Vulkan build" "--pull never --file engines/llamacpp/Containerfile.vulkan"
run_target flm 0 'PODMAN_BUILD_ARGS=--pull never'
log_has "PODMAN_BUILD_ARGS reaches the NPU build" "--pull never --file engines/flm/Containerfile.npu"
run_target vllm 0 'PODMAN_BUILD_ARGS=--pull never'
log_has "PODMAN_BUILD_ARGS reaches the vLLM build" "--pull never --file engines/vllm/Containerfile.rocm"
run_target lucebox 0 'PODMAN_BUILD_ARGS=--pull never'
log_has "PODMAN_BUILD_ARGS reaches the lucebox build" "--pull never --file engines/lucebox/Containerfile.rocm"
run_target loom 0 'PODMAN_BUILD_ARGS=--pull never'
log_has "PODMAN_BUILD_ARGS reaches the loom rocm build" "--pull never --file engines/loom/Containerfile.rocm"
run_target loom 0 BACKEND=vulkan 'PODMAN_BUILD_ARGS=--pull never'
log_has "PODMAN_BUILD_ARGS reaches the loom vulkan build" "--pull never --file engines/loom/Containerfile.vulkan"

tarball=$(make -s --no-print-directory print-ROCM_TARBALL)
if [ ! -f "therock/dist/$tarball" ]; then
  mkdir -p therock/dist
  : >"therock/dist/$tarball"
  created_tarball="therock/dist/$tarball"
fi
run_target rocm-build 0 'PODMAN_BUILD_ARGS=--pull never'
log_has "PODMAN_BUILD_ARGS reaches rocm-build" "--pull never --file bases/rocm/Containerfile"
log_has "rocm-build pins fedora-minimal by digest" "FEDORA_RUNTIME_BASE=registry.fedoraproject.org/fedora-minimal:45@sha256:"
run_target rocm-runtime 0 'PODMAN_BUILD_ARGS=--pull never'
log_has "PODMAN_BUILD_ARGS reaches rocm-runtime" "--pull never --file bases/rocm/Containerfile"
log_has "rocm-runtime pins fedora-minimal by digest" "FEDORA_RUNTIME_BASE=registry.fedoraproject.org/fedora-minimal:45@sha256:"
rm -f "$created_tarball"
rmdir therock/dist therock 2>/dev/null
created_tarball=

echo "== bench/ab: ROCm vs Vulkan =="
: >"$tmp/m.gguf"
# The host record calls these when present; stub them so the result is fixed.
printf '#!/bin/sh\necho "Current active profile: stub-tuned"\n' >"$tmp/tuned-adm"
printf '#!/bin/sh\necho stub-power\n' >"$tmp/powerprofilesctl"
chmod +x "$tmp/tuned-adm" "$tmp/powerprofilesctl"
ab=(REF=b11515 GPU_TARGETS=gfx1151 MODELS="$tmp" MODEL=m.gguf AB_DIR="$tmp/ab" AB_COOLDOWN=0 MESA_CACHE="$tmp/mesa")
gpu_json='[{"gpu_info": "AMD Radeon Graphics (RADV GFX1151)", "backends": "ROCm,Vulkan"}]'
run_target bench/ab 2 REF=b11515
out_has "bench/ab needs a model" "MODEL=<path"
PODMAN_OUT=$gpu_json run_target bench/ab 0 "${ab[@]}"
log_has "rocm run passes /dev/kfd" "run --rm --device /dev/kfd --device /dev/dri .*HIP_VISIBLE_DEVICES=0 .*llamacpp:rocm10.2.0-gfx1151-b11515-bench"
log_has "vulkan run passes only the render nodes" "run --rm --device /dev/dri --group-add keep-groups .*GGML_VK_VISIBLE_DEVICES=0 .*llamacpp:vulkan-mesa${PIN_MESA}-b11515-bench"
if grep -- "--entrypoint /usr/local/bin/llama-bench" "$PODMAN_LOG" | grep "vulkan-mesa" | grep -q "/dev/kfd"; then fail "vulkan bench has no /dev/kfd"; else pass "vulkan bench has no /dev/kfd"; fi
log_has "rocm gets its own ubatch sweep" "llamacpp:rocm.*-bench -m /models/m.gguf -ngl 99 -fa 1 -ub 256,512,1024"
log_has "same model and args on vulkan" "llamacpp:vulkan.*-bench -m /models/m.gguf -ngl 99 -fa 1 -ub 256,512,1024 -p 512 -n 128 -d 0,4096,16384 -r 3 -o json"
if ls "$tmp"/ab/*/host.txt >/dev/null 2>&1 && grep -q '^kernel: ' "$tmp"/ab/*/host.txt \
   && grep -q '^tuned: stub-tuned$' "$tmp"/ab/*/host.txt && grep -q '^power profile: stub-power$' "$tmp"/ab/*/host.txt; then
  pass "host conditions are recorded"; else fail "host conditions are recorded"; fi
if grep -q -- "/var/cache/mesa:z" "$PODMAN_LOG"; then fail "no :z relabel under label=disable"; else pass "no :z relabel under label=disable"; fi
if grep -q "^build " "$PODMAN_LOG"; then fail "existing images are reused"; else pass "existing images are reused"; fi
PODMAN_OUT=$gpu_json PODMAN_FAIL="image exists localhost/llamacpp:vulkan" run_target bench/ab 0 "${ab[@]}" VULKAN_UBATCH=256 ALLOW_UNRESOLVED=1
log_has "a missing vulkan image is built at the same REF" "build --target bench --tag localhost/llamacpp:vulkan-mesa${PIN_MESA}-b11515-bench"
log_has "per-backend ubatch override" "llamacpp:vulkan.*-bench -m /models/m.gguf -ngl 99 -fa 1 -ub 256 "
PODMAN_OUT='[{"gpu_info": "llvmpipe (LLVM 22.1.0, 256 bits)", "backends": "Vulkan"}]' run_target bench/ab 2 "${ab[@]}"
out_has "a lavapipe run fails as a CPU fallback" "fell back to the CPU"
PODMAN_OUT='[{"gpu_info": "", "backends": "ROCm"}]' run_target bench/ab 2 "${ab[@]}"
out_has "a run without a GPU fails" "FAIL rocm: no GPU"
PODMAN_OUT=$gpu_json PODMAN_FAIL="--entrypoint /usr/local/bin/llama-bench" run_target bench/ab 2 "${ab[@]}"
out_has "a failed podman run is reported" "podman run failed"

echo "== FastFlowLM on the XDNA2 NPU =="
expect_var FLM_IMG "localhost/flm:${PIN_FLM}-hrx${PIN_HRX}"
expect_var FLM_IMG "localhost/flm:1.0.16-1.fc45-hrx${PIN_HRX}" FLM_VERSION=1.0.16-1.fc45
run_target flm 0
log_has "flm builds its own Containerfile from its own context" "--file engines/flm/Containerfile.npu engines/flm$"
log_has "flm build base is pinned by digest" "BUILD_IMAGE=registry.fedoraproject.org/fedora:45@sha256:"
log_has "flm runtime base is pinned by digest" "RUNTIME_IMAGE=registry.fedoraproject.org/fedora-minimal:45@sha256:"
log_has "flm passes the RPM pins" "FLM_VERSION=${PIN_FLM}.*HRX_VERSION=${PIN_HRX}"
log_has "flm passes the Copr key fingerprint" "COPR_KEY_FPR=[0-9A-F]\{40\}"
log_has "flm image tag carries both versions" "--tag localhost/flm:${PIN_FLM}-hrx${PIN_HRX}"
if grep -qE -- "rocm|GPU_TARGETS|MESA" "$PODMAN_LOG"; then fail "flm needs no ROCm, GPU target or Mesa arg"; else pass "flm needs no ROCm, GPU target or Mesa arg"; fi
expect_var FLM_IMG "localhost/flm:${PIN_FLM}-xrt${PIN_XRT}" FLM_RUNTIME=xrt
expect_var FLM_IMG localhost/flm:1.0.16-1.fc45-xrt2.29.0-1.fc45 FLM_RUNTIME=xrt FLM_VERSION=1.0.16-1.fc45 XRT_VERSION=2.29.0-1.fc45
run_target flm 0 FLM_RUNTIME=xrt
log_has "flm XRT targets serve-xrt" "--target serve-xrt"
log_has "flm XRT builds from its own Containerfile" "--file engines/flm/Containerfile.npu engines/flm$"
log_has "flm XRT passes XRT_VERSION pin" "XRT_VERSION=${PIN_XRT}"
log_has "flm XRT passes Copr key fingerprint" "COPR_KEY_FPR=A06C4166E5F141EECF36F24C670C2EE221DB8200"
log_has "flm XRT image tag carries flm and xrt versions" "--tag localhost/flm:${PIN_FLM}-xrt${PIN_XRT}"
if grep -qE -- "HRX_VERSION=" "$PODMAN_LOG"; then fail "flm XRT passes no HRX_VERSION arg"; else pass "flm XRT passes no HRX_VERSION arg"; fi
if grep -qE -- "rocm|GPU_TARGETS|MESA" "$PODMAN_LOG"; then fail "flm XRT needs no ROCm, GPU target or Mesa arg"; else pass "flm XRT needs no ROCm, GPU target or Mesa arg"; fi
run_target flm/xrt 0
log_has "flm/xrt targets serve-xrt" "--target serve-xrt"
log_has "flm/xrt tags XRT image" "--tag localhost/flm:${PIN_FLM}-xrt${PIN_XRT}"
run_target flm 0 FLM_RUNTIME=xrt PODMAN_BUILD_ARGS=--no-cache
log_has "flm XRT forwards PODMAN_BUILD_ARGS" "--no-cache"
run_target flm 2 FLM_RUNTIME=bad
out_has "invalid FLM_RUNTIME explains valid values" "FLM_RUNTIME must be hrx or xrt"
run_target flm 2 FLM_RUNTIME=
out_has "empty FLM_RUNTIME explains valid values" "FLM_RUNTIME must be hrx or xrt"
: >"$tmp/accel0"
mkdir "$tmp/flm-models"
run_target run 2 BACKEND=npu NPU_DEVICE="$tmp/none" NPU_MODELS="$tmp/flm-models"
out_has "a missing NPU device is explained" "amdxdna driver"
run_target run 2 BACKEND=npu NPU_DEVICE="$tmp/accel0" NPU_MODELS="$tmp/none"
out_has "a missing model directory is explained" "config.json, model.q4nx, tokenizer.json"
run_target run 0 BACKEND=npu NPU_DEVICE="$tmp/accel0" NPU_MODELS="$tmp/flm-models"
log_has "npu run passes the accel node" "--device $tmp/accel0 --group-add keep-groups"
log_has "npu run lifts the memlock limit" "--ulimit memlock=-1:-1"
log_has "npu run disables SELinux labelling" "--security-opt label=disable"
log_has "npu run mounts the models read-only" "-v $tmp/flm-models:/flm/models:ro"
log_has "npu run serves the tag" "localhost/flm:${PIN_FLM}-hrx${PIN_HRX} serve llama3.2:1b --host 127.0.0.1 --port 8090"
run_target flm/run 0 NPU_DEVICE="$tmp/accel0" NPU_MODELS="$tmp/flm-models" PODMAN_RUN_ARGS="--ipc host" EXTRA_ARGS="--quiet"
log_has "flm/run takes the container flags" "--ipc host"
log_has "flm/run takes extra engine flags" "--port 8090 --quiet"
run_target flm/run 0 NPU_DEVICE="$tmp/accel0" NPU_MODELS="$tmp/flm-models"
log_has "flm/run is the NPU entry point" "serve llama3.2:1b --host 127.0.0.1 --port 8090"
if grep -qE -- "/dev/dri|/dev/kfd" "$PODMAN_LOG"; then fail "npu run has no GPU device"; else pass "npu run has no GPU device"; fi
PODMAN_FAIL=validate run_target run 2 BACKEND=npu NPU_DEVICE="$tmp/accel0" NPU_MODELS="$tmp/flm-models"
out_has "a failed NPU preflight stops the run" "flm validate"
run_target bench/npu 2 NPU_DEVICE="$tmp/none"
out_has "bench/npu needs the NPU" "amdxdna driver"
run_target bench/npu 2 NPU_DEVICE="$tmp/accel0" NPU_MODELS="$tmp/flm-models" WITH_VULKAN=1
out_has "bench/npu with Vulkan needs a model" "WITH_VULKAN=1 needs MODEL"
BENCH_START_TIMEOUT=1 run_target bench/npu 2 NPU_DEVICE="$tmp/accel0" NPU_MODELS="$tmp/flm-models" BENCH_NPU_DIR="$tmp/npu-bench" PORT=1
out_has "a server that does not come up fails the bench" "flm did not come up"
log_has "bench/npu serves the tag on the NPU" "run --rm -d --name flm-bench-1 --device $tmp/accel0"
log_has "bench/npu mounts the models read-only" "-v $tmp/flm-models:/flm/models:ro"
log_has "bench/npu removes its container" "rm -f flm-bench-1"
PODMAN_FAIL=validate run_target bench/npu 2 NPU_DEVICE="$tmp/accel0" NPU_MODELS="$tmp/flm-models" BENCH_NPU_DIR="$tmp/npu-bench"
out_has "a failed NPU preflight stops the bench" "flm validate"
run_target flm/run 0 FLM_RUNTIME=xrt NPU_DEVICE="$tmp/accel0" NPU_MODELS="$tmp/flm-models"
log_has "flm/run XRT serves the XRT image" "localhost/flm:${PIN_FLM}-xrt${PIN_XRT} serve llama3.2:1b --host 127.0.0.1 --port 8090"
run_target flm/run 2 FLM_RUNTIME=bad NPU_DEVICE="$tmp/accel0" NPU_MODELS="$tmp/flm-models"
out_has "flm/run rejects invalid FLM_RUNTIME" "FLM_RUNTIME must be hrx or xrt"
PODMAN_FAIL="image exists" BENCH_START_TIMEOUT=1 run_target bench/npu 2 NPU_DEVICE="$tmp/accel0" NPU_MODELS="$tmp/flm-models" BENCH_NPU_DIR="$tmp/npu-bench" PORT=1 FLM_RUNTIME=xrt
log_has "bench/npu XRT auto-builds serve-xrt when missing" "--target serve-xrt"
log_has "bench/npu XRT serves the XRT image on the NPU" "localhost/flm:${PIN_FLM}-xrt${PIN_XRT} serve llama3.2:1b"
run_target bench/npu 2 FLM_RUNTIME=bad NPU_DEVICE="$tmp/accel0" NPU_MODELS="$tmp/flm-models"
out_has "bench/npu rejects invalid FLM_RUNTIME" "FLM_RUNTIME must be hrx or xrt"

echo "== vLLM torch line =="
expect_var VLLM_WHEEL_IMG localhost/vllm-wheel:v0.36.0
run_target vllm 0
out_has "no wheel supplied compiles the pinned release" "no prebuilt vLLM wheel"
log_has "vllm pins fedora-minimal by digest" "FEDORA_RUNTIME_BASE=registry.fedoraproject.org/fedora-minimal:45@sha256:"
log_has "vllm uses --pull=missing" "--pull=missing"
log_has "the compile targets the pinned release without a patch" "--target vllm.*VLLM_SRC_REF=v0.36.0.*VLLM_SRC_PATCH= .*VLLM_WHEEL_STAGE=wheel-src"
make -n --no-print-directory vllm-wheel >"$tmp/out" 2>&1
out_has "vllm-wheel pins fedora-minimal by digest" "FEDORA_RUNTIME_BASE=registry.fedoraproject.org/fedora-minimal:45@sha256:"
out_has "vllm-wheel uses --pull=missing" "--pull=missing"
run_target vllm 0 VLLM_WHL=https://example.invalid/vllm-test.whl
log_has "one torch device extra per GPU target" "TORCH_DEVICE_EXTRAS=device-gfx1100,device-gfx1150,device-gfx1151,device-gfx1201"
log_has "auto mode checks the supplied wheel first" "--target closure.*VLLM_WHL=https://example.invalid/vllm-test.whl"
log_has "a passing check builds the prebuilt image" "--target vllm --tag localhost/vllm:.*VLLM_WHL=https://example.invalid/vllm-test.whl"
if grep -q -- "--target closure.*--tag" "$PODMAN_LOG"; then fail "the check stage is never tagged"; else pass "the check stage is never tagged"; fi
log_has "flash-attn is the noarch Triton build" "FLASH_ATTN_WHL=https://rocm.frameworks.amd.com/whl/gfx120X-all/flash_attn-2.8.3-py3-none-any.whl"
PODMAN_FAIL="--target closure" run_target vllm 0 VLLM_WHL=https://example.invalid/vllm-test.whl
log_has "a rejected wheel falls back to the pinned release" "--target vllm.*VLLM_SRC_REF=v0.36.0.*VLLM_SRC_PATCH= .*VLLM_WHEEL_STAGE=wheel-src"
run_target vllm 0 VLLM_SOURCE=source
if grep -q -- "--target closure" "$PODMAN_LOG"; then fail "VLLM_SOURCE=source skips the prebuilt check"; else pass "VLLM_SOURCE=source skips the prebuilt check"; fi
run_target vllm 0 ROCM_VERSION=10.3.0
out_has "SDK/torch mismatch warns" "WARNING: ROCm SDK 10.3.0"
run_target vllm 0 ROCM_VERSION=7.13.0a20260515 GPU_TARGETS=gfx1150
log_has "stable vLLM compiles the pinned upstream release" "--target vllm.*VLLM_SRC_REF=v0.28.0.*VLLM_WHEEL_STAGE=wheel-src"
if grep -q -- "--target closure" "$PODMAN_LOG"; then fail "stable vLLM skips the prebuilt check"; else pass "stable vLLM skips the prebuilt check"; fi
run_target vllm 2 ROCM_VERSION=7.13.0a20260515 GPU_TARGETS=gfx1150 VLLM_SOURCE=prebuilt
out_has "forcing prebuilt without a candidate fails" "no prebuilt vLLM wheel"
run_target vllm 2 ROCM_VERSION=7.13.0a20260515 WITH_VLLM=0
out_has "stable torch rejects a multi-family target set" "per GPU family"
run_target vllm 0 ROCM_VERSION=7.13.0a20260515 GPU_TARGETS=gfx1150 WITH_VLLM=0
log_has "stable torch uses the family index" "TORCH_INDEX=https://repo.amd.com/rocm/whl/gfx1150/"
if grep -q -- "TORCH_DEVICE_EXTRAS" "$PODMAN_LOG"; then fail "stable torch has no device extras"; else pass "stable torch has no device extras"; fi
run_target vllm 0 GPU_TARGETS=gfx1150
log_has "a single target gets its device extra" "TORCH_DEVICE_EXTRAS=device-gfx1150"
expect_var VLLM_IMG localhost/vllm:rocm10.2.0-gfx1201-video GPU_TARGETS=gfx1201 VARIANT=video
run_target vllm/video 0 GPU_TARGETS=gfx1201
log_has "vllm/video targets vllm-video stage" "--target vllm-video --tag localhost/vllm:rocm10.2.0-gfx1201-video"
run_target vllm-video 0 GPU_TARGETS=gfx1201
log_has "vllm-video aliases vllm/video" "--target vllm-video --tag localhost/vllm:rocm10.2.0-gfx1201-video"
run_target vllm 2 VARIANT=bench
out_has "vllm refuses an unknown variant" "VLLM_VARIANT must be serve or video"
run_target vllm 2 WITH_VLLM=0 VARIANT=video
out_has "pytorch refuses video variant" "WITH_VLLM=0 (pytorch) has no video variant"
run_target pytorch 0 GPU_TARGETS=gfx1150
log_has "pytorch target builds torch-only image" "WITH_VLLM=0.*VENV=/opt/pytorch-venv.*--target pytorch --tag localhost/pytorch:rocm.*-gfx1150"
run_target llamacpp/vulkan 0 REF=3d65c90d04d337e88f2b1f7f0061f40a5324e662
log_has "llamacpp/vulkan alias dispatches vulkan backend" "engines/llamacpp/Containerfile.vulkan"

run_target vllm 0 VLLM_VERSION=0.26
log_has "0.26 lane busts on its own tag" "CACHEBUST=v0.26.0"
run_target recipe/halobox 0 GPU_TARGETS=gfx1201 ENABLE_CDNA=1
log_has "recipes keep user GPU_TARGETS under ENABLE_CDNA" "GPU_TARGETS=gfx1201;gfx908;gfx90a;gfx942"

echo "== recipe dispatch =="
run_target recipe/rocmfpx 0
log_has "a llama.cpp recipe applies its CMake args" "LLAMA_EXTRA_CMAKE_ARGS=-DGGML_HIP_FORCE_MMQ=ON"
run_target recipe/rocmfpx 0 'LLAMA_EXTRA_CMAKE_ARGS=-DFOO=ON'
log_has "a caller's CMake args are not clobbered" "LLAMA_EXTRA_CMAKE_ARGS=-DFOO=ON"
if grep -q -- "-DGGML_HIP_FORCE_MMQ=ON" "$PODMAN_LOG"; then
  fail "the recipe's CMake args survived the caller's"
else
  pass "a caller's CMake args replace the recipe's"
fi
make -n --no-print-directory recipe/rocmfpx >"$tmp/out" 2>&1
if grep -q 'PORTABLE_BINARIES' "$tmp/out"; then
  fail "recipes no longer pass PORTABLE_BINARIES to the build"
else
  pass "recipes no longer pass PORTABLE_BINARIES to the build"
fi
run_target recipe/vllm-radiance 0 REF=my-branch
log_has "a vllm recipe honours REF" "VLLM_SRC_REF=my-branch"
run_target recipe/vllm-radiance 0 REF=my-branch VLLM_REF=other-branch
log_has "a command-line VLLM_REF wins over REF" "VLLM_SRC_REF=other-branch"
run_target recipe/vllm-radiance 0
log_has "a vllm recipe falls back to its own REF" "VLLM_SRC_REF=main"

echo "== vllm-candidates mounts its checker =="
make -n --no-print-directory vllm-candidates >"$tmp/out" 2>&1
out_has "vllm-candidates mounts the checker" "engines/vllm/vllm-check.py:/scripts/vllm-check.py"

echo "== vLLM run =="
run_target vllm/run 0 MODEL=m TRITON_CACHE="$tmp/triton" 'EXTRA_ARGS=--max-num-seqs 4' 'PODMAN_RUN_ARGS=--ipc host'
log_has "vllm run uses the shared ROCm flags" "--device /dev/kfd --device /dev/dri --group-add video --group-add render --security-opt seccomp=unconfined --security-opt label=disable"
log_has "vllm run mounts the Triton cache without a relabel" "-v $tmp/triton:/root/.triton/cache "
if grep -q -- "/root/.triton/cache:z" "$PODMAN_LOG"; then fail "no :z relabel under label=disable"; else pass "no :z relabel under label=disable"; fi
log_has "vllm run passes PODMAN_RUN_ARGS before the image" "--ipc host localhost/vllm:"
log_has "vllm run appends EXTRA_ARGS" "--port 8090 --max-num-seqs 4"
log_has "vllm run defaults to PORT 8090" "--port 8090"
run_target vllm-run 0 MODEL=m TRITON_CACHE="$tmp/triton"
log_has "vllm-run is an alias of vllm/run" "--name vllm"

echo "== lucebox targets fit the base =="
expect_var LUCEBOX_GPU_TARGETS 'gfx1100;gfx1151;gfx1201'
expect_var LUCEBOX_GPU_TARGETS gfx1201 GPU_TARGETS=gfx1201 ENABLE_CDNA=1
expect_var LUCEBOX_IMG "localhost/lucebox:${PIN_LUCEBOX}-gfx1100-gfx1151-gfx1201"
expect_var LUCEBOX_IMG localhost/lucebox:me-fork-main-gfx1100-gfx1151-gfx1201 LUCEBOX_REPO=me/fork LUCEBOX_REF=main
expect_var LUCEBOX_IMG localhost/lucebox:me-fork-main-gfx1100-gfx1151-gfx1201-bsa LUCEBOX_REPO=me/fork LUCEBOX_REF=main LUCEBOX_ENABLE_BSA=ON
expect_var LUCEBOX_IMG localhost/lucebox:group-lucebox-fork-main-gfx1201 LUCEBOX_REPO=https://git.example.org/group/lucebox-fork.git LUCEBOX_REF=main GPU_TARGETS=gfx1201
run_target lucebox 2 GPU_TARGETS=gfx1150
run_target lucebox 2 GPU_TARGETS=gfx1100 LUCEBOX_GPU_TARGETS=gfx1201
run_target lucebox 0
log_has "lucebox passes the patch script relative to its context" "PATCH_SCRIPT=patches/lucebox.patch.sh"
log_has "lucebox uses --pull=never" "--pull=never"
log_has "lucebox image is renamed" "--tag localhost/lucebox:"
run_target lucebox/run 0 MODEL=m.gguf DRAFT=d.gguf 'EXTRA_ARGS=--foo bar' 'PODMAN_RUN_ARGS=--ipc host'
log_has "lucebox run uses the shared ROCm flags" "--device /dev/kfd --device /dev/dri --group-add video --group-add render --security-opt seccomp=unconfined --security-opt label=disable"
log_has "lucebox run passes PODMAN_RUN_ARGS before the image" "--ipc host localhost/lucebox:"
log_has "lucebox run appends EXTRA_ARGS" "--max-ctx 8192 --foo bar"
run_target lucebox-run 0 MODEL=m.gguf
log_has "lucebox-run is an alias of lucebox/run" "--name lucebox-"

echo "== lucebox is an engine, not a recipe =="
run_target recipes 0
out_has "recipes lists ROCmFPX" "recipe/rocmfpx"
if grep -q 'recipe/lucebox' "$tmp/out"; then
  fail "lucebox is still listed as a recipe"
else
  pass "lucebox is not listed as a recipe"
fi

echo "== HRX Loom (ROCm libamdf + Vulkan Mesa RADV) =="
expect_var LOOM_IMG "localhost/loom:rocm-${PIN_LOOM}"
expect_var LOOM_IMG "localhost/loom:rocm-${PIN_LOOM}-import" VARIANT=import
expect_var LOOM_IMG "localhost/loom:vulkan-mesa${PIN_MESA}-${PIN_LOOM}" BACKEND=vulkan
expect_var LOOM_IMG "localhost/loom:vulkan-mesa${PIN_MESA}-${PIN_LOOM}-import" BACKEND=vulkan VARIANT=import
expect_var LOOM_IMG "registry.example/loom:rocm-${PIN_LOOM}" IMAGE_REGISTRY=registry.example
run_target loom 0
log_has "loom rocm builds its own Containerfile from its own context" "--file engines/loom/Containerfile.rocm engines/loom$"
log_has "loom rocm targets serve by default" "--target serve --tag localhost/loom:rocm-${PIN_LOOM}"
log_has "loom rocm build base is pinned by digest" "BUILD_IMAGE=registry.fedoraproject.org/fedora:45@sha256:"
log_has "loom rocm runtime base is pinned by digest" "RUNTIME_IMAGE=registry.fedoraproject.org/fedora-minimal:45@sha256:"
log_has "loom rocm passes wheel version and sha256" "LOOM_VERSION=${PIN_LOOM}.*LOOM_WHL_SHA256=[0-9a-f]\{64\}"
if grep -qE -- "rocm-build|rocm-runtime|GPU_TARGETS|MESA" "$PODMAN_LOG"; then fail "loom rocm needs no ROCm base, GPU target or Mesa arg"; else pass "loom rocm needs no ROCm base, GPU target or Mesa arg"; fi
run_target loom/import 0
log_has "loom/import targets import stage" "--target import --tag localhost/loom:rocm-${PIN_LOOM}-import"
run_target loom 0 BACKEND=vulkan
log_has "loom vulkan builds its own Containerfile from its own context" "--file engines/loom/Containerfile.vulkan engines/loom$"
log_has "loom vulkan targets serve by default" "--target serve --tag localhost/loom:vulkan-mesa${PIN_MESA}-${PIN_LOOM}"
log_has "loom vulkan passes the Mesa pin" "MESA_VERSION=${PIN_MESA}"
log_has "loom vulkan passes wheel version and sha256" "LOOM_VERSION=${PIN_LOOM}.*LOOM_WHL_SHA256=[0-9a-f]\{64\}"
if grep -qE -- "rocm-build|rocm-runtime|GPU_TARGETS" "$PODMAN_LOG"; then fail "loom vulkan needs no ROCm base or GPU target arg"; else pass "loom vulkan needs no ROCm base or GPU target arg"; fi
run_target loom/import 0 BACKEND=vulkan
log_has "loom/import vulkan targets import stage" "--target import --tag localhost/loom:vulkan-mesa${PIN_MESA}-${PIN_LOOM}-import"
run_target loom 2 BACKEND=cuda
out_has "loom refuses an unknown backend" "BACKEND must be one of"
run_target loom 2 VARIANT=bench
out_has "loom refuses an unknown variant" "LOOM_VARIANT must be serve or import"

echo "== Infinity on the torch-only image =="
expect_var INFINITY_IMG "localhost/infinity:${PIN_INFINITY}-rocm10.2.0-gfx1100-gfx1150-gfx1151-gfx1201"
expect_var INFINITY_IMG "registry.example/infinity:${PIN_INFINITY}-rocm10.2.0-gfx1201" IMAGE_REGISTRY=registry.example GPU_TARGETS=gfx1201
run_target infinity 0
log_has "infinity builds its own Containerfile from its own context" "--file engines/infinity/Containerfile.rocm engines/infinity$"
log_has "infinity builds on the torch-only image" "PYTORCH_IMAGE=localhost/pytorch:rocm10.2.0-gfx1100-gfx1150-gfx1151-gfx1201"
log_has "infinity uses --pull=never" "--pull=never"
log_has "infinity passes wheel version and sha256" "INFINITY_VERSION=${PIN_INFINITY}.*INFINITY_WHL_SHA256=[0-9a-f]\{64\}"
log_has "infinity pins transformers" "INFINITY_TRANSFORMERS=4.57.6"
PODMAN_FAIL="image exists" run_target infinity 2
out_has "infinity refuses to build without the torch-only image" "make pytorch"
run_target loom/run 2
out_has "loom/run requires MODEL" "MODEL=<path"
run_target loom/run 0 MODEL=inkling2 'EXTRA_ARGS=--pool_backing=fixed' 'PODMAN_RUN_ARGS=--ipc host'
log_has "loom/run rocm uses the shared ROCm flags" "--device /dev/kfd --device /dev/dri --group-add video --group-add render --security-opt seccomp=unconfined --security-opt label=disable"
log_has "loom/run rocm passes PODMAN_RUN_ARGS before the image" "--ipc host localhost/loom:rocm-${PIN_LOOM}"
log_has "loom/run rocm selects amdgpu device and model" "--device=amdgpu://0 --model=/models/inkling2 --listen=127.0.0.1:8090 --pool_backing=fixed"
run_target loom/run 0 BACKEND=vulkan MODEL=inkling2 MESA_CACHE="$tmp/mesa"
log_has "loom/run vulkan uses the render nodes only" "--device /dev/dri --group-add keep-groups --security-opt label=disable"
log_has "loom/run vulkan selects vulkan device" "--device=vulkan://0 --model=/models/inkling2 --listen=127.0.0.1:8090"
if grep -q -- "/dev/kfd" "$PODMAN_LOG"; then fail "loom/run vulkan has no /dev/kfd"; else pass "loom/run vulkan has no /dev/kfd"; fi
run_target loom-run 0 MODEL=inkling2
log_has "loom-run is an alias of loom/run" "--name loom-8090"

echo "== stable-diffusion.cpp (ROCm and Vulkan) =="
expect_var SDCPP_IMG localhost/sdcpp:rocm10.2.0-gfx1100-gfx1150-gfx1151-gfx1201-master
expect_var SDCPP_IMG localhost/sdcpp:rocm10.2.0-gfx1201-fork-sd.cpp-v1 GPU_TARGETS=gfx1201 SDCPP_REPO=fork/sd.cpp SDCPP_REF=v1
expect_var SDCPP_IMG "localhost/sdcpp:vulkan-mesa${PIN_MESA}-master" BACKEND=vulkan
run_target sdcpp 0 GPU_TARGETS=gfx1201 SDCPP_REF=deadbeef
log_has "sdcpp rocm builds from its own Containerfile and context" "--target serve --tag localhost/sdcpp:rocm10.2.0-gfx1201-deadbeef.*--file engines/sdcpp/Containerfile.rocm engines/sdcpp$"
log_has "sdcpp cachebust resolves a bare SHA to itself" "CACHEBUST=deadbeef"
log_has "sdcpp rocm labels short SHA unresolved" "SDCPP_COMMIT=unresolved"
log_has "sdcpp rocm uses --pull=never" "--pull=never"
run_target sdcpp 2 GPU_TARGETS=gfx1201 SDCPP_REF=--upload-pack=x
out_has "sdcpp rocm rejects ref starting with -" "must not start with"
GIT_OUT="$(printf '%s\trefs/heads/master' "$sha")" \
  run_target sdcpp 0 GPU_TARGETS=gfx1201 SDCPP_REF=master
log_has "sdcpp rocm passes resolved 40-char commit" "SDCPP_COMMIT=$sha"
run_target sdcpp 0 BACKEND=vulkan SDCPP_REF=$sha
log_has "sdcpp vulkan builds its own Containerfile from its own context" "--file engines/sdcpp/Containerfile.vulkan engines/sdcpp$"
log_has "sdcpp vulkan build base is pinned by digest" "BUILD_IMAGE=registry.fedoraproject.org/fedora:45@sha256:"
log_has "sdcpp vulkan runtime base is pinned by digest" "RUNTIME_IMAGE=registry.fedoraproject.org/fedora-minimal:45@sha256:"
log_has "sdcpp vulkan passes the Mesa pin" "MESA_VERSION=${PIN_MESA}"
log_has "sdcpp vulkan records full commit" "SDCPP_COMMIT=$sha"
if grep -q -- "rocm" "$PODMAN_LOG"; then fail "sdcpp vulkan needs no ROCm base or arg"; else pass "sdcpp vulkan needs no ROCm base or arg"; fi
run_target sdcpp/vulkan 0 SDCPP_REF=$sha
log_has "sdcpp/vulkan alias dispatches vulkan backend" "engines/sdcpp/Containerfile.vulkan"
run_target sdcpp 2 BACKEND=vulkan SDCPP_REF=master
out_has "sdcpp vulkan rejects an unresolved ref" "cannot resolve SDCPP_REF"
run_target sdcpp 0 BACKEND=vulkan SDCPP_REF=master ALLOW_UNRESOLVED=1
log_has "sdcpp ALLOW_UNRESOLVED labels image unresolved" "SDCPP_COMMIT=unresolved"
run_target sdcpp 2 BACKEND=vulkan SDCPP_REF=--upload-pack=x
out_has "sdcpp rejects ref starting with -" "must not start with"
GIT_OUT="$(printf '1111111111111111111111111111111111111111\trefs/tags/v1.0\n%s\trefs/tags/v1.0^{}' "$sha")" \
  run_target sdcpp 0 BACKEND=vulkan SDCPP_REF=v1.0
log_has "sdcpp peels annotated tag to its commit" "SDCPP_COMMIT=$sha"
run_target sdcpp 2 BACKEND=cuda
out_has "sdcpp rejects an unknown backend" "BACKEND must be one of"
run_target sdcpp/run 2
out_has "sdcpp/run requires MODEL" "MODEL=<path"
run_target sdcpp/run 0 MODEL=model.gguf 'EXTRA_ARGS=--steps 8' 'PODMAN_RUN_ARGS=--ipc host'
log_has "sdcpp/run rocm uses shared ROCm flags" "--device /dev/kfd --device /dev/dri --group-add video --group-add render --security-opt seccomp=unconfined --security-opt label=disable"
log_has "sdcpp/run rocm passes PODMAN_RUN_ARGS before image" "--ipc host localhost/sdcpp:rocm"
log_has "sdcpp/run rocm sets HIP_VISIBLE_DEVICES and EXTRA_ARGS" "HIP_VISIBLE_DEVICES=0.*-m /models/model.gguf --listen-ip 127.0.0.1 --listen-port 8090 --steps 8"
run_target sdcpp/run 0 BACKEND=vulkan MODEL=model.gguf MESA_CACHE="$tmp/mesa" SDCPP_IMG=registry.example/sdcpp:vk
log_has "sdcpp/run vulkan uses render nodes only and SDCPP_IMG override" "--device /dev/dri --group-add keep-groups --security-opt label=disable.*GGML_VK_VISIBLE_DEVICES=0.*registry.example/sdcpp:vk"
if grep -q -- "/dev/kfd" "$PODMAN_LOG"; then fail "sdcpp/run vulkan has no /dev/kfd"; else pass "sdcpp/run vulkan has no /dev/kfd"; fi
run_target sdcpp-run 0 MODEL=model.gguf
log_has "sdcpp-run is an alias of sdcpp/run" "--name sdcpp-master"

echo "== audio.cpp (ROCm and Vulkan) =="
expect_var AUDIOCPP_IMG localhost/audiocpp:rocm10.2.0-gfx1100-gfx1150-gfx1151-gfx1201-main
expect_var AUDIOCPP_IMG localhost/audiocpp:rocm10.2.0-gfx1201-fork-audio.cpp-v1 GPU_TARGETS=gfx1201 AUDIOCPP_REPO=fork/audio.cpp AUDIOCPP_REF=v1
expect_var AUDIOCPP_IMG "localhost/audiocpp:vulkan-mesa${PIN_MESA}-main" BACKEND=vulkan
run_target audiocpp 0 GPU_TARGETS=gfx1201 AUDIOCPP_REF=deadbeef
log_has "audiocpp rocm builds from its own Containerfile and context" "--target serve --tag localhost/audiocpp:rocm10.2.0-gfx1201-deadbeef.*--file engines/audiocpp/Containerfile.rocm engines/audiocpp$"
log_has "audiocpp cachebust resolves a bare SHA to itself" "CACHEBUST=deadbeef"
log_has "audiocpp rocm labels short SHA unresolved" "AUDIOCPP_COMMIT=unresolved"
log_has "audiocpp rocm uses --pull=never" "--pull=never"
log_has "audiocpp rocm passes default model set" "AUDIOCPP_MODEL_SET=full"
run_target audiocpp 2 GPU_TARGETS=gfx1201 AUDIOCPP_REF=--upload-pack=x
out_has "audiocpp rocm rejects ref starting with -" "must not start with"
GIT_OUT="$(printf '%s\trefs/heads/main' "$sha")" \
  run_target audiocpp 0 GPU_TARGETS=gfx1201 AUDIOCPP_REF=main
log_has "audiocpp rocm passes resolved 40-char commit" "AUDIOCPP_COMMIT=$sha"
run_target audiocpp 0 GPU_TARGETS=gfx1201 AUDIOCPP_REF=deadbeef 'PODMAN_BUILD_ARGS=--pull never'
log_has "PODMAN_BUILD_ARGS reaches the audiocpp ROCm build" "--pull never --file engines/audiocpp/Containerfile.rocm"
run_target audiocpp 0 BACKEND=vulkan AUDIOCPP_REF=$sha
log_has "audiocpp vulkan builds its own Containerfile from its own context" "--file engines/audiocpp/Containerfile.vulkan engines/audiocpp$"
log_has "audiocpp vulkan build base is pinned by digest" "BUILD_IMAGE=registry.fedoraproject.org/fedora:45@sha256:"
log_has "audiocpp vulkan runtime base is pinned by digest" "RUNTIME_IMAGE=registry.fedoraproject.org/fedora-minimal:45@sha256:"
log_has "audiocpp vulkan passes the Mesa pin" "MESA_VERSION=${PIN_MESA}"
log_has "audiocpp vulkan records full commit" "AUDIOCPP_COMMIT=$sha"
log_has "audiocpp vulkan passes default model set" "AUDIOCPP_MODEL_SET=full"
if grep -q -- "rocm" "$PODMAN_LOG"; then fail "audiocpp vulkan needs no ROCm base or arg"; else pass "audiocpp vulkan needs no ROCm base or arg"; fi
run_target audiocpp 0 BACKEND=vulkan AUDIOCPP_REF=$sha 'PODMAN_BUILD_ARGS=--pull never'
log_has "PODMAN_BUILD_ARGS reaches the audiocpp Vulkan build" "--pull never --file engines/audiocpp/Containerfile.vulkan"
run_target audiocpp/vulkan 0 AUDIOCPP_REF=$sha
log_has "audiocpp/vulkan alias dispatches vulkan backend" "engines/audiocpp/Containerfile.vulkan"
run_target audiocpp 2 BACKEND=vulkan AUDIOCPP_REF=main
out_has "audiocpp vulkan rejects an unresolved ref" "cannot resolve AUDIOCPP_REF"
run_target audiocpp 0 BACKEND=vulkan AUDIOCPP_REF=main ALLOW_UNRESOLVED=1
log_has "audiocpp ALLOW_UNRESOLVED labels image unresolved" "AUDIOCPP_COMMIT=unresolved"
run_target audiocpp 2 BACKEND=vulkan AUDIOCPP_REF=--upload-pack=x
out_has "audiocpp rejects ref starting with -" "must not start with"
GIT_OUT="$(printf '1111111111111111111111111111111111111111\trefs/tags/v1.0\n%s\trefs/tags/v1.0^{}' "$sha")" \
  run_target audiocpp 0 BACKEND=vulkan AUDIOCPP_REF=v1.0
log_has "audiocpp peels annotated tag to its commit" "AUDIOCPP_COMMIT=$sha"
run_target audiocpp 2 BACKEND=cuda
out_has "audiocpp rejects an unknown backend" "BACKEND must be one of"
run_target audiocpp/run 2
out_has "audiocpp/run requires MODEL or AUDIOCPP_CONFIG" "AUDIOCPP_CONFIG=<"
run_target audiocpp/run 2 MODEL=m.gguf
out_has "audiocpp/run requires AUDIOCPP_FAMILY with MODEL" "AUDIOCPP_FAMILY="
run_target audiocpp/run 0 MODEL=m.gguf AUDIOCPP_FAMILY=ace_music 'EXTRA_ARGS=--threads 4' 'PODMAN_RUN_ARGS=--ipc host'
log_has "audiocpp/run rocm uses shared ROCm flags" "--device /dev/kfd --device /dev/dri --group-add video --group-add render --security-opt seccomp=unconfined --security-opt label=disable"
log_has "audiocpp/run rocm passes PODMAN_RUN_ARGS before image" "--ipc host localhost/audiocpp:rocm"
log_has "audiocpp/run rocm sets HIP_VISIBLE_DEVICES and server args" "HIP_VISIBLE_DEVICES=0.*--backend hip --model /models/m.gguf --family ace_music --host 127.0.0.1 --port 8090 --threads 4"
run_target audiocpp/run 0 BACKEND=vulkan MODEL=m.gguf AUDIOCPP_FAMILY=ace_music MESA_CACHE="$tmp/mesa" AUDIOCPP_IMG=registry.example/audiocpp:vk
log_has "audiocpp/run vulkan uses render nodes only and AUDIOCPP_IMG override" "--device /dev/dri --group-add keep-groups --security-opt label=disable.*GGML_VK_VISIBLE_DEVICES=0.*registry.example/audiocpp:vk --backend vulkan --model /models/m.gguf --family ace_music"
if grep -q -- "/dev/kfd" "$PODMAN_LOG"; then fail "audiocpp/run vulkan has no /dev/kfd"; else pass "audiocpp/run vulkan has no /dev/kfd"; fi
run_target audiocpp/run 0 AUDIOCPP_CONFIG=server.json
log_has "audiocpp/run supports AUDIOCPP_CONFIG without MODEL or AUDIOCPP_FAMILY" "--backend hip --config /models/server.json --host 127.0.0.1 --port 8090"
run_target audiocpp 0 GPU_TARGETS=gfx1201 AUDIOCPP_REF=deadbeef 'AUDIOCPP_MODEL_SET=custom' 'AUDIOCPP_MODELS=ace_music;ace_step' 'AUDIOCPP_EXTRA_CMAKE_ARGS=-DGGML_HIP_NO_VMM=OFF'
log_has "audiocpp passes custom model list preserving semicolon" "AUDIOCPP_MODEL_SET=custom.*AUDIOCPP_MODELS=ace_music;ace_step"
log_has "audiocpp passes extra cmake args" "AUDIOCPP_EXTRA_CMAKE_ARGS=-DGGML_HIP_NO_VMM=OFF"
run_target audiocpp/run 0 BACKEND=vulkan AUDIOCPP_CONFIG=server.json MESA_CACHE="$tmp/mesa"
log_has "audiocpp/run vulkan supports AUDIOCPP_CONFIG" "--device /dev/dri --group-add keep-groups.*GGML_VK_VISIBLE_DEVICES=0.*--backend vulkan --config /models/server.json"
run_target audiocpp/run 2 BACKEND=cuda MODEL=m.gguf AUDIOCPP_FAMILY=ace_music
out_has "audiocpp/run rejects an unknown backend" "BACKEND must be one of"
run_target audiocpp-run 0 MODEL=m.gguf AUDIOCPP_FAMILY=ace_music
log_has "audiocpp-run is an alias of audiocpp/run" "--name audiocpp-main"

echo "== Diffusers (serve and video extension) on the torch-only image =="
expect_var DIFFUSERS_IMG "localhost/diffusers:${PIN_DIFFUSERS}-rocm10.2.0-gfx1100-gfx1150-gfx1151-gfx1201"
expect_var DIFFUSERS_IMG "localhost/diffusers:${PIN_DIFFUSERS}-rocm10.2.0-gfx1201-video" GPU_TARGETS=gfx1201 VARIANT=video
expect_var DIFFUSERS_IMG "registry.example/diffusers:${PIN_DIFFUSERS}-rocm10.2.0-gfx1201" IMAGE_REGISTRY=registry.example GPU_TARGETS=gfx1201
run_target diffusers 0
log_has "diffusers builds its own Containerfile from its own context" "--target serve --tag localhost/diffusers:${PIN_DIFFUSERS}-rocm10.2.0-gfx1100-gfx1150-gfx1151-gfx1201.*--file engines/diffusers/Containerfile.rocm engines/diffusers$"
log_has "diffusers builds on the torch-only image" "PYTORCH_IMAGE=localhost/pytorch:rocm10.2.0-gfx1100-gfx1150-gfx1151-gfx1201"
log_has "diffusers uses --pull=never" "--pull=never"
log_has "diffusers passes wheel version and sha256" "DIFFUSERS_VERSION=${PIN_DIFFUSERS}.*DIFFUSERS_WHL_SHA256=[0-9a-f]\{64\}"
run_target diffusers/video 0 GPU_TARGETS=gfx1201
log_has "diffusers/video targets video stage with -video tag" "--target video --tag localhost/diffusers:${PIN_DIFFUSERS}-rocm10.2.0-gfx1201-video"
log_has "diffusers/video uses --pull=never" "--pull=never"
run_target diffusers-video 0 GPU_TARGETS=gfx1201
log_has "diffusers-video aliases diffusers/video" "--target video --tag localhost/diffusers:${PIN_DIFFUSERS}-rocm10.2.0-gfx1201-video"
run_target diffusers 2 VARIANT=bench
out_has "diffusers refuses an unknown variant" "DIFFUSERS_VARIANT must be serve or video"
PODMAN_FAIL="image exists" run_target diffusers 2
out_has "diffusers refuses to build without the torch-only image" "make pytorch"
run_target diffusers/run 2
out_has "diffusers/run requires MODEL" "MODEL=<path"
run_target diffusers/run 0 VARIANT=video MODEL=wan2.2-ti2v-5b 'EXTRA_ARGS=--offload model'
log_has "diffusers/run uses shared ROCm flags and video tag" "--device /dev/kfd --device /dev/dri.*ROCR_VISIBLE_DEVICES=0.*localhost/diffusers:${PIN_DIFFUSERS}-rocm10.2.0-gfx1100-gfx1150-gfx1151-gfx1201-video --listen 127.0.0.1:8090 --model /models/wan2.2-ti2v-5b --offload model"

echo "== vLLM-Omni on the vLLM ROCm image =="
expect_var VLLM_OMNI_IMG "localhost/vllm-omni:${PIN_VLLM_OMNI}-rocm10.2.0-gfx1100-gfx1150-gfx1151-gfx1201"
expect_var VLLM_OMNI_IMG "registry.example/vllm-omni:${PIN_VLLM_OMNI}-rocm10.2.0-gfx1201" IMAGE_REGISTRY=registry.example GPU_TARGETS=gfx1201
run_target vllm-omni 0
log_has "vllm-omni builds its own Containerfile from its own context" "--target serve --tag localhost/vllm-omni:${PIN_VLLM_OMNI}-rocm10.2.0-gfx1100-gfx1150-gfx1151-gfx1201.*--file engines/vllm-omni/Containerfile.rocm engines/vllm-omni$"
log_has "vllm-omni builds on the vllm image" "VLLM_IMAGE=localhost/vllm:rocm10.2.0-gfx1100-gfx1150-gfx1151-gfx1201"
log_has "vllm-omni uses --pull=never" "--pull=never"
log_has "vllm-omni passes wheel version and sha256" "VLLM_OMNI_VERSION=${PIN_VLLM_OMNI}.*VLLM_OMNI_WHL_SHA256=[0-9a-f]\{64\}"
PODMAN_FAIL="image exists" run_target vllm-omni 2
out_has "vllm-omni refuses to build without the vllm image" "make vllm"
run_target vllm-omni/run 2
out_has "vllm-omni/run requires MODEL" "MODEL=<hf-model-or-path>"
run_target vllm-omni/run 0 MODEL=/models/wan2.2 'EXTRA_ARGS=--enforce-eager'
log_has "vllm-omni/run uses shared ROCm flags" "--device /dev/kfd --device /dev/dri.*ROCR_VISIBLE_DEVICES=0.*localhost/vllm-omni:${PIN_VLLM_OMNI}-rocm10.2.0-gfx1100-gfx1150-gfx1151-gfx1201 /models/wan2.2 --host 127.0.0.1 --port 8090 --enforce-eager"

echo "== Containerfiles carry no version pins =="
# Scratch and output directories are gitignored; walking them would fail the
# gate for a file the build never sees.
containers=$(find . \( -path ./.git -o -path ./therock -o -path ./dist -o -path ./.cache \
  -o -path ./sbom -o -path ./.agents -o -path ./bench-results \) -prune -o \
  -type f -name 'Containerfile*' -print | sort)
if [ -z "$containers" ]; then
  fail "no Containerfile found: the pin check would pass vacuously"
else
  pinned=$(printf '%s\n' "$containers" | xargs grep -nE '^ARG [A-Z_]+=.*(https?://|rocm[0-9]|[0-9]+\.[0-9]+\.[0-9])')
  if [ -n "$pinned" ]; then
    printf '%s\n' "$pinned"
    fail "pinned ARG defaults found (move them to versions/)"
  else
    pass "no pinned ARG defaults ($(printf '%s\n' "$containers" | wc -l | tr -d ' ') Containerfiles)"
  fi
fi

if [ "$fails" -ne 0 ]; then echo "$fails check(s) failed"; exit 1; fi
echo "all checks passed"
