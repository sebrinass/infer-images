# Unified multi-stage Dockerfile for AI inference tools
#
# Components - each can be left out of the build via an INCLUDE_* build-arg
# (default 1 = included; the components marked "opt-in, OFF" default to 0):
#   llama.cpp (CUDA + Vulkan dual backend)  -> INCLUDE_LLAMA
#   llama.cpp's llama-tts tool (opt-in, OFF)-> INCLUDE_LLAMATTS
#   audio.cpp (opt-in, OFF)                 -> INCLUDE_AUDIOCPP
#   llama-swap binary (image entrypoint)    -> INCLUDE_LLAMA_SWAP
#   vLLM (core)                             -> INCLUDE_VLLM
#   vLLM-Omni (opt-in, OFF)                 -> INCLUDE_VLLM_OMNI
#   vLLM-GGUF-plugin (opt-in, OFF)          -> INCLUDE_VLLM_GGUF
#   SGLang (isolated venv)                  -> INCLUDE_SGLANG
#   Strata Qwen3.8-Flash-Next engine -> INCLUDE_STRATA
#   Strata Inkling-2-Mini engine     -> INCLUDE_INKLING (opt-in)
#   Strata Qwen4-35B-A3B (q4_lite)   -> INCLUDE_Q4LITE (default 1)
#   Edge0 (latent-MoE engine, 145B/120B)     -> INCLUDE_EDGE0
#   stable-diffusion.cpp (opt-in, OFF)      -> INCLUDE_SD
#   Hindsight hs-decide-1-flash (opt-in,OFF)-> INCLUDE_HSDECIDE
#
# The two vLLM add-ons default OFF (opt-in like SD): as of 2026-10-18 no model
# in the live config uses either of them, and vllm-omni's stable releases lag
# vLLM's own versioning (0.30.0 vs 0.31.0 -> RoutedExpertsLists ImportError),
# so shipping them by default only adds breakage surface. They are installed
# in the SAME uv pip install as vLLM on purpose: splitting the install would
# let uv re-resolve shared deps (torch etc.) and break the carefully tuned
# torch/torchaudio cu126 pairing.
#
# Single unified image: CUDA-based runtime, llama.cpp compiled with both
# CUDA and Vulkan backends so the same binary works on NVIDIA, AMD and
# Intel GPUs. vLLM and SGLang run in isolated venvs (CUDA only).
#
# Usage:
#   docker buildx build -t infer-images:latest .
#   docker buildx build --build-arg INCLUDE_SGLANG=0 -t infer-images:latest .
#   docker buildx build --build-arg CMAKE_CUDA_ARCHITECTURES="86;89" -t infer-images:latest .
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
# audio.cpp: opt-in, off by default. No live config entry invokes
# audiocpp_server / audiocpp_cli (TTS runs in the separate Qwen3-TTS
# container, ASR in the llama.cpp-served Qwen3-ASR-1.7B). Opt back in with
# INCLUDE_AUDIOCPP=1; the component and its switch stay in the tree.
ARG INCLUDE_AUDIOCPP=0
# llama.cpp's llama-tts tool: opt-in, off by default. No live config entry
# uses it and it is ~128 MB of statically linked CUDA binary.
ARG INCLUDE_LLAMATTS=0
ARG INCLUDE_LLAMA_SWAP=1
ARG INCLUDE_VLLM=1
# vLLM add-ons are opt-in (default 0), like SD: unused by the live config and
# vllm-omni's stable track lags vLLM's versioning.
ARG INCLUDE_VLLM_OMNI=0
ARG INCLUDE_VLLM_GGUF=0
ARG INCLUDE_SGLANG=0
# Strata is three separable pieces, so a build can carry any one of them:
#   INCLUDE_STRATA_RUNTIME  the Python terminal server + components dir. Every
#                           strata shape needs it, engine or not.
#   STRATA_BUILD_ENGINE     the main engine binary (Qwen3.8-Flash-Next shape):
#                           cmake + ninja here, the slowest step in the image.
#                           Off = that shape is not shipped and ~20 min of CUDA
#                           compile is skipped; the terminal runtime stays.
#   INCLUDE_Q4LITE          Qwen4-35B-A3B's q4_lite shape, fetched as the signed
#                           release package (no compile).
# INCLUDE_STRATA stays the master switch: 0 turns the runtime and every shape
# off with it.
ARG INCLUDE_STRATA=1
ARG INCLUDE_STRATA_RUNTIME=1
ARG STRATA_BUILD_ENGINE=1
# Inkling is opt-in (default 0): the dual-A2 EP2 build was slower than Qwen for
# long agent sessions.
ARG INCLUDE_INKLING=0
# Qwen4-35B-A3B runs on the q4_lite geometry, a SECOND program beside the engine
# that engine/CMakeLists.txt does not build. Strata publishes that pair as a
# signed package, so the build fetches it instead of compiling a second geometry
# (~20 min of CUDA). The switch stays for an offline runner or a release whose
# feed carries no q4_lite package for this CUDA major.
ARG INCLUDE_Q4LITE=1
# The Ampere-tuned Strata fork (alesha-pro/Strata) as an INDEPENDENT engine
# module: built from source for sm_86 into /opt/strata-sm86, on its own path
# with its own terminal tree. It only ADDS an engine - upstream's q4_lite
# package and the live Qwen4-35B-A3B entry stay exactly as they are until a
# run config points at the fork. --no-q4lite-sm86 drops it.
# Opt-in as of 2026-12-12: the fork showed no speed gain on this box, so the
# default image leaves it out.
ARG INCLUDE_Q4LITE_SM86=0
# Edge0 (edge0-strata engine + Python server) is opt-in (default 0) as of
# 2026-11-16: the 120B pack ran ~14 tok/s on 2x A2 and lost to the 27B model on
# quality, so the engine is out of the default image. --edge0 brings it back.
# It is a separate path from /opt/strata (a fork with latent-MoE kernels), so
# the two engines coexist and either can be dropped with --no-strata / --no-edge0.
ARG INCLUDE_EDGE0=0
# SD is opt-in: default 0 keeps the historical image contents (no SD).
ARG INCLUDE_SD=0
# hs-decide is opt-in: a 0.8B classifier for Hindsight's consolidation triage.
# No vLLM, no llama.cpp - see install-hsdecide.sh for why.
ARG INCLUDE_HSDECIDE=0

