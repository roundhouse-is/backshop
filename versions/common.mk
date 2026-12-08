# versions/common.mk: vendor-neutral pins. The Fedora release every image builds
# on, the digest-pinned Fedora bases, and the Mesa build the Vulkan llama.cpp
# image installs. Included before versions/amd.mk, which derives from it.
#
# The Containerfiles carry no pin defaults of their own; the Makefile passes
# these values as build args. See AGENTS.md §3.12.

FEDORA_VERSION ?= 44

# --------------------------------------------------------------------------
# The Fedora bases every non-ROCm engine builds on (Vulkan llama.cpp and the
# NPU image), pinned by their multi-arch index digest. Mesa is pinned to one
# signed Koji build of the same Fedora release and recorded in the image tag
# and label: a Mesa mismatch can drop llama.cpp to the CPU without an error.
# MESA_VERSION may name any signed fc44 build, for example an updates-testing
# one, to build a newer-Mesa variant beside the default.
# --------------------------------------------------------------------------
FEDORA_BUILD_BASE   := registry.fedoraproject.org/fedora:44@sha256:db99246427f7ed618f836363686e0aae7397821493e6cbf35f4edf06348b2683
FEDORA_RUNTIME_BASE := registry.fedoraproject.org/fedora-minimal:44@sha256:108dfab757516b16ffbb016466fc80a3e505d425bfedd884655090df4a22ee82
MESA_VERSION        ?= 26.2.7-1.fc44
MESA_KOJI           := https://kojipkgs.fedoraproject.org/packages/mesa
# Short id of the Fedora 44 signing key; Koji serves signed RPMs under it.
MESA_SIGNING_KEY    := 6d9f90a6
