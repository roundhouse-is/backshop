#!/bin/sh
# Install the de-vendored ROCm torch stack into the active venv, --no-deps.
# Only torch, torchvision and torchaudio are pinned (versions/amd.mk). triton and,
# on the go-forward line, the device wheels behind TORCH_DEVICE_EXTRAS (each
# target's wheel plus its family wheel) are resolved from torch's metadata.
# ROCm itself (rocm, rocm-sdk-*) is left out: torch loads it from the SDK base
# (AGENTS.md §3.6). Device wheels go last: reinstalling torch recreates torch/
# and drops their .kpack files (AGENTS.md §3.7).
# Extra arguments go to `uv pip install` (e.g. --reinstall).
set -eu
: "${TORCH_INDEX:?build through make}" "${TORCH_VERSION:?}" "${TORCHVISION_VERSION:?}" "${TORCHAUDIO_VERSION:?}"

pins=$(mktemp)
resolve() {
  uv pip compile --no-header --no-annotate \
    --index-url "$TORCH_INDEX" --extra-index-url https://pypi.org/simple \
    --index-strategy unsafe-best-match - <<EOF
torch${TORCH_DEVICE_EXTRAS:+[$TORCH_DEVICE_EXTRAS]}==$TORCH_VERSION
torchvision==$TORCHVISION_VERSION
torchaudio==$TORCHAUDIO_VERSION
EOF
}
resolve | grep -E '^(torch|torchvision|torchaudio|triton|pytorch-triton-rocm|amd-torch-device-[a-z0-9-]+)==' >"$pins"
echo "torch stack:"; sed 's/^/  /' "$pins"

install() {
  uv pip install --no-deps "$@" --index-url "$TORCH_INDEX" \
    --extra-index-url https://pypi.org/simple --index-strategy unsafe-best-match -r /dev/stdin
}
grep -v '^amd-torch-device-' "$pins" | install "$@"
if grep -q '^amd-torch-device-' "$pins"; then
  grep '^amd-torch-device-' "$pins" | install "$@"
fi
rm -f "$pins"

# torch's __init__ imports rocm_sdk only from this file; without it torch
# resolves ROCm from /opt/rocm via LD_LIBRARY_PATH (AGENTS.md §3.6).
find "$VIRTUAL_ENV" -path '*/torch/_rocm_init.py' -delete