# Builder base (CUDA devel + Vulkan SDK)
# A single builder image that carries both the CUDA toolchain and the
# Vulkan SDK, so llama.cpp can be compiled with GGML_CUDA + GGML_VULKAN
# enabled at the same time (dual backend).

FROM nvidia/cuda:13.3.0-devel-ubuntu24.04 AS builder-base

ARG CMAKE_CUDA_ARCHITECTURES="86"
ENV DEBIAN_FRONTEND=noninteractive
ENV CMAKE_CUDA_ARCHITECTURES=${CMAKE_CUDA_ARCHITECTURES}
ENV CCACHE_DIR=/ccache
ENV CCACHE_MAXSIZE=2G
ENV PATH="/usr/lib/ccache:${PATH}"

RUN printf 'Acquire::Retries "3";\n' > /etc/apt/apt.conf.d/99retries && \
    apt-get update && apt-get install -y --no-install-recommends \
    build-essential cmake git python3 python3-pip libssl-dev \
    curl ca-certificates ccache make wget \
    gcc-14 g++-14 \
    libnccl-dev \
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
ARG INCLUDE_AUDIOCPP=0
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
ARG INCLUDE_LLAMATTS=0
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
        INCLUDE_LLAMATTS="${INCLUDE_LLAMATTS}" bash /build/install-llama.sh "${LLAMA_COMMIT_HASH}"; \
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

FROM nvidia/cuda:13.3.0-runtime-ubuntu24.04 AS vllm-build

ENV DEBIAN_FRONTEND=noninteractive
ARG INCLUDE_VLLM=1
ARG INCLUDE_VLLM_OMNI=0
ARG INCLUDE_VLLM_GGUF=0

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
# of that index is the CUDA 13.2 build, so the torch index moves to cu132.
ARG VLLM_NIGHTLY=0

