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
FEDORA_BUILD_BASE   := registry.fedoraproject.org/fedora:45@sha256:6cda55b92dd85975f68361e6be124ba5e2ff87264ddfebd778ef0bf07931db2b
FEDORA_RUNTIME_BASE := registry.fedoraproject.org/fedora-minimal:45@sha256:ceaf68971cc12ddc47d910b5a92cc68e593835d01580d326dc56b386d7b17c69
MESA_VERSION        ?= 26.3.3-1.fc45
MESA_KOJI           := https://kojipkgs.fedoraproject.org/packages/mesa
# Short id of the Fedora 45 signing key; Koji serves signed RPMs under it.
MESA_SIGNING_KEY    := f577861e
