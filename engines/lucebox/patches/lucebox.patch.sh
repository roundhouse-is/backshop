#!/bin/sh
# Source patches applied to the Lucebox checkout before it is configured.
# Runs from the repository root inside the build stage (docs/adr/0005).
set -eu

# Legacy blocker 1: older commits lacked a __HIP_DEVICE_COMPILE__ guard on the
# wavefront-size check, breaking the host pass where __AMDGCN_WAVEFRONT_SIZE__
# defaults to 64. Upstream merged the guard; keep the sed fallback for older refs.
f=server/src/flashprefill_kernels.hip.cu
if grep -q '__HIP_DEVICE_COMPILE__' "$f"; then
    echo "wavefront guard already gated on __HIP_DEVICE_COMPILE__ upstream"
    exit 0
fi
sed -i \
    -e 's/^#if defined(__AMDGCN_WAVEFRONT_SIZE__) && (__AMDGCN_WAVEFRONT_SIZE__ != 32)$/#if defined(__HIP_DEVICE_COMPILE__) \&\& defined(__AMDGCN_WAVEFRONT_SIZE__) \&\& (__AMDGCN_WAVEFRONT_SIZE__ != 32)/' \
    -e '/^#elif !defined(__AMDGCN_WAVEFRONT_SIZE__) && defined(__AMDGCN_WAVEFRONT_SIZE) && (__AMDGCN_WAVEFRONT_SIZE != 32)$/,+1d' \
    "$f"
grep -q '__HIP_DEVICE_COMPILE__' "$f" || {
    echo "ERROR: wavefront-guard patch did not apply; upstream source changed, re-check the sed target." >&2
    exit 1
}
