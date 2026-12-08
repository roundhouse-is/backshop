#!/usr/bin/env bash
# Entry point for the root action.yml composite action: validates caller inputs,
# provisions ROCm bases if needed (pulling from INPUT_BASE_REGISTRY or falling
# back to rocm-fetch + bases), and builds the external recipe via make.
set -euo pipefail

ACTION_DIR="${ACTION_DIR:?ACTION_DIR is required}"
WORKSPACE_DIR="${GITHUB_WORKSPACE:-$(pwd)}"
PODMAN="${PODMAN:-podman}"

valid() {
  case "$2" in *$'\n'*|*$'\r'*) echo "invalid $1: multi-line value" >&2; exit 1 ;; esac
  [[ $2 =~ ^($3)$ ]] || { echo "invalid $1: '$2'" >&2; exit 1; }
}

[ -n "${INPUT_RECIPE:-}" ] || { echo "recipe input is required" >&2; exit 1; }
case "$INPUT_RECIPE" in -*) echo "invalid recipe: '$INPUT_RECIPE'" >&2; exit 1 ;; esac
[ -z "${INPUT_REF:-}" ] || valid ref "$INPUT_REF" '[A-Za-z0-9._/][A-Za-z0-9._/-]*'
[ -z "${INPUT_GPU_TARGETS:-}" ] || valid gpu-targets "$INPUT_GPU_TARGETS" 'gfx[0-9a-z]+(;gfx[0-9a-z]+)*'
[ -z "${INPUT_ROCM_VERSION:-}" ] || valid rocm-version "$INPUT_ROCM_VERSION" '[0-9][0-9A-Za-z.]*'
[ -z "${INPUT_IMAGE_REGISTRY:-}" ] || valid image-registry "$INPUT_IMAGE_REGISTRY" '[A-Za-z0-9._/-]+'
[ -z "${INPUT_BASE_REGISTRY:-}" ] || valid base-registry "$INPUT_BASE_REGISTRY" '[A-Za-z0-9._/-]+'
valid sbom "${INPUT_SBOM:-false}" 'true|false'
valid portable-tarball "${INPUT_PORTABLE_TARBALL:-false}" 'true|false'

case "$INPUT_RECIPE" in
  /*) recipe_abs="$INPUT_RECIPE" ;;
  *)  recipe_abs="$WORKSPACE_DIR/$INPUT_RECIPE" ;;
esac
test -f "$recipe_abs" || { echo "recipe not found: $recipe_abs" >&2; exit 1; }

make_args=(RECIPE="$recipe_abs")
[ -n "${INPUT_REF:-}" ] && make_args+=(REF="$INPUT_REF")
[ -n "${INPUT_GPU_TARGETS:-}" ] && make_args+=(GPU_TARGETS="$INPUT_GPU_TARGETS")
[ -n "${INPUT_ROCM_VERSION:-}" ] && make_args+=(ROCM_VERSION="$INPUT_ROCM_VERSION")
[ -n "${INPUT_IMAGE_REGISTRY:-}" ] && make_args+=(IMAGE_REGISTRY="$INPUT_IMAGE_REGISTRY")
[ "${INPUT_SBOM:-false}" = "true" ] && make_args+=(SBOM=1)

lineage=$(make -C "$ACTION_DIR" -s print-RECIPE_LINEAGE "${make_args[@]}")
backend=$(make -C "$ACTION_DIR" -s print-RECIPE_BACKEND "${make_args[@]}")
recipe_repo=$(make -C "$ACTION_DIR" -s print-RECIPE_REPO "${make_args[@]}")
recipe_ref=$(make -C "$ACTION_DIR" -s print-RECIPE_REF "${make_args[@]}")
recipe_targets=$(make -C "$ACTION_DIR" -s print-RECIPE_GPU_TARGETS "${make_args[@]}")

base_args=()
[ -n "${INPUT_ROCM_VERSION:-}" ] && base_args+=(ROCM_VERSION="$INPUT_ROCM_VERSION")
if [ -n "${INPUT_GPU_TARGETS:-}" ]; then
  base_args+=(GPU_TARGETS="$INPUT_GPU_TARGETS")
elif [ -n "$recipe_targets" ]; then
  base_args+=(GPU_TARGETS="$recipe_targets")
fi
[ -n "${INPUT_IMAGE_REGISTRY:-}" ] && base_args+=(IMAGE_REGISTRY="$INPUT_IMAGE_REGISTRY")

if [ "$lineage" = "vllm" ] || { [ "$lineage" = "llamacpp" ] && [ "${backend:-rocm}" != "vulkan" ]; }; then
  build_img=$(make -C "$ACTION_DIR" -s print-BUILD_IMAGE "${base_args[@]}")
  runtime_img=$(make -C "$ACTION_DIR" -s print-RUNTIME_IMAGE "${base_args[@]}")
  pulled=0
  if [ -n "${INPUT_BASE_REGISTRY:-}" ]; then
    build_src="${INPUT_BASE_REGISTRY}/$(basename "$build_img")"
    runtime_src="${INPUT_BASE_REGISTRY}/$(basename "$runtime_img")"
    if "$PODMAN" pull "$build_src" && "$PODMAN" pull "$runtime_src"; then
      [ "$build_src" = "$build_img" ] || "$PODMAN" tag "$build_src" "$build_img"
      [ "$runtime_src" = "$runtime_img" ] || "$PODMAN" tag "$runtime_src" "$runtime_img"
      pulled=1
    else
      echo ">> prebuilt bases not available in $INPUT_BASE_REGISTRY; falling back to rocm-fetch + bases"
    fi
  fi
  if [ "$pulled" = "0" ]; then
    make -C "$ACTION_DIR" rocm-fetch bases "${base_args[@]}"
    rm -f "$ACTION_DIR"/therock/dist/*.tar.gz
  fi
fi

make -C "$ACTION_DIR" recipe "${make_args[@]}"

effective_ref="${INPUT_REF:-$recipe_ref}"
if [ "$lineage" = "vllm" ]; then
  img=$(make -C "$ACTION_DIR" -s print-VLLM_IMG VLLM_REPO="$recipe_repo" VLLM_REF="$effective_ref" "${base_args[@]}")
else
  img=$(make -C "$ACTION_DIR" -s print-IMG BACKEND="${backend:-rocm}" LLAMACPP_REPO="$recipe_repo" REF="$effective_ref" "${base_args[@]}")
fi

if [ "${INPUT_PORTABLE_TARBALL:-false}" = "true" ] && [ "$lineage" = "llamacpp" ] && [ "${backend:-rocm}" != "vulkan" ]; then
  make -C "$ACTION_DIR" portable-tarball PORTABLE_SRC_IMG="$img" "${base_args[@]}"
fi

digest=$("$PODMAN" image inspect --format '{{.Digest}}' "$img" 2>/dev/null || true)

if [ -n "${GITHUB_OUTPUT:-}" ]; then
  {
    echo "image=$img"
    echo "digest=$digest"
    echo "sbom-dir=$ACTION_DIR/sbom"
    echo "dist-dir=$ACTION_DIR/dist"
  } >> "$GITHUB_OUTPUT"
fi