# Install vLLM (+ optional vLLM-Omni / vLLM-GGUF-plugin) with the CUDA PyTorch wheel.
#
# All packages are installed in a single uv pip install so uv resolves all
# constraints together, avoiding conflicts that arise when installing them
# separately (the second install can upgrade/downgrade shared deps).
#
# vLLM 0.27+ pins torch==2.13.0 AND torchaudio==2.11.0.  The PyPI torch 2.13.0
# wheel is a cu13 build, but torchaudio 2.11.0 only ships as a CUDA 12 build;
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
# vllm-omni / vllm-gguf-plugin are opt-in (INCLUDE_VLLM_OMNI /
# INCLUDE_VLLM_GGUF). The optional packages are appended to the SAME install
# via `set --` (the RUN shell is /bin/sh, no arrays) so dependency resolution
# stays in one pass. vllm-gguf-plugin lets vLLM serve GGUF models directly
# (repo:quant or a local .gguf + tokenizer).  Note: GGUF models do NOT support
# fp8 KV cache, so --kv-cache-dtype fp8 must not be used with GGUF models.
#
# INCLUDE_VLLM=0 leaves an empty (but valid) venv behind, so the runtime
# COPY --from below stays a no-op instead of failing.
RUN --mount=type=cache,target=/root/.cache/uv \
    if [ "$INCLUDE_VLLM" = "1" ]; then \
        set -- "vllm==${VLLM_VERSION}"; \
        if [ "$INCLUDE_VLLM_OMNI" = "1" ]; then \
            set -- "$@" "vllm-omni==${VLLM_OMNI_VERSION}"; \
        fi; \
        if [ "$INCLUDE_VLLM_GGUF" = "1" ]; then \
            set -- "$@" vllm-gguf-plugin; \
        fi; \
        if [ "$VLLM_NIGHTLY" = "1" ]; then \
            echo "installing vLLM ${VLLM_VERSION} from the nightly index (cu132)"; \
            uv pip install "$@" \
                --extra-index-url https://wheels.vllm.ai/nightly \
                --extra-index-url https://download.pytorch.org/whl/cu132 \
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

FROM nvidia/cuda:13.3.0-runtime-ubuntu24.04 AS sglang-build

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

