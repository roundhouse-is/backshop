#!/bin/sh
# Source patches applied to the Lucebox checkout before it is configured.
# Runs from the repository root inside the build stage (AGENTS.md section 5).
set -eu

# Blocker 1: the wavefront-size guard fires on the host pass of HIP translation
# units, where __AMDGCN_WAVEFRONT_SIZE__ defaults to 64. Gate it on the device pass.
f=server/src/flashprefill_kernels.hip.cu
sed -i \
    -e 's/^#if defined(__AMDGCN_WAVEFRONT_SIZE__) && (__AMDGCN_WAVEFRONT_SIZE__ != 32)$/#if defined(__HIP_DEVICE_COMPILE__) \&\& defined(__AMDGCN_WAVEFRONT_SIZE__) \&\& (__AMDGCN_WAVEFRONT_SIZE__ != 32)/' \
    -e '/^#elif !defined(__AMDGCN_WAVEFRONT_SIZE__) && defined(__AMDGCN_WAVEFRONT_SIZE) && (__AMDGCN_WAVEFRONT_SIZE != 32)$/,+1d' \
    "$f"
grep -q '__HIP_DEVICE_COMPILE__' "$f" || {
    echo "ERROR: wavefront-guard patch did not apply; upstream source changed, re-check the sed target." >&2
    exit 1
}
