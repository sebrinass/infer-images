# Unified multi-stage Dockerfile for AI inference tools
#
# Components - each can be left out of the build via an INCLUDE_* build-arg
# (default 1 = included; the components marked "opt-in, OFF" default to 0):
#   llama.cpp (CUDA + Vulkan dual backend)  -> INCLUDE_LLAMA
#   audio.cpp (ON)                          -> INCLUDE_AUDIOCPP
#   llama-swap binary (image entrypoint)    -> INCLUDE_LLAMA_SWAP
#   vLLM (core, placeholder)                -> INCLUDE_VLLM
#   vLLM-Omni (placeholder)                 -> INCLUDE_VLLM_OMNI
#   SGLang (isolated venv, placeholder)     -> INCLUDE_SGLANG
#   Strata Qwen3.8-Flash-Next engine -> INCLUDE_STRATA
#   Strata Qwen4-35B-A3B (q4_lite)   -> INCLUDE_Q4LITE (default 1)
#   Tela (MiniMax-H3 / Ideogram 4.6 / upscalers) -> INCLUDE_TELA (default 1)
#   Strata NemoChonk-95B-A7B (Mistral 5 Nano) -> INCLUDE_NEMOCHONK (default 1)
#   Basalt-Ampere (Qwen4-35B-A3B, Mistral 5 Nano) -> INCLUDE_BASALT (opt-in, OFF)
#   stable-diffusion.cpp (opt-in, OFF)      -> INCLUDE_SD
#   Hindsight hs-decide-1-flash (opt-in,OFF)-> INCLUDE_HSDECIDE
#
# vLLM, vLLM-Omni and SGLang are PLACEHOLDERS as of 2026-12-18: the install
# code is kept ready in their own CUDA 13 stages (they do not serve the
# V100, so they stay on CUDA 13 exactly as before), but they are not part of
# the default image - no live
# config entry uses them and they are the two biggest components. They are
# installed in the SAME uv pip install as vLLM on purpose: splitting the
# install would let uv re-resolve shared deps (torch etc.) and break the
# carefully tuned torch/torchaudio pairing.
#
# Single unified image: CUDA-based runtime, llama.cpp compiled with both
# CUDA and Vulkan backends so the same binary works on NVIDIA, AMD and
# Intel GPUs. vLLM and SGLang run in isolated venvs (CUDA only).
#
# Usage:
#   docker buildx build -t infer-images:latest .
#   docker buildx build --build-arg INCLUDE_SGLANG=0 -t infer-images:latest .
#   docker buildx build --build-arg CMAKE_CUDA_ARCHITECTURES="86" -t infer-images:latest .
#
# Disabling a component keeps the image valid: the matching build stage only
# creates placeholder paths (empty /install/bin, empty venvs), so the runtime
# COPY --from lines never fail on missing files. Disabled components are
# reported as "disabled" in /versions.txt and skipped by build-image.sh
# verification.
#
# Each project has its own install script that handles cloning, building,
# and installing binaries. Build stages are independent for cache efficiency.
#
# Compressed image size with every component: ~11 GB. Biggest chunks:
# vLLM venv ~4.7 GB, SGLang venv ~3.8 GB, Strata ~1 GB.

# Component toggles (global scope). Every stage that uses a toggle
# re-declares it below, so a bare `docker buildx build` with no build-args
# still gets the default set (the opt-in components stay off).
ARG INCLUDE_LLAMA=1
# audio.cpp: ON by default again (2026-08-21): the voice models are wanted back.
# No live config entry invokes audiocpp_server / audiocpp_cli (TTS runs in the
# separate Qwen3-TTS container, ASR in the llama.cpp-served Qwen3-ASR-1.7B), so
# the component costs image size, not requests. Switch it off with INCLUDE_AUDIOCPP=0.
ARG INCLUDE_AUDIOCPP=1
ARG INCLUDE_LLAMA_SWAP=1
# vLLM and vLLM-Omni are placeholders (default 0): the install code below is
# ready for them in their own CUDA 13 stages (unchanged: they do not
# serve the V100), but they are not part of the default image. Opt in with
# INCLUDE_VLLM=1.
ARG INCLUDE_VLLM=0
ARG INCLUDE_VLLM_OMNI=0
# SGLang is a placeholder too (default 0), same as vLLM.
ARG INCLUDE_SGLANG=0
# Strata is three separable pieces, so a build can carry any one of them:
#   INCLUDE_STRATA_RUNTIME  the Python terminal server + components dir. Every
#                           strata shape needs it, engine or not.
#   STRATA_BUILD_ENGINE     the main engine binary (Qwen3.8-Flash-Next shape):
#                           cmake + ninja here, the slowest step in the image.
#                           Off = that shape is not shipped and ~20 min of CUDA
#                           compile is skipped; the terminal runtime stays.
#   INCLUDE_Q4LITE          Qwen4-35B-A3B's q4_lite shape, fetched as the signed
#                           release package (no compile). The FALLBACK: with the
#                           TP engine on (the default) this package is skipped,
#                           so one shape folder holds exactly one engine.
#   STRATA_BUILD_Q4LITE_TP  Qwen4-35B-A3B on the TP engine: the q4_lite shape
#                           COMPILED from the same source tree as the main
#                           engine (the main engine built for that geometry) and
#                           staged as qwen4-tp. It carries upstream's TP=2 path
#                           (v0.2.48+), which the released q4_lite package
#                           (built before that merge) does not have. Default on.
# INCLUDE_STRATA stays the master switch: 0 turns the runtime and every shape
# off with it.
ARG INCLUDE_STRATA=1
ARG INCLUDE_STRATA_RUNTIME=1
ARG STRATA_BUILD_ENGINE=0
# Qwen4-35B-A3B runs on the q4_lite geometry, a SECOND program beside the engine
# that engine/CMakeLists.txt does not build. Strata publishes that pair as a
# signed package and the build can fetch it instead of compiling a second
# geometry (~20 min of CUDA); but the released package is built before
# upstream's TP=2 merge, so the build compiles the shape itself
# (STRATA_BUILD_Q4LITE_TP) and this switch stays for a fallback run.
ARG INCLUDE_Q4LITE=1
ARG STRATA_BUILD_Q4LITE_TP=1
# NemoChonk-Nano-95B-A7B (Mistral 5 Nano) runs on the nemochonk geometry, a
# program of its own (strata-nemochonk) that the release ships as a signed
# package. Upstream's fetch-engines.py does not know that shape, so the image
# fetches it with its own fetch-nemochonk.py (same signed feed, same checks).
# ON by default: the official signed package for this CUDA major comes with the
# release. The switch stays for a release whose feed carries no nemochonk
# package for this CUDA major.
ARG INCLUDE_NEMOCHONK=1
# SD is opt-in: default 0 keeps the historical image contents (no SD).
ARG INCLUDE_SD=0
# Tela: a prebuilt release archive (no compile). It replaces stable-diffusion
# here, so the two are never both in the image.
ARG INCLUDE_TELA=1
ARG TELA_VERSION=latest
ARG TELA_CUDA=cu134
# hs-decide is opt-in: a 0.8B classifier for Hindsight's consolidation triage.
# No vLLM, no llama.cpp - see install-hsdecide.sh for why.
ARG INCLUDE_HSDECIDE=0
# Basalt-Ampere: the Ampere (sm_86) fork of the Basalt engine - a C++/CUDA
# engine plus a Python server that speaks the OpenAI and Anthropic APIs. It is
# a SECOND engine beside Strata, not a replacement: Strata serves the Qwen4
# TP shape, Basalt serves the same Qwen4-35B-A3B and the Mistral 5 Nano from
# their own .basalt packs (the weights stay OUT of the image - the user mounts
# them under /models like every other weight file).
#
# OFF by default: the engine is built only when it is asked for
# (--build-arg INCLUDE_BASALT=1). The two model switches say WHICH models the
# engine is compiled with, and each one also decides whether the matching
# llama-swap entry exists (a config entry that names a model the engine cannot
# serve would fail at start).
ARG INCLUDE_BASALT=0
# Qwen4-35B-A3B on Basalt (the upstream architecture id is qwen4exp).
ARG BASALT_QWEN4=0
# Mistral 5 Nano on Basalt (the upstream architecture id is mistral5).
ARG BASALT_MISTRAL5=0
# The Basalt-Ampere source to build. Empty = the newest GitHub release
# (releases/latest), resolved at build time; a tag, branch or commit pins it.
ARG BASALT_REF=""
# Builder base (CUDA devel + Vulkan SDK)
# A single builder image that carries both the CUDA toolchain and the
# Vulkan SDK, so llama.cpp can be compiled with GGML_CUDA + GGML_VULKAN
# enabled at the same time (dual backend).

