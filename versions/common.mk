# versions/common.mk: vendor-neutral pins. The Fedora release every image builds
# on, the digest-pinned Fedora bases, and the Mesa build the Vulkan llama.cpp
# image installs. Included before versions/amd.mk, which derives from it.
#
# The Containerfiles carry no pin defaults of their own; the Makefile passes
# these values as build args. See AGENTS.md §3.12.

FEDORA_VERSION ?= 45

# --------------------------------------------------------------------------
# The Fedora bases every non-ROCm engine builds on (Vulkan llama.cpp and the
# NPU image), pinned by their multi-arch index digest. Mesa is pinned to one
# signed Koji build of the same Fedora release and recorded in the image tag
# and label: a Mesa mismatch can drop llama.cpp to the CPU without an error.
# MESA_VERSION may name any signed fc45 build, for example an updates-testing
# one, to build a newer-Mesa variant beside the default.
# --------------------------------------------------------------------------
FEDORA_BUILD_BASE   := registry.fedoraproject.org/fedora:45@sha256:6c31b01881a9df4df772618565cce0d229b7093a120b4d16d6ad809d29a13553
FEDORA_RUNTIME_BASE := registry.fedoraproject.org/fedora-minimal:45@sha256:f4ab353c61c58ac1a765bee4b7afa7d7ce2dc369e984108b7a57c637ce2fa124
MESA_VERSION        ?= 26.3.3-1.fc45
MESA_KOJI           := https://kojipkgs.fedoraproject.org/packages/mesa
# Short id of the Fedora 45 signing key; Koji serves signed RPMs under it.
MESA_SIGNING_KEY    := f577861e