# Build Strata: native C++/CUDA Qwen engine (sm_86, Tesla A2 pair) + Python venv.
# Inkling-2-Mini's strata-inkling shape engine is opt-in and built from the same
# checkout only when INCLUDE_INKLING=1.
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
ARG STRATA_BUILD_ENGINE=1
ARG INCLUDE_INKLING=0
ARG INCLUDE_Q4LITE=1
ARG STRATA_BUILD_VISION=1
# The picture reader with the CUDA kernels (the GPU reader): Strata's own release
# packages ship it that way. The CPU-only build stays beside it, so a run config
# can pick either (the "vision" section of the run config names the program).
ARG STRATA_BUILD_VISION_CUDA=1
ARG STRATA_BUILD_SPLIT=0
COPY install-strata.sh /build/
# INCLUDE_STRATA=0 skips the apt deps + the whole build and only creates the
# placeholder paths the runtime COPY needs.
RUN if [ "$INCLUDE_STRATA" = "1" ] && { [ "$INCLUDE_STRATA_RUNTIME" = "1" ] || [ "$STRATA_BUILD_ENGINE" = "1" ] || [ "$INCLUDE_Q4LITE" = "1" ] || [ "$INCLUDE_INKLING" = "1" ]; }; then \
        apt-get update && apt-get install -y --no-install-recommends \
            python3.12-venv unzip \
            && rm -rf /var/lib/apt/lists/* \
            && STRATA_BUILD_VISION="${STRATA_BUILD_VISION}" STRATA_BUILD_VISION_CUDA="${STRATA_BUILD_VISION_CUDA}" \
               STRATA_BUILD_SPLIT="${STRATA_BUILD_SPLIT}" \
               STRATA_BUILD_ENGINE="${STRATA_BUILD_ENGINE}" STRATA_BUILD_RUNTIME="${INCLUDE_STRATA_RUNTIME}" \
               STRATA_BUILD_INKLING="${INCLUDE_INKLING}" STRATA_BUILD_Q4LITE="${INCLUDE_Q4LITE}" \
               bash /build/install-strata.sh "${STRATA_COMMIT_HASH}" "${STRATA_RELEASE_TAG}"; \
    else \
        echo "Strata off (INCLUDE_STRATA=0 or no runtime/engine/q4_lite/inkling requested)"; \
        mkdir -p /install/strata/terminal/.venv/bin; \
    fi

# Build the Ampere-tuned Strata fork (alesha-pro/Strata) as an independent
# engine module. The fork publishes no releases, so its branch head is the
# version: every build takes the newest commit (auto-follow). It lands on its
# own path (/opt/strata-sm86) with its own terminal tree, so it never shares
# a component id, a version comparison or a config key with upstream Strata -
# either can be dropped without touching the other.
#
# The compile is the q4_lite geometry (the same shape upstream's q4_lite
# package carries), so the same converted GGUF pack runs on it.
FROM builder-base AS strata-sm86-build
ARG STRATA_SM86_REF=main
ARG INCLUDE_Q4LITE_SM86=0
ARG STRATA_SM86_BUILD_VISION=1
COPY install-strata-sm86.sh /build/
# INCLUDE_Q4LITE_SM86=0 skips the whole build and only creates the
# placeholder path the runtime COPY needs.
RUN --mount=type=cache,id=ccache,target=/ccache \
    if [ "$INCLUDE_Q4LITE_SM86" = "1" ]; then \
        apt-get update && apt-get install -y --no-install-recommends \
            python3.12-venv \
            && rm -rf /var/lib/apt/lists/* \
            && STRATA_SM86_BUILD_VISION="${STRATA_SM86_BUILD_VISION}" \
               bash /build/install-strata-sm86.sh "${STRATA_SM86_REF}"; \
    else \
        echo "INCLUDE_Q4LITE_SM86=0 -> skipping the sm86 fork engine"; \
        mkdir -p /opt/strata-sm86/terminal; \
    fi

# Build Edge0: edge0-strata, the latent-MoE fork of Strata used by the Edge0
# 145B / 120B packs, plus its Python server environment (~1 GB). Installed to
# /opt/edge0 so it never shares a path with upstream Strata (/opt/strata).
# The 40-100 GB model packs are NOT in the image; they are mounted at runtime.
FROM builder-base AS edge0-build
ARG EDGE0_COMMIT_HASH=main
ARG INCLUDE_EDGE0=0
ARG EDGE0_BUILD_VISION=1
COPY install-edge0.sh /build/
# INCLUDE_EDGE0=0 skips the apt deps + the whole build and only creates the
# placeholder path the runtime COPY needs.
# ccache is shared with the llama.cpp / Strata stages: the ggml-cuda objects are
# the same source and flags, so the second engine reuses them instead of
# recompiling every kernel.
RUN --mount=type=cache,id=ccache,target=/ccache \
    if [ "$INCLUDE_EDGE0" = "1" ]; then \
        apt-get update && apt-get install -y --no-install-recommends \
            python3.12-venv ninja-build \
            && rm -rf /var/lib/apt/lists/* \
            && EDGE0_BUILD_VISION="${EDGE0_BUILD_VISION}" \
               bash /build/install-edge0.sh "${EDGE0_COMMIT_HASH}"; \
    else \
        echo "INCLUDE_EDGE0=0 -> skipping Edge0 build"; \
        mkdir -p /opt/edge0/edge0-strata/build; \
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
# stage only vendors the serving package; the runtime stage installs it into the
# vLLM venv, whose CUDA torch it reuses, so no torch is downloaded here at all.
# The 1.5 GB weights stay out of the image and mount at runtime like the rest.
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

FROM nvidia/cuda:13.3.0-runtime-ubuntu24.04 AS runtime

ENV DEBIAN_FRONTEND=noninteractive
ENV LD_LIBRARY_PATH="/usr/local/cuda/lib64:/usr/local/cuda-12.8/targets/x86_64-linux/lib:${LD_LIBRARY_PATH}"
ENV PATH="/usr/local/cuda/bin:/usr/local/bin:${PATH}"

# Component toggles (re-declared from the global scope) + version tracking
# args. Used by the conditional installs, the config post-processing and
# /versions.txt below. Also exported as ENV so apply-config-toggles.py can
# read them (and `docker inspect` shows what the image was built with).
ARG INCLUDE_LLAMA=1
ARG INCLUDE_AUDIOCPP=0
ARG INCLUDE_LLAMATTS=0
ARG INCLUDE_LLAMA_SWAP=1
ARG INCLUDE_VLLM=1
ARG INCLUDE_VLLM_OMNI=0
ARG INCLUDE_VLLM_GGUF=0
ARG INCLUDE_SGLANG=0
ARG INCLUDE_STRATA=1
ARG STRATA_BUILD_ENGINE=1
ARG INCLUDE_INKLING=0
ARG INCLUDE_Q4LITE=1
ARG INCLUDE_Q4LITE_SM86=0
ARG INCLUDE_EDGE0=0
ARG INCLUDE_SD=0
ARG INCLUDE_HSDECIDE=0
ENV INCLUDE_LLAMA=${INCLUDE_LLAMA} \
    INCLUDE_AUDIOCPP=${INCLUDE_AUDIOCPP} \
    INCLUDE_LLAMATTS=${INCLUDE_LLAMATTS} \
    INCLUDE_LLAMA_SWAP=${INCLUDE_LLAMA_SWAP} \
    INCLUDE_VLLM=${INCLUDE_VLLM} \
    INCLUDE_VLLM_OMNI=${INCLUDE_VLLM_OMNI} \
    INCLUDE_VLLM_GGUF=${INCLUDE_VLLM_GGUF} \
    INCLUDE_SGLANG=${INCLUDE_SGLANG} \
    INCLUDE_STRATA=${INCLUDE_STRATA} \
    INCLUDE_INKLING=${INCLUDE_INKLING} \
    INCLUDE_Q4LITE=${INCLUDE_Q4LITE} \
    INCLUDE_Q4LITE_SM86=${INCLUDE_Q4LITE_SM86} \
    INCLUDE_EDGE0=${INCLUDE_EDGE0} \
    INCLUDE_SD=${INCLUDE_SD} \
    INCLUDE_HSDECIDE=${INCLUDE_HSDECIDE}
ARG LLAMA_COMMIT_HASH=unknown
ARG AUDIOCPP_COMMIT_HASH=unknown
ARG STRATA_COMMIT_HASH=unknown
ARG STRATA_SM86_REF=main
ARG EDGE0_COMMIT_HASH=main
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
# install the CUDA 13.3 toolkit subset.
#   cuda-nvcc-13-3 pulls in cuda-cudart-dev-13-3, libnvvm-13-3,
#   cuda-cudart-13-3 and libnvptxcompiler-13-3 automatically; cuda-driver-dev
#   provides cuda.h for FlashInfer JIT compilation.
#   cuda-cudart-12-8 provides libcudart.so.12, which vLLM 0.27.1's pinned
#   torchaudio==2.11.0 (a CUDA 12 build) needs at import time; the CUDA 13.3
#   runtime image only ships libcudart.so.13.
#
# libatomic1 is only needed by the Strata engine, so it is guarded by
# INCLUDE_STRATA.
RUN printf 'Acquire::Retries "3";\n' > /etc/apt/apt.conf.d/99retries && \
    apt-get update && apt-get install -y --no-install-recommends \
    libgomp1 python3 python3.12-dev gcc curl ca-certificates ffmpeg \
    libvulkan1 mesa-vulkan-drivers \
    python3-numpy python3-sentencepiece python3-pip \
    espeak-ng \
    && rm -f /usr/lib/x86_64-linux-gnu/libvulkan_radeon.so \
    && rm -f /usr/share/vulkan/icd.d/radeon_icd.json \
    && rm -rf /var/lib/apt/lists/* \
    && curl -fsSL -o /tmp/cuda-keyring.deb \
        https://developer.download.nvidia.com/compute/cuda/repos/ubuntu2404/x86_64/cuda-keyring_1.1-1_all.deb \
    && dpkg -i /tmp/cuda-keyring.deb \
    && rm -f /tmp/cuda-keyring.deb \
    && apt-get update \
    && apt-get install -y --no-install-recommends cuda-nvcc-13-3 cuda-driver-dev-13-3 cuda-cudart-12-8 \
    && if [ "$INCLUDE_STRATA" = "1" ] || [ "$INCLUDE_EDGE0" = "1" ]; then \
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

# Copy the Ampere-tuned Strata fork: its own path, its own terminal tree, its
# own engine, plus a launcher and a run-config template. Upstream's q4_lite
# package and the live model entry are untouched by it - a run config points
# at the fork only when it is wanted.
COPY --from=strata-sm86-build /opt/strata-sm86 /opt/strata-sm86
COPY strata-sm86-run /opt/strata-sm86/run
COPY strata-sm86-qwen4.json /opt/strata-sm86/configs/strata-qwen4-35b-a3b-sm86.json

# Copy Edge0 (edge0-strata engine + server venv + model templates) and its
# launcher. The launcher fills the template's ${...} placeholders and starts
# serve/server.py; it exists because edge0-infer (the C++ front-end) accepts
# only one GPU and this box runs two.
COPY --from=edge0-build /opt/edge0 /opt/edge0
COPY edge0-run /opt/edge0/run

# Copy stable-diffusion.cpp binaries + shared libs (only when INCLUDE_SD=1;
# otherwise both source dirs are empty placeholders and these are no-ops).
COPY --from=sd-build /install/bin/ /usr/local/bin/
COPY --from=sd-build /install/lib/ /usr/local/lib/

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
        echo /opt/hsdecide/lib > /etc/ld.so.conf.d/hsdecide.conf && ldconfig && \
        pip install --break-system-packages --no-cache-dir -q "fastapi>=0.115" "uvicorn>=0.30" && \
        pip install --break-system-packages --no-cache-dir -q --no-deps /opt/hsdecide-src/serving && \
        python3 -c "import hindsight_decision, fastapi, uvicorn; print('hs-decide: python deps ok')" && \
        test -f /opt/hsdecide/lib/libhs_decide_llama.so && \
        test -f /opt/hsdecide/server.py && \
        readelf -d /opt/hsdecide/lib/libhs_decide_llama.so >/dev/null && \
        readelf -d /opt/hsdecide/lib/libhs_decide_llama.so | grep -q "NEEDED.*libllama" && \
        echo "hs-decide: shim + server present, links libllama (libcuda resolves at runtime)" ; \
    else \
        echo "INCLUDE_HSDECIDE=0 -> hs-decide not installed"; \
    fi

RUN chmod +x /opt/strata/first-setup.sh /opt/edge0/run /opt/strata-sm86/run && ldconfig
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
    if [ "$INCLUDE_LLAMATTS" = "1" ]; then echo "llama-tts: included" >> /versions.txt; else echo "llama-tts: disabled (INCLUDE_LLAMATTS=0)" >> /versions.txt; fi && \
    if [ "$INCLUDE_AUDIOCPP" = "1" ]; then echo "audio.cpp: ${AUDIOCPP_COMMIT_HASH}" >> /versions.txt; else echo "audio.cpp: disabled (INCLUDE_AUDIOCPP=0)" >> /versions.txt; fi && \
    echo "llama-swap: $(cat /tmp/llama-swap-version)" >> /versions.txt && \
    echo "cuda_version: 13.3.0" >> /versions.txt && \
    if [ "$INCLUDE_VLLM" = "1" ]; then \
        echo "vllm: $(/opt/vllm-venv/bin/python -c 'import vllm; print(vllm.__version__)' 2>/dev/null || echo 'installed')" >> /versions.txt; \
        if [ "$INCLUDE_VLLM_OMNI" = "1" ]; then \
            echo "vllm-omni: $(/opt/vllm-venv/bin/python -c 'import vllm_omni; print(vllm_omni.__version__)' 2>/dev/null || echo 'installed')" >> /versions.txt; \
        else \
            echo "vllm-omni: disabled (INCLUDE_VLLM_OMNI=0)" >> /versions.txt; \
        fi; \
        if [ "$INCLUDE_VLLM_GGUF" = "1" ]; then \
            echo "vllm-gguf-plugin: $(/opt/vllm-venv/bin/python -c 'import importlib.metadata as m; print(m.version("vllm-gguf-plugin"))' 2>/dev/null || echo 'installed')" >> /versions.txt; \
        else \
            echo "vllm-gguf-plugin: disabled (INCLUDE_VLLM_GGUF=0)" >> /versions.txt; \
        fi; \
    else \
        echo "vllm: disabled (INCLUDE_VLLM=0)" >> /versions.txt; \
        echo "vllm-omni: disabled (INCLUDE_VLLM=0)" >> /versions.txt; \
        echo "vllm-gguf-plugin: disabled (INCLUDE_VLLM=0)" >> /versions.txt; \
    fi && \
    if [ "$INCLUDE_SGLANG" = "1" ]; then \
        echo "sglang: $(/opt/sglang-venv/bin/python -c 'import sglang; print(sglang.__version__)' 2>/dev/null || echo 'installed')" >> /versions.txt; \
    else \
        echo "sglang: disabled (INCLUDE_SGLANG=0)" >> /versions.txt; \
    fi && \
    if [ "$INCLUDE_STRATA" = "1" ]; then \
        echo "strata: ${STRATA_COMMIT_HASH} (engine arch ${CMAKE_CUDA_ARCHITECTURES:-86})" >> /versions.txt; \
        if [ "$INCLUDE_INKLING" = "1" ]; then \
            echo "strata-inkling: ${STRATA_COMMIT_HASH} (same Strata build)" >> /versions.txt; \
        else \
            echo "strata-inkling: disabled (INCLUDE_INKLING=0)" >> /versions.txt; \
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
        echo "strata-inkling: disabled (INCLUDE_STRATA=0)" >> /versions.txt; \
    fi && \
    if [ "$INCLUDE_Q4LITE_SM86" = "1" ]; then \
        echo "strata-sm86: ${STRATA_SM86_REF} (q4_lite engine, sm_86, /opt/strata-sm86)" >> /versions.txt; \
    else \
        echo "strata-sm86: disabled (INCLUDE_Q4LITE_SM86=0)" >> /versions.txt; \
    fi && \
    if [ "$INCLUDE_EDGE0" = "1" ]; then \
        echo "edge0: ${EDGE0_COMMIT_HASH} (engine arch ${CMAKE_CUDA_ARCHITECTURES:-86})" >> /versions.txt; \
    else \
        echo "edge0: disabled (INCLUDE_EDGE0=0)" >> /versions.txt; \
    fi && \
    if [ "$INCLUDE_SD" = "1" ]; then \
        echo "stable-diffusion: ${SD_COMMIT_HASH}" >> /versions.txt; \
    else \
        echo "stable-diffusion: disabled (INCLUDE_SD=0)" >> /versions.txt; \
    fi && \
    if [ "$INCLUDE_HSDECIDE" = "1" ]; then \
        echo "hs-decide: $(/opt/vllm-venv/bin/python -c 'import importlib.metadata as m; print(m.version("hindsight_decision"))' 2>/dev/null || echo 'installed') on vllm-venv torch $(/opt/vllm-venv/bin/python -c 'import torch; print(torch.__version__)' 2>/dev/null || echo '?')" >> /versions.txt; \
    else \
        echo "hs-decide: disabled (INCLUDE_HSDECIDE=0)" >> /versions.txt; \
    fi && \
    echo "build_timestamp: $(date -u +%Y-%m-%dT%H:%M:%SZ)" >> /versions.txt

RUN mkdir -p /models && chown ${RUN_UID}:${RUN_UID} /models && \
    chmod -R a+rX /opt/vllm-venv /opt/sglang-venv /opt/strata /opt/edge0 /opt/strata-sm86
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
ARG STRATA_BUILD_ENGINE=1
ARG STRATA_BUILD_VISION=1
ARG STRATA_BUILD_VISION_CUDA=1
ARG INCLUDE_AUDIOCPP=0
ARG INCLUDE_LLAMA_SWAP=1
ARG INCLUDE_VLLM=1
ARG INCLUDE_STRATA=1
ARG INCLUDE_INKLING=0
ARG INCLUDE_Q4LITE_SM86=0
ARG INCLUDE_EDGE0=0
ARG INCLUDE_HSDECIDE=0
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
        if [ "$INCLUDE_INKLING" = "1" ]; then \
            ink_exe=$(PYTHONPATH=/opt/strata/terminal /opt/strata/terminal/.venv/bin/python -c 'from strata_control import engine_component as e; print(e.expand("component:strata-inkling", {"backend": "cuda"}))') \
                || { echo "verify: strata-inkling component BROKEN" >&2; exit 1; }; \
            test -x "$ink_exe" || { echo "verify: strata-inkling component entrypoint MISSING" >&2; exit 1; }; \
            "$ink_exe" --version || { echo "verify: strata-inkling failed to start" >&2; exit 1; }; \
        else \
            echo "verify: strata-inkling disabled (INCLUDE_INKLING=0)"; \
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
    if [ "$INCLUDE_Q4LITE_SM86" = "1" ]; then \
        test -x /opt/strata-sm86/terminal/engine/strata || { echo "verify: sm86 engine MISSING" >&2; exit 1; }; \
        sm_geo=$(/opt/strata-sm86/terminal/engine/strata --geometry 2>/dev/null | head -n 1); \
        [ "$sm_geo" = "q4_lite" ] || { echo "verify: sm86 engine geometry is $sm_geo, not q4_lite" >&2; exit 1; }; \
        if ldd /opt/strata-sm86/terminal/engine/strata 2>/dev/null | grep -q "not found"; then \
            echo "verify: sm86 engine has unresolved libraries" >&2; \
            ldd /opt/strata-sm86/terminal/engine/strata >&2; exit 1; \
        fi; \
        /opt/strata-sm86/terminal/.venv/bin/python -c "import numpy, jinja2, yaml, requests, tqdm, PIL" \
            || { echo "verify: sm86 venv BROKEN" >&2; exit 1; }; \
        test -x /opt/strata-sm86/run || { echo "verify: sm86 launcher MISSING" >&2; exit 1; }; \
    fi; \
    if [ "$INCLUDE_EDGE0" = "1" ]; then \
        test -x /opt/edge0/edge0-strata/build/strata || { echo "verify: edge0 engine MISSING" >&2; exit 1; }; \
        test -x /opt/edge0/run || { echo "verify: edge0 launcher MISSING" >&2; exit 1; }; \
        /opt/edge0/edge0-strata/.venv/bin/python -c "import numpy, jinja2, yaml, requests, tqdm, PIL, psutil" \
            || { echo "verify: edge0 venv BROKEN" >&2; exit 1; }; \
    fi; \
    if [ "$INCLUDE_HSDECIDE" = "1" ]; then \
        test -x /usr/local/bin/hs-decide-serve || { echo "verify: hs-decide-serve MISSING" >&2; exit 1; }; \
        test -x /opt/vllm-venv/bin/hindsight-decision-serve-transformers || { echo "verify: hs-decide launcher MISSING" >&2; exit 1; }; \
        /opt/vllm-venv/bin/python -c "import hindsight_decision, torch, transformers" \
            || { echo "verify: hs-decide install BROKEN" >&2; exit 1; }; \
        echo "verify: hs-decide on torch $(/opt/vllm-venv/bin/python -c 'import torch; print(torch.__version__ + (", cuda " + torch.version.cuda if torch.version.cuda else ", cpu-only"))')"; \
    fi; \
    echo "verify: all required binaries present"