FROM nvidia/cuda:13.5.1-devel-ubuntu24.04 AS builder-base

# 86 - sm_86 is the Tesla A2 pair, the only cards this image targets. The
# Tesla V100 (sm_70, Volta) is gone: CUDA 13 dropped Volta/Pascal/Maxwell, and
# keeping the V100 meant holding the whole image on CUDA 12.9, the last release
# that can still target sm_70. The install scripts turn this into 86-real plus
# 86-virtual, so the A2 pair gets real cubins and no PTX-only fallback.
ARG CMAKE_CUDA_ARCHITECTURES="86"
ENV DEBIAN_FRONTEND=noninteractive
ENV CMAKE_CUDA_ARCHITECTURES=${CMAKE_CUDA_ARCHITECTURES}
ENV CCACHE_DIR=/ccache
ENV CCACHE_MAXSIZE=2G
ENV PATH="/usr/lib/ccache:${PATH}"

# NCCL is pinned on purpose. The base image's apt pin resolves libnccl2 to
# the version that shipped with CUDA 13.5, while the UNVERSIONED libnccl-dev
# resolves to the newest one in the repo, whose strict dependency on
# libnccl2 then conflicts with the pinned runtime ("Unable to correct
# problems, you have held broken packages"). Both are pinned to the same
# version here, so runtime and headers always match. 2.32.7-1+cuda13.5 is
# the newest NCCL built for CUDA 13.5, so this pin cannot rot.
#
# One CUDA version across the whole image: the base images, the toolkit
# subset (cuda-nvcc-13-5 / cuda-driver-dev-13-5), NCCL and versions.txt all
# say CUDA 13.5, and the official Strata engine packages are the "cuda13"
# flavor - built against CUDA 13 major, so engine and runtime agree. Tela is
# the one exception: it ships as a prebuilt cu134 archive and runs on the
# driver, not on this runtime.
#
# Driver: under the CUDA 13.x minor-version compatibility rule an R580 driver
# runs the older CUDA 13.x applications; an R620-or-newer driver (what this box
# has) covers every 13.x feature.
#
# The 13.5.1 base image also HOLDS libnccl2/libnccl-dev, so moving them to
# the pinned version needs --allow-change-held-packages. Without it apt
# exits 100 with "Held packages were changed and -y was used without
# --allow-change-held-packages". The pinned NCCL itself only needs
# libc6/libgcc-s1/libstdc++6, so the upgrade is self-contained.
#
# ninja-build is for the generator-based builds: the Basalt engine configures
# with `cmake -G Ninja` and refuses to fall back to Makefiles.
#
RUN printf 'Acquire::Retries "3";\n' > /etc/apt/apt.conf.d/99retries && \
    apt-get update && apt-get install -y --no-install-recommends --allow-change-held-packages \
    build-essential cmake git python3 python3-pip libssl-dev \
    curl ca-certificates ccache make wget \
    ninja-build \
    gcc-14 g++-14 \
    libnccl2=2.32.7-1+cuda13.5 libnccl-dev=2.32.7-1+cuda13.5 \
    libvulkan-dev glslang-tools spirv-tools vulkan-validationlayers glslc \
    spirv-headers \
    && rm -rf /var/lib/apt/lists/*

# audio.cpp and llama.cpp builds require gcc-14
RUN update-alternatives --install /usr/bin/gcc gcc /usr/bin/gcc-14 100 \
    && update-alternatives --install /usr/bin/g++ g++ /usr/bin/g++-14 100

WORKDIR /build

# Build audio.cpp

FROM builder-base AS audiocpp-build
ARG AUDIOCPP_COMMIT_HASH=main
ARG INCLUDE_AUDIOCPP=1
COPY install-audiocpp.sh /build/
# NOTE: cache id is deliberately bumped (audiocpp-sel) after switching audio.cpp
# back to upstream 0xShug0/audio.cpp@main with AUDIOCPP_DEPLOYMENT_BUILD=ON, so a
# stale build/ dir from the old fork/backend cannot be reused.
RUN --mount=type=cache,id=ccache,target=/ccache \
    --mount=type=cache,id=audiocpp-sel,target=/src/audio.cpp/build \
    if [ "$INCLUDE_AUDIOCPP" = "1" ]; then \
        BACKEND=cuda bash /build/install-audiocpp.sh "${AUDIOCPP_COMMIT_HASH}"; \
    else \
        echo "INCLUDE_AUDIOCPP=0 -> skipping audio.cpp build"; \
        mkdir -p /install/bin /install/share/audiocpp/model_specs; \
    fi

# Build llama.cpp (dual backend: CUDA + Vulkan, slowest build)

FROM builder-base AS llama-build
ARG LLAMA_COMMIT_HASH=master
ARG INCLUDE_LLAMA=1
# hs-decide rides on this stage: its shim needs a SHARED-LIB llama.cpp built
# from the very source tree install-llama.sh clones here, so a second clone and
# a second CUDA toolchain setup would be pure waste.
ARG INCLUDE_HSDECIDE=0
ARG HSDECIDE_SHIM_REF=main
COPY install-llama.sh install-hsdecide-llamacpp.sh /build/
RUN --mount=type=cache,id=ccache,target=/ccache \
    --mount=type=cache,id=llama,target=/src/llama.cpp/build \
    --mount=type=cache,id=llama-shared,target=/src/llama.cpp/build-shared \
    if [ "$INCLUDE_LLAMA" = "1" ]; then \
        bash /build/install-llama.sh "${LLAMA_COMMIT_HASH}"; \
    else \
        echo "INCLUDE_LLAMA=0 -> skipping llama.cpp build"; \
        mkdir -p /install/bin; \
    fi && \
    if [ "$INCLUDE_HSDECIDE" = "1" ]; then \
        bash /build/install-hsdecide-llamacpp.sh "${HSDECIDE_SHIM_REF}"; \
    else \
        echo "INCLUDE_HSDECIDE=0 -> skipping the hs-decide llama.cpp shim"; \
        mkdir -p /install/hsdecide/lib; \
    fi

# Download llama-swap release binary

FROM builder-base AS llama-swap-download
ARG LS_VERSION=latest
ARG INCLUDE_LLAMA_SWAP=1
COPY install-llama-swap.sh /build/
RUN if [ "$INCLUDE_LLAMA_SWAP" = "1" ]; then \
        bash /build/install-llama-swap.sh "${LS_VERSION}"; \
    else \
        echo "INCLUDE_LLAMA_SWAP=0 -> skipping llama-swap download"; \
        mkdir -p /install/bin && echo "disabled" > /install/llama-swap-version; \
    fi

# Install vLLM (CUDA only)
#
# Uses prebuilt wheels via uv — no source compilation needed.
# vLLM's kernels are precompiled; sm_86 (Ampere) is covered by default wheels.

FROM nvidia/cuda:13.5.1-runtime-ubuntu24.04 AS vllm-build

ENV DEBIAN_FRONTEND=noninteractive
# Placeholder (not built by default): the install below is ready for a
# manual run with INCLUDE_VLLM=1.
ARG INCLUDE_VLLM=0
ARG INCLUDE_VLLM_OMNI=0

# gcc + python3.12-dev are required for Triton JIT kernel compilation at
# runtime (e.g. cuda_utils.cu needs Python.h; triton needs a C compiler).
RUN printf 'Acquire::Retries "3";\n' > /etc/apt/apt.conf.d/99retries && \
    apt-get update && apt-get install -y --no-install-recommends \
    python3.12 python3.12-venv python3.12-dev python3-pip \
    gcc curl ca-certificates \
    espeak-ng ffmpeg \
    && rm -rf /var/lib/apt/lists/*

RUN pip install --break-system-packages uv

RUN uv venv /opt/vllm-venv --python 3.12 --seed
ENV PATH="/opt/vllm-venv/bin:${PATH}"
ENV CUDA_HOME="/usr/local/cuda"

# vLLM / vLLM-Omni versions are injected as build-args by build-image.sh,
# which resolves the latest version from PyPI at build time. Pinning the
# version string (instead of a bare `vllm`) forces BuildKit to re-run this
# layer whenever the version changes, avoiding stale registry-cache hits.
ARG VLLM_VERSION=latest
ARG VLLM_OMNI_VERSION=latest
# VLLM_NIGHTLY=1 installs vLLM from wheels.vllm.ai/nightly (wheels built from
# vLLM's main branch; those are never published on PyPI). The default variant
# of that index is the CUDA 13 build, so the torch index moves to cu130.
ARG VLLM_NIGHTLY=0

# Install vLLM (+ optional vLLM-Omni) with the CUDA PyTorch wheel.
#
# All packages are installed in a single uv pip install so uv resolves all
# constraints together, avoiding conflicts that arise when installing them
# separately (the second install can upgrade/downgrade shared deps).
#
# vLLM 0.27+ pins torch==2.13.0 AND torchaudio==2.11.0.  The PyPI torch 2.13.0
# wheel is a cu13 build, but torchaudio 2.11.0 only ships as a CUDA 12 build;
# NOTE: the CUDA 13.x torch pairing below was solved for cu130/cu126. The base is
# now 13.5.1, so if vLLM is ever turned on (INCLUDE_VLLM=1, off by default) the
# torch/torchaudio pair has to be re-solved against the cu135 index before it
# can be trusted. vLLM and SGLang are placeholders in this image, so nothing in
# the default build touches this path.
# installing both from PyPI makes torchaudio's _check_cuda_version() fail
# ("PyTorch has CUDA 13.0 whereas TorchAudio has 12.8").  The matching pair
# exists on the cu126 index as torch==2.13.0+cu126 / torchaudio==2.11.0+cu126
# (both CUDA 12.6).  Pointing --extra-index-url at cu126 + unsafe-best-match
# makes uv prefer those local builds for torch/torchaudio/torchvision/torchcodec
# while still resolving torchcodec>=0.14 and flashinfer correctly.
#
# --torch-backend=auto must NOT be used: uv reads CUDA_HOME and can fall back
# to a CPU-only torch build, which breaks `import vllm`.
#
# vllm-omni is opt-in (INCLUDE_VLLM_OMNI). It is appended to the SAME install
# via `set --` (the RUN shell is /bin/sh, no arrays) so dependency resolution
# stays in one pass.
#
# INCLUDE_VLLM=0 leaves an empty (but valid) venv behind, so the runtime
# COPY --from below stays a no-op instead of failing.
RUN --mount=type=cache,target=/root/.cache/uv \
    if [ "$INCLUDE_VLLM" = "1" ]; then \
        set -- "vllm==${VLLM_VERSION}"; \
        if [ "$INCLUDE_VLLM_OMNI" = "1" ]; then \
            set -- "$@" "vllm-omni==${VLLM_OMNI_VERSION}"; \
        fi; \
        if [ "$VLLM_NIGHTLY" = "1" ]; then \
            echo "installing vLLM ${VLLM_VERSION} from the nightly index (cu130)"; \
            uv pip install "$@" \
                --extra-index-url https://wheels.vllm.ai/nightly \
                --extra-index-url https://download.pytorch.org/whl/cu130 \
                --index-strategy unsafe-best-match \
            || { echo "WARN: the vLLM nightly install failed - falling back to the stable PyPI wheel"; \
                 uv pip install "$@" \
                    --extra-index-url https://download.pytorch.org/whl/cu126 \
                    --index-strategy unsafe-best-match; }; \
        else \
            uv pip install "$@" \
                --extra-index-url https://download.pytorch.org/whl/cu126 \
                --index-strategy unsafe-best-match; \
        fi; \
    else \
        echo "INCLUDE_VLLM=0 -> skipping vLLM install (empty venv placeholder)"; \
    fi

# Install SGLang (CUDA only, separate venv)
#
# SGLang is kept in its own venv because its torch/numba pins conflict with
# vLLM's (vLLM 0.27 needs torch==2.13.0 + numba==0.65.0, SGLang 0.5.17 needs
# torch==2.11.0 + numba==0.65.1).  Isolated venvs let both coexist.
#
# SGLANG_VERSION is injected as a build-arg by build-image.sh, resolved to the
# latest PyPI release at build time (same "not locked" pattern as vLLM), so a
# new upstream release automatically triggers a rebuild.

FROM nvidia/cuda:13.5.1-runtime-ubuntu24.04 AS sglang-build

ENV DEBIAN_FRONTEND=noninteractive
ARG INCLUDE_SGLANG=0

RUN printf 'Acquire::Retries "3";\n' > /etc/apt/apt.conf.d/99retries && \
    apt-get update && apt-get install -y --no-install-recommends \
    python3.12 python3.12-venv python3.12-dev python3-pip \
    gcc curl ca-certificates \
    && rm -rf /var/lib/apt/lists/*

RUN pip install --break-system-packages uv

RUN uv venv /opt/sglang-venv --python 3.12 --seed
ENV PATH="/opt/sglang-venv/bin:${PATH}"
ENV CUDA_HOME="/usr/local/cuda"

ARG SGLANG_VERSION=latest

# SGLang is installed from the default PyPI index only. SGLang 0.5.x pins
# torch/torchaudio/torchcodec and needs cuda-python>=13.0, matching the
# CUDA 13 torch family (torch 2.11.0 + torchvision 0.26.0) that plain PyPI
# ships. Pointing at the cu126 extra index would pull a CUDA 12.6 torchvision
# while torch stays CUDA 13 -> RuntimeError at import (torchvision
# _check_cuda_version). Keeping sglang unpinned follows the same "not locked"
# pattern as vllm: a new upstream release automatically triggers a rebuild.
#
# INCLUDE_SGLANG=0 leaves an empty (but valid) venv behind (see vllm-build).
RUN --mount=type=cache,target=/root/.cache/uv \
    if [ "$INCLUDE_SGLANG" = "1" ]; then \
        uv pip install --prerelease=allow "sglang==${SGLANG_VERSION}"; \
    else \
        echo "INCLUDE_SGLANG=0 -> skipping SGLang install (empty venv placeholder)"; \
    fi

# Build Strata: native C++/CUDA Qwen engine (sm_86: the Tesla A2 pair) + the
# Python venv. Two engines come out of the same source tree: the flash_next
# one (strata) and the q4_lite one for Qwen4-35B-A3B (qwen4-tp, carrying
# upstream's 2-GPU TP=2 path).
# No torch, no CUDA pip wheels - the engine links this image's CUDA libs, so
# the image delta is ~1 GB (vs ~30 GB for the SGLang venv). Compiled here like
# llama.cpp; the runtime only executes the binary.
FROM builder-base AS strata-build
# Deliberately not pinned: build-image.sh resolves the newest Strata release tag
# and passes the commit hash here. "latest" only covers a direct `docker build`,
# where install-strata.sh resolves it to the current release itself.
ARG STRATA_COMMIT_HASH=latest
# The release tag STRATA_COMMIT_HASH was resolved from, when build-image.sh knew
# it ("" for a raw commit): the q4_lite package is a release asset, so staging it
# needs the tag, not the hash. Empty only for a direct `docker build` or a caller
# that pinned a commit - install-strata.sh then stops if it has to stage q4_lite.
ARG STRATA_RELEASE_TAG=""
ARG INCLUDE_STRATA=1
ARG INCLUDE_STRATA_RUNTIME=1
ARG STRATA_BUILD_ENGINE=0
ARG INCLUDE_Q4LITE=1
ARG STRATA_BUILD_Q4LITE_TP=1
ARG INCLUDE_NEMOCHONK=1
ARG STRATA_BUILD_VISION=1
# The picture reader with the CUDA kernels (the GPU reader): Strata's own release
# packages ship it that way. The CPU-only build stays beside it, so a run config
# can pick either (the "vision" section of the run config names the program).
ARG STRATA_BUILD_VISION_CUDA=1
ARG STRATA_BUILD_SPLIT=0
COPY install-strata.sh fetch-nemochonk.py /build/
# INCLUDE_STRATA=0 skips the apt deps + the whole build and only creates the
# placeholder paths the runtime COPY needs.
RUN if [ "$INCLUDE_STRATA" = "1" ] && { [ "$INCLUDE_STRATA_RUNTIME" = "1" ] || [ "$STRATA_BUILD_ENGINE" = "1" ] || [ "$INCLUDE_Q4LITE" = "1" ] || [ "$INCLUDE_NEMOCHONK" = "1" ]; }; then \
        apt-get update && apt-get install -y --no-install-recommends --allow-change-held-packages \
            python3.12-venv unzip \
            && rm -rf /var/lib/apt/lists/* \
            && STRATA_BUILD_VISION="${STRATA_BUILD_VISION}" STRATA_BUILD_VISION_CUDA="${STRATA_BUILD_VISION_CUDA}" \
               STRATA_BUILD_SPLIT="${STRATA_BUILD_SPLIT}" \
               STRATA_BUILD_ENGINE="${STRATA_BUILD_ENGINE}" STRATA_BUILD_RUNTIME="${INCLUDE_STRATA_RUNTIME}" \
               STRATA_BUILD_Q4LITE="${INCLUDE_Q4LITE}" \
               STRATA_BUILD_Q4LITE_TP="${STRATA_BUILD_Q4LITE_TP}" \
               STRATA_BUILD_NEMOCHONK="${INCLUDE_NEMOCHONK}" \
               bash /build/install-strata.sh "${STRATA_COMMIT_HASH}" "${STRATA_RELEASE_TAG}"; \
    else \
        echo "Strata off (INCLUDE_STRATA=0 or no runtime/engine/q4_lite/nemochonk requested)"; \
        mkdir -p /install/strata/terminal/.venv/bin; \
    fi

# Build Basalt-Ampere: the Ampere (sm_86) fork of the Basalt engine, compiled
# from source here and staged as the tree the engine expects at run time.
#
# Why a source build and not the release archive: the archive ships no .venv
# (the user runs `uv sync` in the unpacked folder), while this image ships a
# ready-to-run server. Building here lets the venv be made with the SYSTEM
# python3 of this ubuntu24.04 base, which is what the runtime stage has -
# the same rule upstream's own Dockerfile follows.
#
# The compile needs no GPU: the engine is built for sm_86 with no device
# present and nothing runs CUDA during the build.
FROM builder-base AS basalt-build
ARG INCLUDE_BASALT=0
ARG BASALT_QWEN4=0
ARG BASALT_MISTRAL5=0
# The ref to build. Empty = the newest GitHub release, resolved by
# install-basalt.sh at build time (a tag, branch or commit pins it).
ARG BASALT_REF=""
COPY install-basalt.sh /build/
# INCLUDE_BASALT=0 skips the whole build and only creates the placeholder
# paths the runtime COPY needs, so the image stays valid without the engine.
RUN if [ "$INCLUDE_BASALT" = "1" ]; then \
        BASALT_QWEN4="${BASALT_QWEN4}" \
        BASALT_MISTRAL5="${BASALT_MISTRAL5}" \
        BASALT_ARCH="${CMAKE_CUDA_ARCHITECTURES:-86}" \
        bash /build/install-basalt.sh "${BASALT_REF}"; \
    else \
        echo "Basalt off (INCLUDE_BASALT=0)"; \
        mkdir -p /install/basalt/bin /install/basalt/serve /install/basalt/tools /install/basalt/data; \
    fi

# Build stable-diffusion.cpp (opt-in via INCLUDE_SD=1, default off).
# Same recipe as install-sd.sh: CUDA build, binaries to /install/bin, shared
# libs to /install/lib (runtime needs ldconfig, done in the strata RUN below).

FROM builder-base AS sd-build
ARG SD_COMMIT_HASH=master
ARG INCLUDE_SD=0
COPY install-sd.sh /build/
RUN if [ "$INCLUDE_SD" = "1" ]; then \
        BACKEND=cuda bash /build/install-sd.sh "${SD_COMMIT_HASH}"; \
    else \
        echo "INCLUDE_SD=0 -> skipping stable-diffusion.cpp build"; \
        mkdir -p /install/bin /install/lib; \
    fi

# Fetch hs-decide-1-flash: Hindsight's 0.8B decision model. It answers typed
# questions (choice / score / noul) from a single forward pass and never emits
# text, so there is no decode loop to schedule -> no vLLM, no llama.cpp. This
# stage only vendors the serving package (prompt rendering + logit scoring);
# the forward pass is llama.cpp's, via the ctypes shim built in llama-build.
# The 1.5 GB weights stay out of the image and mount at runtime like the rest.

# Tela: a prebuilt release archive, downloaded and verified (no compile). Its own
# stage, so the image can carry the program without the CUDA toolchain.
FROM builder-base AS tela-download
ARG INCLUDE_TELA=1
ARG TELA_VERSION=latest
ARG TELA_CUDA=cu134
COPY install-tela.sh /build/
RUN if [ "$INCLUDE_TELA" = "1" ]; then \
        bash /build/install-tela.sh "$TELA_VERSION"; \
    else \
        echo "Tela off (INCLUDE_TELA=0)"; \
        mkdir -p /install/tela; \
    fi
FROM ubuntu:24.04 AS hsdecide-build
ARG INCLUDE_HSDECIDE=0
COPY install-hsdecide.sh /build/
RUN printf 'Acquire::Retries "3";\n' > /etc/apt/apt.conf.d/99retries && \
    apt-get update && apt-get install -y --no-install-recommends \
        python3.12 python3.12-venv python3-pip ca-certificates \
    && rm -rf /var/lib/apt/lists/* \
    && if [ "$INCLUDE_HSDECIDE" = "1" ]; then \
           bash /build/install-hsdecide.sh; \
       else \
           echo "INCLUDE_HSDECIDE=0 -> skipping hs-decide (empty placeholders)"; \
           mkdir -p /opt/hsdecide-src; \
           printf '#!/bin/sh\nexit 1\n' > /usr/local/bin/hs-decide-serve; \
           chmod 755 /usr/local/bin/hs-decide-serve; \
       fi

# Runtime

FROM nvidia/cuda:13.5.1-runtime-ubuntu24.04 AS runtime

ENV DEBIAN_FRONTEND=noninteractive
ENV LD_LIBRARY_PATH="/usr/local/cuda/lib64:${LD_LIBRARY_PATH}"
ENV PATH="/usr/local/cuda/bin:/usr/local/bin:${PATH}"

# Component toggles (re-declared from the global scope) + version tracking
# args. Used by the conditional installs, the config post-processing and
# /versions.txt below. Also exported as ENV so apply-config-toggles.py can
# read them (and `docker inspect` shows what the image was built with).
ARG INCLUDE_LLAMA=1
ARG INCLUDE_AUDIOCPP=1
ARG INCLUDE_LLAMA_SWAP=1
ARG INCLUDE_VLLM=0
ARG INCLUDE_VLLM_OMNI=0
ARG INCLUDE_SGLANG=0
ARG INCLUDE_STRATA=1
ARG STRATA_BUILD_ENGINE=0
ARG INCLUDE_Q4LITE=1
ARG STRATA_BUILD_Q4LITE_TP=1
ARG INCLUDE_NEMOCHONK=1
ARG INCLUDE_SD=0
ARG INCLUDE_TELA=1
ARG TELA_VERSION=latest
ARG TELA_CUDA=cu134
ARG INCLUDE_HSDECIDE=0
# Basalt (re-declared from the global scope, like every other toggle here):
# the runtime COPY, the launcher, the config files and /versions.txt all
# follow these.
ARG INCLUDE_BASALT=0
ARG BASALT_QWEN4=0
ARG BASALT_MISTRAL5=0
ARG BASALT_REF=""
ENV INCLUDE_LLAMA=${INCLUDE_LLAMA} \
    INCLUDE_AUDIOCPP=${INCLUDE_AUDIOCPP} \
    INCLUDE_LLAMA_SWAP=${INCLUDE_LLAMA_SWAP} \
    INCLUDE_VLLM=${INCLUDE_VLLM} \
    INCLUDE_VLLM_OMNI=${INCLUDE_VLLM_OMNI} \
    INCLUDE_SGLANG=${INCLUDE_SGLANG} \
    INCLUDE_STRATA=${INCLUDE_STRATA} \
    INCLUDE_Q4LITE=${INCLUDE_Q4LITE} \
    STRATA_BUILD_Q4LITE_TP=${STRATA_BUILD_Q4LITE_TP} \
    INCLUDE_NEMOCHONK=${INCLUDE_NEMOCHONK} \
    INCLUDE_SD=${INCLUDE_SD} \
    INCLUDE_HSDECIDE=${INCLUDE_HSDECIDE} \
    INCLUDE_BASALT=${INCLUDE_BASALT} \
    BASALT_QWEN4=${BASALT_QWEN4} \
    BASALT_MISTRAL5=${BASALT_MISTRAL5}
ARG LLAMA_COMMIT_HASH=unknown
ARG AUDIOCPP_COMMIT_HASH=unknown
ARG STRATA_COMMIT_HASH=unknown
ARG SD_COMMIT_HASH=master
ARG RUN_UID=0

# System packages + NVIDIA CUDA toolchain, in ONE apt RUN (used to be four
# separate apt-get update rounds).
#
# libvulkan1 = Vulkan loader; mesa-vulkan-drivers = Intel (ANV) + AMD (RADV)
# user-space Vulkan drivers, so the same llama.cpp dual-backend binary can
# use the Intel iGPU via /dev/dri in addition to NVIDIA via CUDA. Ships
# /usr/share/vulkan/icd.d/intel_icd.json alongside the NVIDIA ICD.
#
# The runtime only owns Intel iGPUs, so the AMD (RADV) user-space driver and
# its ICD manifest are removed to slim the image. Intel (ANV) + lavapipe
# (software) are kept.
#
# CUDA compiler toolchain (nvcc) for FlashInfer JIT
# vLLM's fp8 KV cache (--kv-cache-dtype fp8) relies on FlashInfer, which
# JIT-compiles CUDA kernels at runtime.  That needs nvcc + CUDA headers,
# which the runtime image does not ship.  Add NVIDIA's CUDA apt repo and
# install the CUDA 13.5 toolkit subset (the base image is 13.5.1, so the
# packages must match it - a 13-0 toolkit here would mix runtimes).
#   cuda-nvcc-13-5 pulls in cuda-cudart-dev-13-5, libnvvm-13-5,
#   cuda-cudart-13-5 and cuda-nvptxcompiler-13-5 automatically; cuda-driver-dev
#   provides cuda.h for FlashInfer JIT compilation.
#   The base image already ships libcudart.so.13, which vLLM's pinned
#   torchaudio needs at import time.  The CUDA 13.x package suffixes are
#   per-minor (13-0, 13-1, ... 13-5); they do not mix. This image is on
#   13-5, so the runtime toolkit, the base images and NCCL all agree.
RUN printf 'Acquire::Retries "3";\n' > /etc/apt/apt.conf.d/99retries && \
    apt-get update && apt-get install -y --no-install-recommends --allow-change-held-packages \
    libgomp1 python3 python3.12-dev python3.12-venv gcc curl ca-certificates ffmpeg \
    libvulkan1 mesa-vulkan-drivers \
    python3-numpy python3-sentencepiece python3-pip \
    espeak-ng \
    && rm -f /usr/lib/x86_64-linux-gnu/libvulkan_radeon.so \
    && rm -f /usr/share/vulkan/icd.d/radeon_icd.json \
    && rm -rf /var/lib/apt/lists/* \
    && apt-get update \
    && apt-get install -y --no-install-recommends --allow-change-held-packages cuda-nvcc-13-5 cuda-driver-dev-13-5 \
    && if [ "$INCLUDE_STRATA" = "1" ]; then \
           apt-get install -y --no-install-recommends libatomic1; \
       fi \
    && rm -rf /var/lib/apt/lists/*

# CUDA stub drivers for container compatibility
COPY --from=builder-base /usr/local/cuda/lib64/stubs/libcuda.so /usr/local/cuda/lib64/stubs/libcuda.so
COPY --from=builder-base /usr/local/cuda/lib64/stubs/libcuda.so /usr/local/cuda/lib64/stubs/libcuda.so.1

# NCCL library (built against libnccl-dev in builder, need it at runtime)
COPY --from=builder-base /usr/lib/x86_64-linux-gnu/libnccl.so.2 /usr/lib/x86_64-linux-gnu/libnccl.so.2

# Create non-root user when RUN_UID != 0
RUN if [ "$RUN_UID" != "0" ]; then \
      groupadd --system --gid $RUN_UID llama-swap && \
      useradd --system --uid $RUN_UID --gid $RUN_UID \
        --home /app --shell /sbin/nologin llama-swap; \
    fi && \
    mkdir -p /etc/llama-swap/config && \
    chown -R ${RUN_UID}:${RUN_UID} /etc/llama-swap

WORKDIR /app

# Copy audio.cpp binaries + the model_specs catalog too, so audiocpp_cli/server
# can resolve model contracts from disk (the runtime searches for
# model_specs/<family>.json), independent of the deployment-build embedded
# fallback.
# Directory-CONTENTS copy (trailing slash): a disabled stage leaves
# /install/bin empty, which copies nothing instead of failing on the missing
# per-file sources.
COPY --from=audiocpp-build /install/bin/ /usr/local/bin/
COPY --from=audiocpp-build /install/share/audiocpp/ /usr/local/share/audiocpp/

# Copy llama.cpp binaries (statically linked, CUDA + Vulkan dual backend)
COPY --from=llama-build /install/bin/ /usr/local/bin/

# Install uv
RUN pip install uv --break-system-packages

# Copy llama-swap binary
COPY --from=llama-swap-download /install/bin/ /usr/local/bin/
COPY --from=llama-swap-download /install/llama-swap-version /tmp/

# Copy vLLM + vLLM-Omni venv (empty placeholder venv when INCLUDE_VLLM=0)
COPY --from=vllm-build /opt/vllm-venv /opt/vllm-venv
ENV PATH="/opt/vllm-venv/bin:${PATH}"
ENV CUDA_HOME="/usr/local/cuda"

# Copy SGLang venv (empty placeholder venv when INCLUDE_SGLANG=0)
COPY --from=sglang-build /opt/sglang-venv /opt/sglang-venv

# SGLang's flashinfer JIT-compiles kernels at runtime (e.g. the sampling
# kernel) and needs CUDA's full curand headers.  /usr/local/cuda/include/
# ships only a trimmed set.  The pip nvidia packages bundle the complete
# curand*.h, in two possible layouts: the monolithic nvidia-cu13 package
# (nvidia/cu13/include, what SGLang pulls) or the split nvidia-curand
# package (nvidia/curand/include, what vLLM 0.33 pulls).  Try both venvs
# and both layouts so a vLLM-only build still gets the headers.
# Guarded: if the path is absent (package-layout change) skip rather than fail.
RUN mkdir -p /usr/local/cuda/include && \
    for venv in /opt/vllm-venv /opt/sglang-venv; do \
        for sub in nvidia/cu13/include nvidia/curand/include; do \
            if [ -d "$venv/lib/python3.12/site-packages/$sub" ]; then \
                cp "$venv/lib/python3.12/site-packages/$sub/curand"*.h \
                   /usr/local/cuda/include/ 2>/dev/null || true; \
            fi; \
        done; \
    done && \
    echo "curand headers: $(ls /usr/local/cuda/include/curand*.h 2>/dev/null | wc -l)"

# Copy Strata (engine + venv + serve tree) built for sm_86, plus the one-time
# model-prep helper. The engine links this image's CUDA libs; libatomic1 is
# the only runtime lib the base image lacks (installed above when
# INCLUDE_STRATA=1). ldconfig picks up the freshly copied libnccl/stub/SD libs.
COPY --from=strata-build /install/strata /opt/strata
COPY strata-first-setup.sh /opt/strata/first-setup.sh

# Copy Basalt (the engine + the server + its venv), built for sm_86 in the
# basalt-build stage.
#
# The tree lands under /opt/basalt and NOT under /usr/local/bin, because the
# engine finds its install root as the directory ABOVE its own binary: it reads
# the expert profiles from <root>/data/profiles and runs the server with
# <root>/.venv's python. So the binary must sit in <root>/bin and the venv in
# <root>/.venv - which is exactly the layout install-basalt.sh stages.
COPY --from=basalt-build /install/basalt /opt/basalt

# The bytecode is compiled HERE, as a read-only rootfs cannot take it at run
# time: the server would fall back to compiling every module on every start.
# unchecked-hash keeps the .pyc valid whatever the files' times are.
RUN for d in /opt/basalt/serve /opt/basalt/tools /opt/basalt/.venv/lib; do \
        if [ -d "$d" ]; then \
            python3 -m compileall -q -j 0 --invalidation-mode unchecked-hash "$d"; \
        fi; \
    done

# The launcher llama-swap calls: it points HOME at a writable directory (the
# server writes its per-model folder under $HOME/.cache/basalt) and copies the
# config there (the server writes the lifetime token counters to a totals file
# NEXT TO THE CONFIG FILE, and the image's root may be read-only).
COPY basalt-serve /usr/local/bin/basalt-serve
# The engine symlinked onto PATH so `which basalt` finds it (the build
# verification looks it up by name). The symlink is safe: the engine reads
# its own path from /proc/self/exe, which the kernel resolves to the real
# path, so it still finds /opt/basalt as its install root. It is only made
# when the engine is in the image: a link to a file that is not there is a
# broken link, and `which` would find it.
RUN chmod 755 /usr/local/bin/basalt-serve && \
    if [ "$INCLUDE_BASALT" = "1" ]; then \
        ln -sf /opt/basalt/bin/basalt /usr/local/bin/basalt; \
    fi; \
    mkdir -p /data/basalt && \
    chown -R ${RUN_UID}:${RUN_UID} /data/basalt

# The two run configs, one per model the engine was compiled with. The model
# paths are ABSOLUTE (/models/...), so the launcher's copy of the config keeps
# pointing at the mounted packs.
COPY basalt-config-qwen4.json /opt/basalt/config/qwen4.json
COPY basalt-config-mistral5.json /opt/basalt/config/mistral5.json

# Copy stable-diffusion.cpp binaries + shared libs (only when INCLUDE_SD=1;
# otherwise both source dirs are empty placeholders and these are no-ops).
COPY --from=sd-build /install/bin/ /usr/local/bin/
COPY --from=sd-build /install/lib/ /usr/local/lib/

# Tela (MiniMax-H3 / Ideogram 4.6 / upscalers): a prebuilt release archive, not a
# compile. It replaces stable-diffusion in this image, so the two are never both on.
#
# The archive ships its own cu134 runtime (libcublasLt.so.13, libcudart.so.13,
# ~520 MB). On this image the loader resolves both from /usr/local/cuda/lib64
# (verified with LD_DEBUG=libs: it never even probes /opt/tela/lib), so the
# bundled copies are dead weight. They are removed in the SAME RUN layer as the
# COPY so the bytes never land in a layer.
#
# Only these two CUDA libraries are safe to drop. The archive's own FFmpeg
# (libav*.so.59) must stay: tela's RUNPATH points straight at it and the image
# only ships FFmpeg 6 (soname .so.60), so removing it breaks the binary at load
# time.
#
# The H3 activation-scale assets go too: they only serve `tela quantize` for the
# 32B H3 text encoder, and the 32B table actually breaks `tela quantize` on the
# 8B Qwen3-VL encoder (shape mismatch -> hard error instead of the intended
# data-free fallback).
#
# Re-verify after any TELA_VERSION bump: if a future release needs its bundled
# CUDA runtime, this guard fails the build instead of shipping a broken image.
COPY --from=tela-download /install/tela /opt/tela
RUN set -eux; \
    if [ "${INCLUDE_TELA:-1}" = "1" ]; then \
        for lib in libcublasLt.so.13 libcudart.so.13; do \
            if [ -e "/opt/tela/lib/$lib" ]; then \
                if [ ! -e "/usr/local/cuda/lib64/$lib" ]; then \
                    echo "tela-trim: /usr/local/cuda/lib64/$lib is missing, refusing to delete the bundled copy" >&2; \
                    exit 1; \
                fi; \
                rm -f "/opt/tela/lib/$lib"; \
            fi; \
        done; \
        rm -f /opt/tela/assets/qwen3vl-act-scales.safetensors \
              /opt/tela/assets/h3-act-scales.safetensors \
              /opt/tela/assets/h3-image-act-scales.safetensors; \
    fi; \
    chmod -R a+rX /opt/tela; \
    ln -sf /opt/tela/bin/tela /usr/local/bin/tela; \
    echo "/opt/tela/lib" > /etc/ld.so.conf.d/tela.conf; \
    ldconfig; \
    if ldd /opt/tela/bin/tela | grep "not found"; then \
        echo "tela-trim: unresolved shared library after trim" >&2; \
        exit 1; \
    fi

# Copy the hs-decide pieces: the shared-lib llama.cpp + the ctypes shim (both
# built in llama-build), the FastAPI front-end, and the vendored serving package
# that renders prompts from decision.json and scores the logits. No torch
# anywhere - the forward pass is llama.cpp's, so the ~5.9 GB CUDA-torch install
# the transformers path needed is gone. Empty placeholders when
# INCLUDE_HSDECIDE=0, so these COPYs never fail.
COPY --from=llama-build /install/hsdecide/ /opt/hsdecide/
COPY --from=hsdecide-build /opt/hsdecide-src /opt/hsdecide-src
COPY --from=hsdecide-build /usr/local/bin/hs-decide-serve /usr/local/bin/hs-decide-serve
# The shim links against libcuda.so.1, which only exists on a machine with the
# NVIDIA driver installed - the build host has no GPU, so dlopen'ing it here is
# guaranteed to fail and proves nothing. Check what CAN be checked at build
# time: both files landed and the shim is a well-formed ELF with its dynamic
# section intact. The actual load is exercised on the first container start.
RUN if [ "$INCLUDE_HSDECIDE" = "1" ]; then \
        echo /opt/hsdecide/lib > /etc/ld.so.conf.d/hsdecide.conf && \
        mkdir -p /opt/llamacpp && ln -sfn /opt/hsdecide/lib /opt/llamacpp/lib && \
        ldconfig && \
        /usr/bin/python3 -m venv /opt/hsdecide-venv && \
        /opt/hsdecide-venv/bin/pip install --no-cache-dir -q --upgrade pip && \
        /opt/hsdecide-venv/bin/pip install --no-cache-dir -q \
            "fastapi>=0.115" "uvicorn>=0.30" /opt/hsdecide-src/serving && \
        /opt/hsdecide-venv/bin/python -c "import hindsight_decision, fastapi, uvicorn, transformers; print('hs-decide: python deps ok')" && \
        test -f /opt/hsdecide/lib/libhs_decide_llama.so && \
        test -f /opt/hsdecide/server.py && \
        readelf -d /opt/hsdecide/lib/libhs_decide_llama.so >/dev/null && \
        readelf -d /opt/hsdecide/lib/libhs_decide_llama.so | grep -q "NEEDED.*libllama" && \
        echo "hs-decide: shim + server present, links libllama (libcuda resolves at runtime)" ; \
    else \
        echo "INCLUDE_HSDECIDE=0 -> hs-decide not installed"; \
    fi

RUN chmod +x /opt/strata/first-setup.sh && ldconfig
ENV STRATA_COMPONENTS_DIR=/opt/strata/components
ENV PATH="/opt/strata/terminal/.venv/bin:/opt/strata/terminal/bin:${PATH}"

# Bake the default config, then comment out the entries whose component was
# left out of the build (a config referencing a binary the image does not
# ship would fail when llama-swap tries to spawn that model).
COPY config.example.yaml apply-config-toggles.py /tmp/
RUN cp /tmp/config.example.yaml /etc/llama-swap/config/config.yaml && \
    python3 /tmp/apply-config-toggles.py /etc/llama-swap/config/config.yaml && \
    rm -f /tmp/config.example.yaml /tmp/apply-config-toggles.py

# Version tracking (disabled components are reported as "disabled")
RUN echo "llama.cpp: ${LLAMA_COMMIT_HASH}" > /versions.txt && \
    if [ "$INCLUDE_AUDIOCPP" = "1" ]; then echo "audio.cpp: ${AUDIOCPP_COMMIT_HASH}" >> /versions.txt; else echo "audio.cpp: disabled (INCLUDE_AUDIOCPP=0)" >> /versions.txt; fi && \
    echo "llama-swap: $(cat /tmp/llama-swap-version)" >> /versions.txt && \
    echo "cuda_version: 13.5.1" >> /versions.txt && \
    if [ "$INCLUDE_VLLM" = "1" ]; then \
        echo "vllm: $(/opt/vllm-venv/bin/python -c 'import vllm; print(vllm.__version__)' 2>/dev/null || echo 'installed')" >> /versions.txt; \
        if [ "$INCLUDE_VLLM_OMNI" = "1" ]; then \
            echo "vllm-omni: $(/opt/vllm-venv/bin/python -c 'import vllm_omni; print(vllm_omni.__version__)' 2>/dev/null || echo 'installed')" >> /versions.txt; \
        else \
            echo "vllm-omni: disabled (INCLUDE_VLLM_OMNI=0)" >> /versions.txt; \
        fi; \
    else \
        echo "vllm: disabled (INCLUDE_VLLM=0)" >> /versions.txt; \
        echo "vllm-omni: disabled (INCLUDE_VLLM=0)" >> /versions.txt; \
    fi && \
    if [ "$INCLUDE_SGLANG" = "1" ]; then \
        echo "sglang: $(/opt/sglang-venv/bin/python -c 'import sglang; print(sglang.__version__)' 2>/dev/null || echo 'installed')" >> /versions.txt; \
    else \
        echo "sglang: disabled (INCLUDE_SGLANG=0)" >> /versions.txt; \
    fi && \
    if [ "$INCLUDE_STRATA" = "1" ] && [ "$STRATA_BUILD_Q4LITE_TP" = "1" ]; then \
        tp_exe=$(find /opt/strata/components/shapes/q4_lite/engine -type f -name qwen4-tp | head -1); \
        [ -n "$tp_exe" ] \
            || { echo "verify: the qwen4-tp engine is missing from the q4_lite shape" >&2; exit 1; }; \
        grep -a -q -- "--tp" "$tp_exe" \
            || { echo "verify: the qwen4-tp engine carries no TP=2 path" >&2; exit 1; }; \
        echo "verify: qwen4-tp engine carries the TP=2 path"; \
    fi; \
    if [ "$INCLUDE_STRATA" = "1" ]; then \
        echo "strata: ${STRATA_COMMIT_HASH} (engine arch ${CMAKE_CUDA_ARCHITECTURES:-86})" >> /versions.txt; \
        if [ -n "$(find /opt/strata/components/shapes/q4_lite/engine -type f -name qwen4-tp | head -1)" ]; then \
            echo "qwen4-tp: built (TP=2, q4_lite geometry)" >> /versions.txt; \
        else \
            echo "qwen4-tp: not built" >> /versions.txt; \
        fi; \
        if [ -x /opt/strata/terminal/engine/strata-split ]; then \
            echo "strata-split: built (2 cards)" >> /versions.txt; \
        else \
            echo "strata-split: not built" >> /versions.txt; \
        fi; \
        if [ -x /opt/strata/terminal/engine/strata-vision ]; then \
            if ldd /opt/strata/terminal/engine/strata-vision 2>/dev/null | grep -q libcublas; then \
                echo "strata-vision: gpu (CUDA) reader, cpu-only reader beside it (/opt/strata/terminal/engine)" >> /versions.txt; \
            else \
                echo "strata-vision: cpu-only reader (/opt/strata/terminal/engine)" >> /versions.txt; \
            fi; \
        else \
            echo "strata-vision: not built" >> /versions.txt; \
        fi; \
    else \
        echo "strata: disabled (INCLUDE_STRATA=0)" >> /versions.txt; \
    fi && \
    if [ "$INCLUDE_SD" = "1" ]; then \
        echo "stable-diffusion: ${SD_COMMIT_HASH}" >> /versions.txt; \
    else \
        echo "stable-diffusion: disabled (INCLUDE_SD=0)" >> /versions.txt; \
    fi && \
    if [ "$INCLUDE_HSDECIDE" = "1" ]; then \
        echo "hs-decide: $(/opt/hsdecide-venv/bin/python -c 'import importlib.metadata as m; print(m.version("hindsight_decision"))' 2>/dev/null || echo 'installed') on llama.cpp (ctypes shim, no torch)" >> /versions.txt; \
    else \
        echo "hs-decide: disabled (INCLUDE_HSDECIDE=0)" >> /versions.txt; \
    fi && \
    if [ "$INCLUDE_TELA" = "1" ]; then \
        echo "tela: ${TELA_VERSION} (${TELA_CUDA})" >> /versions.txt; \
    else \
        echo "tela: disabled (INCLUDE_TELA=0)" >> /versions.txt; \
    fi && \
    if [ "$INCLUDE_BASALT" = "1" ]; then \
        models=""; \
        if [ "$BASALT_QWEN4" = "1" ]; then models="${models}qwen4exp "; fi; \
        if [ "$BASALT_MISTRAL5" = "1" ]; then models="${models}mistral5 "; fi; \
        basalt_ref="$(cat /opt/basalt/BASALT_REF 2>/dev/null || echo "${BASALT_REF:-latest}")"; \
        [ -n "${basalt_ref}" ] || basalt_ref="${BASALT_REF:-latest}"; \
        echo "basalt: ${basalt_ref} (models: ${models}arch ${CMAKE_CUDA_ARCHITECTURES:-86})" >> /versions.txt; \
    else \
        echo "basalt: disabled (INCLUDE_BASALT=0)" >> /versions.txt; \
    fi && \
    echo "build_timestamp: $(date -u +%Y-%m-%dT%H:%M:%SZ)" >> /versions.txt

RUN mkdir -p /models && chown ${RUN_UID}:${RUN_UID} /models && \
    chmod -R a+rX /opt/vllm-venv /opt/sglang-venv /opt/strata
WORKDIR /models
USER ${RUN_UID}
ENTRYPOINT ["llama-swap"]
CMD ["-config", "/etc/llama-swap/config/config.yaml", "-listen", "0.0.0.0:8080"]

# Build-time guard (second line of defense behind build-image.sh's
# verification). This is the LAST stage, so `-t` tags land here; it is
# `FROM runtime`, so the tagged image content is identical plus one thin
# check layer. Because the stage is part of the default build graph, a
# missing required binary FAILS THE BUILD ITSELF — with buildx --push,
# nothing is pushed unless this passes. This is the guard that would have
# prevented the 2026-10-19 empty-shell image from reaching the tracked tag.
# NOTE: keep the checks in sync with EXPECTED_BINARIES in build-image.sh.
FROM runtime AS verify
ARG INCLUDE_LLAMA=1
ARG STRATA_BUILD_ENGINE=0
ARG STRATA_BUILD_Q4LITE_TP=1
ARG STRATA_BUILD_VISION=1
ARG STRATA_BUILD_VISION_CUDA=1
ARG INCLUDE_AUDIOCPP=1
ARG INCLUDE_LLAMA_SWAP=1
ARG INCLUDE_VLLM=0
ARG INCLUDE_STRATA=1
ARG INCLUDE_SD=0
ARG INCLUDE_TELA=1
ARG TELA_VERSION=latest
ARG INCLUDE_HSDECIDE=0
# Basalt: the engine and the launcher, plus the tree the engine reads at
# run time (the expert profiles and the server's venv).
ARG INCLUDE_BASALT=0
ARG BASALT_QWEN4=0
ARG BASALT_MISTRAL5=0
RUN set -e; \
    if [ "$INCLUDE_LLAMA_SWAP" = "1" ]; then \
        command -v llama-swap >/dev/null || { echo "verify: llama-swap MISSING" >&2; exit 1; }; \
    fi; \
    if [ "$INCLUDE_LLAMA" = "1" ]; then \
        command -v llama-server >/dev/null || { echo "verify: llama-server MISSING" >&2; exit 1; }; \
        command -v llama-cli >/dev/null || { echo "verify: llama-cli MISSING" >&2; exit 1; }; \
    fi; \
    if [ "$INCLUDE_AUDIOCPP" = "1" ]; then \
        command -v audiocpp_server >/dev/null || { echo "verify: audiocpp_server MISSING" >&2; exit 1; }; \
        command -v audiocpp_cli >/dev/null || { echo "verify: audiocpp_cli MISSING" >&2; exit 1; }; \
    fi; \
    if [ "$INCLUDE_SD" = "1" ]; then \
        command -v sd-server >/dev/null || { echo "verify: sd-server MISSING" >&2; exit 1; }; \
        command -v sd-cli >/dev/null || { echo "verify: sd-cli MISSING" >&2; exit 1; }; \
    fi; \
    if [ "$INCLUDE_VLLM" = "1" ]; then \
        command -v vllm >/dev/null || { echo "verify: vllm MISSING" >&2; exit 1; }; \
    fi; \
    if [ "$INCLUDE_STRATA" = "1" ]; then \
        if [ "$STRATA_BUILD_ENGINE" = "1" ]; then \
            test -x /opt/strata/terminal/engine/strata || { echo "verify: strata engine MISSING" >&2; exit 1; }; \
            main_exe=$(PYTHONPATH=/opt/strata/terminal /opt/strata/terminal/.venv/bin/python -c 'from strata_control import engine_component as e; print(e.expand("component:strata-engine", {"backend": "cuda"}))') \
                || { echo "verify: strata component BROKEN" >&2; exit 1; }; \
            test -x "$main_exe" || { echo "verify: strata component entrypoint MISSING" >&2; exit 1; }; \
        else \
            echo "verify: strata engine disabled (STRATA_BUILD_ENGINE=0)"; \
        fi; \
        /opt/strata/terminal/.venv/bin/python -c "import numpy, jinja2, yaml, requests, tqdm, PIL" \
            || { echo "verify: strata venv BROKEN" >&2; exit 1; }; \
    fi; \
    if [ "$STRATA_BUILD_VISION" = "1" ] && [ -d /opt/strata/terminal/engine ]; then \
        test -x /opt/strata/terminal/engine/strata-vision \
            || { echo "verify: strata-vision MISSING" >&2; exit 1; }; \
        if [ "$STRATA_BUILD_VISION_CUDA" = "1" ]; then \
            ldd /opt/strata/terminal/engine/strata-vision | grep -q libcublas \
                || { echo "verify: strata-vision is not the CUDA build" >&2; exit 1; }; \
            test -x /opt/strata/terminal/engine/strata-vision-cpu \
                || { echo "verify: strata-vision-cpu MISSING" >&2; exit 1; }; \
        fi; \
    fi; \
    if [ "$INCLUDE_HSDECIDE" = "1" ]; then \
        test -x /usr/local/bin/hs-decide-serve || { echo "verify: hs-decide-serve MISSING" >&2; exit 1; }; \
        test -x /opt/hsdecide-venv/bin/python || { echo "verify: hs-decide venv MISSING" >&2; exit 1; }; \
        /opt/hsdecide-venv/bin/python -c "import hindsight_decision, fastapi, uvicorn, transformers" \
            || { echo "verify: hs-decide venv BROKEN" >&2; exit 1; }; \
        test -f /opt/hsdecide/lib/libhs_decide_llama.so || { echo "verify: hs-decide shim MISSING" >&2; exit 1; }; \
        readelf -d /opt/hsdecide/lib/libhs_decide_llama.so | grep -q "NEEDED.*libllama" \
            || { echo "verify: hs-decide shim link BROKEN" >&2; exit 1; }; \
        test -L /opt/llamacpp/lib || { echo "verify: /opt/llamacpp/lib symlink MISSING" >&2; exit 1; }; \
        echo "verify: hs-decide ok (llama.cpp ctypes shim)"; \
    fi; \
    if [ "$INCLUDE_TELA" = "1" ]; then \
        test -x /opt/tela/bin/tela || { echo "verify: tela MISSING" >&2; exit 1; }; \
        echo "verify: /opt/tela is $(du -sh /opt/tela | cut -f1)"; \
        /opt/tela/bin/tela --help >/dev/null || { echo "verify: tela --help failed" >&2; exit 1; }; \
        if ldd /opt/tela/bin/tela 2>/dev/null | grep -q "not found"; then \
            echo "verify: tela has unresolved libraries" >&2; \
            ldd /opt/tela/bin/tela | grep "not found" >&2; \
            exit 1; \
        fi; \
        test -x /usr/local/bin/tela || { echo "verify: tela symlink MISSING" >&2; exit 1; }; \
    fi; \
    if [ "$INCLUDE_BASALT" = "1" ]; then \
        # The tree the engine reads at run time: the binaries (it finds its
        # install root as the directory ABOVE itself), the server it runs, the
        # tools it imports, the data it reads (the expert profiles and the
        # flag table) and the venv it runs the server with.
        test -x /opt/basalt/bin/basalt || { echo "verify: basalt engine MISSING" >&2; exit 1; }; \
        test -x /opt/basalt/.venv/bin/python || { echo "verify: basalt venv MISSING" >&2; exit 1; }; \
        test -x /usr/local/bin/basalt-serve || { echo "verify: basalt-serve launcher MISSING" >&2; exit 1; }; \
        test -d /opt/basalt/serve || { echo "verify: basalt serve tree MISSING" >&2; exit 1; }; \
        test -d /opt/basalt/tools || { echo "verify: basalt tools tree MISSING" >&2; exit 1; }; \
        test -d /opt/basalt/data/profiles || { echo "verify: basalt data/profiles MISSING" >&2; exit 1; }; \
        test -f /opt/basalt/data/flags.toml || { echo "verify: basalt data/flags.toml MISSING (the server reads its whole option set from there)" >&2; exit 1; }; \
        test -f /opt/basalt/uv.lock || { echo "verify: basalt uv.lock MISSING (the venv is checked against it)" >&2; exit 1; }; \
        # The expert profile of every shape the engine was built with: it is
        # read before any weight loads and the start is refused without it
        # (upstream's include/basalt/core/shipped_profiles.hpp).
        if [ "$BASALT_QWEN4" = "1" ]; then \
            test -s /opt/basalt/data/profiles/qwen4exp-48x512.prof || { echo "verify: basalt qwen4exp expert profile MISSING" >&2; exit 1; }; \
        fi; \
        if [ "$BASALT_MISTRAL5" = "1" ]; then \
            test -s /opt/basalt/data/profiles/mistral5-72x512.prof || { echo "verify: basalt mistral5 expert profile MISSING" >&2; exit 1; }; \
        fi; \
        # The venv against the lock file, with upstream's OWN check
        # (serve/doctor.py): every package uv.lock pins must be installed, at
        # that version. It names what is missing and what has another
        # version - the venv is not "broken" but "not the one uv.lock pins".
        ( cd /opt/basalt && .venv/bin/python -c "import sys; from serve.doctor import environment_problems; p = environment_problems(); sys.exit(chr(10).join(p) or 0)" ) \
            || { echo "verify: basalt venv BROKEN (the packages it holds are not the ones uv.lock pins)" >&2; exit 1; }; \
        # The packages the server imports, so a broken install (a numpy whose
        # extension cannot load) is caught here and not on the first request.
        /opt/basalt/.venv/bin/python -c "import numpy, jinja2, markupsafe, regex, yaml, tqdm, PIL, pypdf, psutil" \
            || { echo "verify: basalt venv packages BROKEN" >&2; exit 1; }; \
        # The run configs through the server's OWN reader
        # (serve/config_check.py): a field name or a value the server would
        # refuse is a build error, not a runtime surprise.
        if [ "$BASALT_QWEN4" = "1" ]; then \
            test -f /opt/basalt/config/qwen4.json || { echo "verify: basalt qwen4 config MISSING" >&2; exit 1; }; \
            ( cd /opt/basalt && .venv/bin/python -m serve.config_check /opt/basalt/config/qwen4.json ) \
                || { echo "verify: basalt qwen4 config is not valid" >&2; exit 1; }; \
        fi; \
        if [ "$BASALT_MISTRAL5" = "1" ]; then \
            test -f /opt/basalt/config/mistral5.json || { echo "verify: basalt mistral5 config MISSING" >&2; exit 1; }; \
            ( cd /opt/basalt && .venv/bin/python -m serve.config_check /opt/basalt/config/mistral5.json ) \
                || { echo "verify: basalt mistral5 config is not valid" >&2; exit 1; }; \
        fi; \
        echo "verify: basalt ok (engine + server venv + run configs)"; \
    fi; \
    echo "verify: all required binaries present"
