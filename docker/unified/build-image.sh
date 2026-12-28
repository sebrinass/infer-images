#!/bin/bash
#
# Build script for unified container with version pinning
#
# Usage:
#   ./build-image.sh --cuda                              # Build CUDA image
#   ./build-image.sh --cuda --no-cache                   # Build without cache
#   LLAMA_REF=b1234 ./build-image.sh --cuda             # Pin llama.cpp to a commit hash
#   LLAMA_REF=v1.2.3 ./build-image.sh --cuda            # Pin llama.cpp to a tag
#   AUDIOCPP_REF=main ./build-image.sh --cuda           # Pin audio.cpp to a branch
#   LS_VERSION=170 ./build-image.sh --cuda              # Override llama-swap version
#

set -euo pipefail

BACKEND="cuda"
NO_CACHE=false

# Component toggles: 1 = build into the image, 0 = skip.
# The matching INCLUDE_* env vars seed the defaults, CLI flags override them.
INCLUDE_LLAMA="${INCLUDE_LLAMA:-1}"
# audio.cpp is opt-in (default off): no live config entry invokes
# audiocpp_server / audiocpp_cli (TTS runs in the separate Qwen3-TTS
# container, ASR in the llama.cpp-served Qwen3-ASR-1.7B).
INCLUDE_AUDIOCPP="${INCLUDE_AUDIOCPP:-1}"
INCLUDE_LLAMA_SWAP="${INCLUDE_LLAMA_SWAP:-1}"
INCLUDE_VLLM="${INCLUDE_VLLM:-1}"
# vLLM add-ons are opt-in (default off, like SD): unused by the live config,
# and vllm-omni's stable track lags vLLM's versioning.
INCLUDE_VLLM_OMNI="${INCLUDE_VLLM_OMNI:-0}"
# SGLang is opt-in (default off): vLLM covers the same models (Ornith verified
# for text/tools/images), and its ~9.5 GB venv crowded the docker disk.
INCLUDE_SGLANG="${INCLUDE_SGLANG:-0}"
INCLUDE_STRATA="${INCLUDE_STRATA:-1}"
# Qwen4-35B-A3B's q4_lite shape engine. On by default: it is the model that
# replaces the 27B, and the component comes from the signed release package the
# Strata build already resolves (no second geometry compile). --no-q4lite for an
# offline runner or a release whose feed has no q4_lite package for the CUDA major.
INCLUDE_Q4LITE="${INCLUDE_Q4LITE:-1}"
# Qwen4-35B-A3B on the TP engine: the q4_lite shape COMPILED from the source
# (the main engine built for that geometry) as qwen4-tp. It replaces the
# signed release package (INCLUDE_Q4LITE), which no longer ships a CUDA
# q4_lite package and never carried the tensor+expert parallel path.
STRATA_BUILD_Q4LITE_TP="${STRATA_BUILD_Q4LITE_TP:-0}"
# NemoChonk-Nano-95B-A7B (Mistral 5 Nano) runs on the nemochonk geometry, a
# program of its own (strata-nemochonk). It comes from the same signed release
# package the Strata build already resolves, so it costs no compile time.
# --no-nemochonk for an offline runner or a release whose feed has no
# nemochonk package for the CUDA major.
INCLUDE_NEMOCHONK="${INCLUDE_NEMOCHONK:-1}"
# Tela (MiniMax-H3 / Ideogram 4.6 / upscalers): a prebuilt release archive, no
# compile. It replaces stable-diffusion in this image, so the two are never both
# on. TELA_VERSION pins the release; TELA_CUDA picks the archive flavor.
INCLUDE_TELA="${INCLUDE_TELA:-1}"
TELA_VERSION="${TELA_VERSION:-latest}"
TELA_CUDA="${TELA_CUDA:-cu134}"
INCLUDE_STRATA_RUNTIME="${INCLUDE_STRATA_RUNTIME:-1}"
STRATA_BUILD_ENGINE="${STRATA_BUILD_ENGINE:-0}"
# SD is opt-in (default off): nothing is built unless explicitly requested.
INCLUDE_SD="${INCLUDE_SD:-0}"
# hs-decide is opt-in (default off): Hindsight's 0.8B decision model. Runs on
# llama.cpp through a ctypes shim (shared-lib llama.cpp + libhs_decide_llama.so),
# so no torch and no CUDA-torch install - it costs the image the shared libs,
# not 5.9 GB.
INCLUDE_HSDECIDE="${INCLUDE_HSDECIDE:-0}"
# The shim project is followed at its branch head on every build, never pinned:
# it is small (one .cpp + one server.py) and a pin would rot silently. Point
# HSDECIDE_SHIM_REF at a tag/commit when a build must be reproducible.
HSDECIDE_SHIM_REF="${HSDECIDE_SHIM_REF:-main}"
# Basalt-Ampere: the Ampere (sm_86) fork of the Basalt engine, compiled from
# source for the two shapes this image serves (Qwen4-35B-A3B and the Mistral 5
# Nano). OFF by default: the engine is built only when it is asked for
# (--basalt, or INCLUDE_BASALT=1). The two model switches say which models the
# engine is compiled with, and each one also decides whether the matching
# llama-swap entry is in the config.
INCLUDE_BASALT="${INCLUDE_BASALT:-0}"
BASALT_QWEN4="${BASALT_QWEN4:-0}"
BASALT_MISTRAL5="${BASALT_MISTRAL5:-0}"
# The Basalt-Ampere source to build. Empty = the newest GitHub release
# (releases/latest), resolved at build time; a tag, branch or commit pins it.
BASALT_REF="${BASALT_REF:-}"
# The rootless variant (container runs as an unprivileged user) is a separate
# image layered on top of the main one. It re-chowns ~20 GB of venv files,
# which Docker turns into a full extra copy of them in a new layer. Nothing
# on this box consumes it, so it is opt-in.
# The rootless variant was removed: re-chowning the venvs cost a full extra layer.

for arg in "$@"; do
    case $arg in
        --cuda)
            BACKEND="cuda"
            ;;
        --no-cache)
            NO_CACHE=true
            ;;
        --no-llama)
            INCLUDE_LLAMA=0
            ;;
        --no-audiocpp)
            INCLUDE_AUDIOCPP=0
            ;;
        --audiocpp)
            INCLUDE_AUDIOCPP=1
            ;;
        --rootless)
            echo "NOTE: --rootless is gone: the image ships root-only now. Ignoring."
            ;;
        --no-llama-swap)
            INCLUDE_LLAMA_SWAP=0
            ;;
        --no-vllm)
            INCLUDE_VLLM=0
            ;;
        --vllm-omni)
            INCLUDE_VLLM_OMNI=1
            ;;
        --no-sglang)
            INCLUDE_SGLANG=0
            ;;
        --sglang)
            INCLUDE_SGLANG=1
            ;;
        --no-strata)
            INCLUDE_STRATA=0
            ;;
        --q4lite)
            INCLUDE_Q4LITE=1
            ;;
        --no-q4lite)
            INCLUDE_Q4LITE=0
            ;;
        --nemochonk)
            INCLUDE_NEMOCHONK=1
            ;;
        --no-nemochonk)
            INCLUDE_NEMOCHONK=0
            ;;
        --tela)
            INCLUDE_TELA=1
            ;;
        --no-tela)
            INCLUDE_TELA=0
            ;;
        --strata-engine)
            STRATA_BUILD_ENGINE=1
            ;;
        --no-strata-engine)
            STRATA_BUILD_ENGINE=0
            ;;
        --strata-runtime)
            INCLUDE_STRATA_RUNTIME=1
            ;;
        --no-strata-runtime)
            INCLUDE_STRATA_RUNTIME=0
            ;;
        --sd)
            INCLUDE_SD=1
            ;;
        --hsdecide)
            INCLUDE_HSDECIDE=1
            ;;
        --basalt)
            INCLUDE_BASALT=1
            ;;
        --no-basalt)
            INCLUDE_BASALT=0
            ;;
        --basalt-qwen4)
            BASALT_QWEN4=1
            ;;
        --no-basalt-qwen4)
            BASALT_QWEN4=0
            ;;
        --basalt-mistral5)
            BASALT_MISTRAL5=1
            ;;
        --no-basalt-mistral5)
            BASALT_MISTRAL5=0
            ;;
        --help|-h)
            echo "Usage: ./build-image.sh [--cuda] [--no-cache] [--no-llama] [--no-audiocpp] [--audiocpp] [--no-llama-swap] [--no-vllm] [--sglang] [--no-sglang] [--no-strata] [--vllm-omni] [--sd] [--hsdecide] [--no-basalt] [--no-basalt-qwen4] [--no-basalt-mistral5]"
            echo ""
            echo "Options:"
            echo "  --cuda      Build the unified CUDA image (default)"
            echo "  --no-cache  Force rebuild without using Docker cache"
            echo "  --help, -h  Show this help message"
            echo ""
            echo "Component switches (default: llama.cpp + llama-swap + Strata Qwen + SD + audio.cpp; vLLM, vLLM-Omni and SGLang are placeholders and stay off):"
            echo "  --no-llama       Skip llama.cpp (CUDA+Vulkan build, slowest stage)"
            echo "  --no-audiocpp    Skip audio.cpp (TTS/ASR binaries + model_specs)"
            echo "  --audiocpp       Opt IN to audio.cpp"
            echo "  --no-llama-swap  Skip the llama-swap binary (image loses its entrypoint!)"
            echo "  --no-vllm        Skip vLLM + its venv (~4.7 GB)"
            echo "  --sglang         Opt IN to SGLang (~9.5 GB venv; off by default, vLLM covers the same models)"
            echo "  --no-sglang      Skip SGLang (already the default)"
            echo "  --no-strata      Skip Strata Qwen engine + venv"
            echo "  --q4lite         Include Qwen4-35B-A3B's q4_lite engine (already the default)"
            echo "  --no-q4lite      Skip Qwen4-35B-A3B's q4_lite engine (requires Strata)"
            echo "  --nemochonk      Include NemoChonk-Nano-95B-A7B's engine (already the default)"
            echo "  --no-nemochonk   Skip NemoChonk-Nano-95B-A7B's engine (requires Strata)"
            echo "  --vllm-omni      Opt IN to vLLM-Omni (version auto-aligned to the vLLM line)"
            echo "  --sd             Opt IN to stable-diffusion.cpp (off by default)"
            echo "  --strata-engine  Compile the Strata main engine (Qwen3.8-Flash-Next shape)"
            echo "  --no-strata-engine  Skip that compile: Qwen4 q4_lite only (default: off)"
            echo "  --tela/--no-tela  Tela (MiniMax-H3 / Ideogram 4.6 / upscalers); replaces stable-diffusion (default: on)"
            echo "  --no-basalt       Skip the Basalt-Ampere engine (Qwen4 + Mistral 5 Nano shapes; the default)"
            echo "  --basalt          Opt IN to the Basalt-Ampere engine (off by default)"
            echo "  --no-basalt-qwen4     Skip the Qwen4-35B-A3B shape in the Basalt engine"
            echo "  --no-basalt-mistral5  Skip the Mistral 5 Nano shape in the Basalt engine"
            echo ""
            echo "Environment variables:"
            echo "  DOCKER_IMAGE_TAG     Set custom image tag (default: infer-images:latest)"
            echo "  LLAMA_REF            Pin llama.cpp to a commit, tag, or branch"
            echo "  AUDIOCPP_REF         Pin audio.cpp to a commit, tag, or branch"
            echo "  LS_VERSION           Override llama-swap version (e.g., '170' or 'latest')"
            echo "  VLLM_OMNI_REF        Pin vLLM-Omni explicitly (default: auto-aligned to VLLM_VERSION)"
            echo "  VLLM_NIGHTLY=1       Install vLLM from the nightly index (main-branch wheels)"
            echo "  INCLUDE_VLLM_OMNI=1  Same as --vllm-omni"
            echo "  INCLUDE_VLLM=0       Same as --no-vllm (likewise for the other components)"
            exit 0
            ;;
    esac
done

DOCKER_IMAGE_TAG="${DOCKER_IMAGE_TAG:-infer-images:latest}"
CACHE_TAG="${CACHE_TAG:-build-cache}"

# The vLLM add-ons only make sense with the vLLM venv itself. Checked AFTER
# CLI parsing so `--no-vllm --vllm-omni` is caught too.
if [[ "$INCLUDE_VLLM" != "1" ]]; then
    if [[ "$INCLUDE_VLLM_OMNI" == "1" ]]; then
        echo "NOTE: --no-vllm removes the vLLM venv entirely; forcing vllm-omni off."
    fi
    INCLUDE_VLLM_OMNI=0
fi

# --no-strata is the master switch: it takes the runtime and every shape with it.
if [[ "$INCLUDE_STRATA" != "1" ]]; then
    if [[ "$STRATA_BUILD_ENGINE" == "1" || "$INCLUDE_Q4LITE" == "1" || "$INCLUDE_NEMOCHONK" == "1" ]]; then
        echo "NOTE: --no-strata removes the whole Strata tree; forcing engine/q4_lite/nemochonk off."
    fi
    STRATA_BUILD_ENGINE=0
    INCLUDE_Q4LITE=0
    INCLUDE_NEMOCHONK=0
    INCLUDE_STRATA_RUNTIME=0
fi

# A shape without the terminal runtime cannot start, so the runtime wins.
if [[ "$INCLUDE_STRATA" == "1" && "$INCLUDE_STRATA_RUNTIME" != "1" && ( "$STRATA_BUILD_ENGINE" == "1" || "$INCLUDE_Q4LITE" == "1" || "$INCLUDE_NEMOCHONK" == "1" ) ]]; then
    echo "NOTE: a Strata shape needs the terminal runtime; forcing INCLUDE_STRATA_RUNTIME=1."
    INCLUDE_STRATA_RUNTIME=1
fi

# INCLUDE_BASALT=0 is the master switch for the Basalt engine: it takes both
# model shapes with it, because the engine is built for exactly those two and
# a build with neither would carry an engine that can serve no pack at all.
if [[ "$INCLUDE_BASALT" != "1" ]]; then
    if [[ "$BASALT_QWEN4" == "1" || "$BASALT_MISTRAL5" == "1" ]]; then
        echo "NOTE: --no-basalt removes the whole Basalt engine; forcing both Basalt model shapes off."
    fi
    BASALT_QWEN4=0
    BASALT_MISTRAL5=0
elif [[ "$BASALT_QWEN4" != "1" && "$BASALT_MISTRAL5" != "1" ]]; then
    # The engine is compiled with the shapes it is asked for, so an engine
    # with neither of them could not serve a pack at all: it is not built.
    echo "NOTE: no Basalt model shape was selected; turning the Basalt engine off."
    INCLUDE_BASALT=0
fi

# Git repository URLs
LLAMA_REPO="https://github.com/ggml-org/llama.cpp.git"
AUDIOCPP_REPO="https://github.com/0xShug0/audio.cpp.git"
LLAMA_SWAP_REPO="https://github.com/mostlygeek/llama-swap.git"

# Resolve a git ref (commit hash, tag, or branch) to a full commit hash.
# Requires only: git, network access to the remote.
resolve_ref() {
    local repo_url="$1"
    local ref="$2"

    # Full 40-char SHA — use as-is
    if [[ "${ref}" =~ ^[0-9a-f]{40}$ ]]; then
        echo "${ref}"
        return
    fi

    # Try tag then branch (exact match). An annotated tag has two refs:
    # refs/tags/X is the tag OBJECT, refs/tags/X^{} is the commit it peels to.
    # Only the peeled commit can be fetched (`git fetch --depth=1 <tag sha>`
    # fails), so it wins whenever the remote publishes one. llama.cpp and
    # audio.cpp both tag annotated releases.
    local hash
    local peeled
    peeled=$(git ls-remote "${repo_url}" "refs/tags/${ref}^{}" 2>/dev/null | head -1 | cut -f1)
    if [[ -n "${peeled}" ]]; then
        echo "${peeled}"
        return
    fi
    hash=$(git ls-remote "${repo_url}" "refs/tags/${ref}" "refs/heads/${ref}" 2>/dev/null | head -1 | cut -f1)
    if [[ -n "${hash}" ]]; then
        echo "${hash}"
        return
    fi

    # Short hash (7+ chars): scan all refs for a SHA with this prefix
    if [[ "${ref}" =~ ^[0-9a-f]{7,}$ ]]; then
        hash=$(git ls-remote "${repo_url}" 2>/dev/null | grep "^${ref}" | head -1 | cut -f1)
        if [[ -n "${hash}" ]]; then
            echo "${hash}"
            return
        fi
    fi

    echo "ERROR: Could not resolve ref '${ref}' for ${repo_url}" >&2
    if [[ "${ref}" =~ ^[0-9a-f]+$ && ${#ref} -lt 7 ]]; then
        echo "  Short hashes must be at least 7 characters (got ${#ref})." >&2
    else
        echo "  Tried: tag, branch, git ls-remote prefix match" >&2
    fi
    echo "  Use a full 40-char SHA, a tag name, a branch name, or a 7+ char short hash." >&2
    return 1
}

# Resolve HEAD of a repo without needing to know the default branch name.
get_latest_hash() {
    git ls-remote "${1}" HEAD 2>/dev/null | head -1 | cut -f1
}

# Resolve a vLLM-Omni version that matches the vLLM major.minor line.
# vllm-omni tracks vLLM's internal APIs, so its version MUST follow the vLLM
# line (0.31.x omni <-> 0.31.x vllm). Taking PyPI's latest *stable* blindly
# caused the 0.30.0-vs-0.31.0 mismatch (RoutedExpertsLists ImportError) —
# the two packages release on independent schedules. Pre-releases count:
# omni frequently ships the matching version as an rc first (0.31.0rc1 for
# vLLM 0.31.0). VLLM_OMNI_REF overrides everything.
# Usage: VLLM_OMNI_REF="" resolve_omni_version "0.31.0"  ->  prints e.g. 0.31.0rc1
resolve_omni_version() {
    local vllm_ver="$1"
    if [[ -n "${VLLM_OMNI_REF:-}" ]]; then
        echo "${VLLM_OMNI_REF}"
        return 0
    fi
    curl -fsSL --max-time 60 https://pypi.org/pypi/vllm-omni/json | \
        VLLM_VER="$vllm_ver" python3 -c '
import json
import os
import re
import sys

vllm_ver = os.environ["VLLM_VER"]
m = re.match(r"^(\d+\.\d+)\.", vllm_ver)
if not m:
    sys.exit("cannot parse vLLM version %r" % vllm_ver)
prefix = m.group(1)  # e.g. "0.31"

try:
    data = json.load(sys.stdin)
except Exception as exc:
    sys.exit("PyPI response not valid JSON: %s" % exc)

cands = []
for ver, files in data["releases"].items():
    if not files:
        continue
    vm = re.match(r"^(\d+\.\d+)\.", ver)
    if vm and vm.group(1) == prefix:
        cands.append(ver)
if not cands:
    sys.exit("no vllm-omni release found for line %s.x (vLLM %s)" % (prefix, vllm_ver))

def vkey(v):
    # "0.31.0rc1" -> ((0,31,0), 0, "rc1"); "0.31.0" -> ((0,31,0), 1, "").
    # A final release (flag 1) sorts AFTER any prerelease of the same numbers
    # (flag 0), so max() prefers the final when it exists.
    m = re.match(r"^(\d+(?:\.\d+)*)(.*)$", v)
    nums = tuple(int(p) for p in m.group(1).split("."))
    rest = m.group(2)
    if rest == "":
        return (nums, 1, "")
    return (nums, 0, rest)

cands.sort(key=vkey)
print(cands[-1])
'
}

echo "=========================================="
echo "llama-swap Unified Build (${BACKEND})"
echo "=========================================="
echo ""

# Resolve the tag of a repo's newest *stable* GitHub release.
# mode=latest: releases/latest (llama.cpp ships plain semver tags only).
# mode=pure:   the newest release whose tag is a bare version (v1.2.3, no
#              suffix). audio.cpp publishes feature variants such as
#              v0.9.8-mr3-acemusic that are newer than v0.9.8 and must never
#              become the default; those are skipped.
# Run #99 (2026-11-04): anonymous api.github.com calls from shared Actions
# runner IPs get random 403 rate-limits, so authenticate with GITHUB_TOKEN
# (the workflow passes it) and retry like resolve_latest_strata_release().
# Prints nothing on failure; the caller falls back to the branch HEAD.
resolve_latest_release_tag() {
    local repo="$1"
    local mode="${2:-latest}"
    local tag="" _try _url _auth=()
    if [[ -n "${GITHUB_TOKEN:-}" ]]; then
        _auth=(-H "Authorization: Bearer ${GITHUB_TOKEN}")
    fi
    for _try in 1 2 3; do
        if [[ "${mode}" == "pure" ]]; then
            # Newest first; take the first tag that is a bare version.
            _url="https://api.github.com/repos/${repo}/releases?per_page=30"
            tag=$(curl -fsSL "${_auth[@]}" "${_url}" 2>/dev/null \
                | tr ',' '\n' \
                | sed -n 's/.*"tag_name": *"\([^"]*\)".*/\1/p' \
                | grep -E '^v?[0-9]+(\.[0-9]+)*$' \
                | head -1) || tag=""
        else
            _url="https://api.github.com/repos/${repo}/releases/latest"
            tag=$(curl -fsSL "${_auth[@]}" "${_url}" 2>/dev/null \
                | tr ',' '\n' \
                | sed -n 's/.*"tag_name": *"\([^"]*\)".*/\1/p' \
                | head -1) || tag=""
        fi
        [[ -n "${tag}" ]] && break
        echo "WARN: resolve latest release tag for ${repo} failed (attempt ${_try}/3), retrying" >&2
        sleep 10
    done
    echo "${tag}"
}

# Resolve llama.cpp ref (skipped entirely when the component is disabled).
# Unpinned builds follow llama.cpp's newest stable release instead of master
# HEAD, so every build names a version. LLAMA_REF still pins explicitly; the
# workflow seeds LLAMA_REF=master for push/schedule builds, and a branch name
# is the old "track HEAD" behaviour, so it counts as unpinned here.
if [[ "$INCLUDE_LLAMA" != "1" ]]; then
    echo "llama.cpp: skipped (INCLUDE_LLAMA=0)"
    LLAMA_HASH="disabled"
else
    LLAMA_PIN="${LLAMA_REF:-}"
    case "${LLAMA_PIN}" in
        master|main|HEAD|latest) LLAMA_PIN="" ;;
    esac
    if [[ -n "${LLAMA_PIN}" ]]; then
        LLAMA_HASH=$(resolve_ref "${LLAMA_REPO}" "${LLAMA_PIN}") || exit 1
        echo "llama.cpp: ${LLAMA_PIN} -> ${LLAMA_HASH}"
    else
        LLAMA_RELEASE_TAG=$(resolve_latest_release_tag "ggml-org/llama.cpp" latest)
        LLAMA_HASH=""
        if [[ -n "${LLAMA_RELEASE_TAG}" ]]; then
            LLAMA_HASH=$(resolve_ref "${LLAMA_REPO}" "${LLAMA_RELEASE_TAG}" 2>/dev/null) || LLAMA_HASH=""
        fi
        if [[ -n "${LLAMA_HASH}" ]]; then
            echo "llama.cpp: release ${LLAMA_RELEASE_TAG} -> ${LLAMA_HASH}"
        else
            echo "WARN: could not resolve llama.cpp's latest release; falling back to the master HEAD (unpinned, not reproducible)." >&2
            LLAMA_HASH=$(get_latest_hash "${LLAMA_REPO}")
            if [[ -z "${LLAMA_HASH}" ]]; then
                echo "ERROR: Could not determine latest commit for llama.cpp" >&2
                exit 1
            fi
            echo "llama.cpp: latest HEAD: ${LLAMA_HASH} (release lookup failed)"
        fi
    fi
fi

# Resolve audio.cpp ref (skipped entirely when the component is disabled).
# Same rule as llama.cpp, plus the pure-version filter: audio.cpp's newest
# release is a feature variant (v0.9.8-mr3-acemusic), so the newest bare
# version tag wins. AUDIOCPP_REF=main (the workflow default) counts as unpinned.
if [[ "$INCLUDE_AUDIOCPP" != "1" ]]; then
    echo "audio.cpp: skipped (INCLUDE_AUDIOCPP=0)"
    AUDIOCPP_HASH="disabled"
else
    AUDIOCPP_PIN="${AUDIOCPP_REF:-}"
    case "${AUDIOCPP_PIN}" in
        master|main|HEAD|latest) AUDIOCPP_PIN="" ;;
    esac
    if [[ -n "${AUDIOCPP_PIN}" ]]; then
        AUDIOCPP_HASH=$(resolve_ref "${AUDIOCPP_REPO}" "${AUDIOCPP_PIN}") || exit 1
        echo "audio.cpp: ${AUDIOCPP_PIN} -> ${AUDIOCPP_HASH}"
    else
        AUDIOCPP_RELEASE_TAG=$(resolve_latest_release_tag "0xShug0/audio.cpp" pure)
        AUDIOCPP_HASH=""
        if [[ -n "${AUDIOCPP_RELEASE_TAG}" ]]; then
            AUDIOCPP_HASH=$(resolve_ref "${AUDIOCPP_REPO}" "${AUDIOCPP_RELEASE_TAG}" 2>/dev/null) || AUDIOCPP_HASH=""
        fi
        if [[ -n "${AUDIOCPP_HASH}" ]]; then
            echo "audio.cpp: release ${AUDIOCPP_RELEASE_TAG} -> ${AUDIOCPP_HASH}"
        else
            echo "WARN: could not resolve audio.cpp's latest release; falling back to the main HEAD (unpinned, not reproducible)." >&2
            AUDIOCPP_HASH=$(get_latest_hash "${AUDIOCPP_REPO}")
            if [[ -z "${AUDIOCPP_HASH}" ]]; then
                echo "ERROR: Could not determine latest commit for audio.cpp" >&2
                exit 1
            fi
            echo "audio.cpp: latest HEAD: ${AUDIOCPP_HASH} (release lookup failed)"
        fi
    fi
fi

# Resolve llama-swap ref (skipped entirely when the component is disabled)
if [[ "$INCLUDE_LLAMA_SWAP" != "1" ]]; then
    echo "llama-swap: skipped (INCLUDE_LLAMA_SWAP=0)"
    LS_HASH="disabled"
elif [[ -n "${LS_VERSION:-}" ]]; then
    LS_HASH=$(resolve_ref "${LLAMA_SWAP_REPO}" "${LS_VERSION}") || exit 1
    echo "llama-swap: ${LS_VERSION} -> ${LS_HASH}"
else
    LS_HASH=$(get_latest_hash "${LLAMA_SWAP_REPO}")
    if [[ -z "${LS_HASH}" ]]; then
        echo "ERROR: Could not determine latest commit for llama-swap" >&2
        exit 1
    fi
    echo "llama-swap: latest HEAD: ${LS_HASH}"
fi

# Resolve Strata's newest GitHub release tag. Run #99 (2026-11-04): anonymous
# api.github.com calls from shared Actions runner IPs get random 403 rate-limits.
# Authenticate when a token is available (the workflow passes GITHUB_TOKEN) and
# retry before giving up.
# Tela ships prebuilt release archives, so the build follows the newest tag the
# same way every other component here follows its upstream. Anonymous
# api.github.com calls from shared runner IPs get 403, so the token is used when
# the workflow provides one.
resolve_latest_tela_release() {
    local tag="" _try _tela_url
    for _try in 1 2 3; do
        _tela_url="https://api.github.com/repos/sfumato-ai/tela/releases/latest"
        if [[ -n "${GITHUB_TOKEN}" ]]; then
            tag=$(curl -fsSL -H "Authorization: Bearer ${GITHUB_TOKEN}" "${_tela_url}" \
                | python3 -c 'import json,sys; print(json.load(sys.stdin)["tag_name"])')
        else
            tag=$(curl -fsSL "${_tela_url}" \
                | python3 -c 'import json,sys; print(json.load(sys.stdin)["tag_name"])')
        fi
        [[ -n "$tag" ]] && break
        echo "WARN: resolve Tela release tag failed (attempt ${_try}/3), retrying" >&2
        sleep 10
    done
    echo "$tag"
}

resolve_latest_strata_release() {
    local tag="" _try _strata_url
    for _try in 1 2 3; do
        _strata_url="https://api.github.com/repos/Niko1221/Strata/releases/latest"
        if [[ -n "${GITHUB_TOKEN}" ]]; then
            tag=$(curl -fsSL -H "Authorization: Bearer ${GITHUB_TOKEN}" "${_strata_url}" \
                | python3 -c 'import json,sys; print(json.load(sys.stdin)["tag_name"])')
        else
            tag=$(curl -fsSL "${_strata_url}" \
                | python3 -c 'import json,sys; print(json.load(sys.stdin)["tag_name"])')
        fi
        [[ -n "${tag}" ]] && break
        echo "WARN: resolve Strata release tag failed (attempt ${_try}/3), retrying" >&2
        sleep 10
    done
    echo "${tag}"
}

# Resolve the Tela release the image ships. "latest" follows the newest tag,
# the same way every other component here follows its upstream; a caller can
# pin a tag instead.
if [[ "$INCLUDE_TELA" == "1" ]]; then
    if [[ "$TELA_VERSION" == "latest" || "$TELA_VERSION" == "release" ]]; then
        TELA_VERSION=$(resolve_latest_tela_release)
        [[ -n "$TELA_VERSION" ]] || {
            echo "ERROR: could not resolve the latest Tela release tag" >&2; exit 1; }
        echo "tela: latest release -> ${TELA_VERSION}"
    fi
fi

# Resolve Strata ref. Always "latest" unless a caller overrides it: follow
# Strata's newest GitHub release so every build (manual, push, and the 3-day
# cron) picks up the current engine without anyone remembering to bump a pin.
# The Strata source this image builds from. It is a FORK, not upstream: the
# Qwen4 TP engine (two-card tensor+expert parallelism) exists upstream only as
# the community PR Niko1221/Strata#9420, merged onto upstream v0.2.35 on this
# fork (branch ep2-on-main). The terminal/ tree comes from the same commit,
# so the engine and the server never disagree (install-strata.sh hashes both).
STRATA_REPO="${STRATA_REPO:-https://github.com/Niko1221/Strata.git}"
STRATA_REF="${STRATA_REF:-latest}"
STRATA_RELEASE_TAG=""
if [[ "$INCLUDE_STRATA" != "1" ]]; then
    echo "strata: skipped (INCLUDE_STRATA=0)"
    STRATA_HASH="disabled"
else
    if [[ "${STRATA_REF}" == "latest" || "${STRATA_REF}" == "release" ]]; then
        STRATA_REF=$(resolve_latest_strata_release)
        [[ -n "${STRATA_REF}" ]] || {
            echo "ERROR: could not resolve the latest Strata release tag" >&2; exit 1; }
    fi
    STRATA_HASH=$(resolve_ref "${STRATA_REPO}" "${STRATA_REF}") || exit 1
    echo "strata: ${STRATA_REF} -> ${STRATA_HASH}"
    # The q4_lite engine package is a release asset, fetched by tag - the hash has
    # none. Keep the tag when we resolved one ("latest" ends up here as v0.2.27);
    # a caller that pinned a commit leaves it empty and install-strata.sh stops
    # with the two ways out rather than fetching a package for the wrong engine.
    case "${STRATA_REF}" in
        v[0-9]*) STRATA_RELEASE_TAG="${STRATA_REF}" ;;
    esac
    # A build from a BRANCH has no release assets either: the nightly channel
    # builds Strata's main HEAD, so the shape engine packages (q4_lite,
    # nemochonk) are taken from the newest release instead. They are separate
    # programs from the engine beside it (the qwen4exp and the nemochonk
    # geometries), and the newest released one is the closest match. An
    # explicit commit pin still leaves the tag empty, so install-strata.sh stops
    # loudly rather than pairing an engine with a foreign package.
    if [[ -z "${STRATA_RELEASE_TAG}" && ( "${INCLUDE_Q4LITE}" == "1" || "${INCLUDE_NEMOCHONK}" == "1" ) ]]; then
        # The shape engine packages (q4_lite, nemochonk) are release ASSETS:
        # they come from a published release, never from a branch. So any ref
        # that is not a release tag - a branch on the upstream repo or on our
        # fork, "latest", or a pinned commit - takes the newest published
        # release's packages. They are separate programs from the engine beside
        # them (the qwen4exp and the nemochonk geometries), so the newest
        # released one is the closest match. An explicit commit pin still leaves
        # the tag empty, so install-strata.sh stops loudly rather than pairing an
        # engine with a foreign package.
        if [[ ! "${STRATA_REF}" =~ ^[0-9a-f]{40}$ ]]; then
            STRATA_RELEASE_TAG=$(resolve_latest_strata_release)
            [[ -n "$STRATA_RELEASE_TAG" ]] || {
                echo "ERROR: could not resolve a Strata release tag for the shape engine packages" >&2
                exit 1; }
            echo "strata: shape engine packages (q4_lite, nemochonk) taken from release ${STRATA_RELEASE_TAG}"
        fi
    fi
fi

# Resolve latest vLLM, aligned vLLM-Omni and SGLang versions from PyPI at
# build time. Injecting the version strings as build-args forces BuildKit to
# re-run the uv install layers whenever a version changes, avoiding stale
# cache hits (same pattern used for LLAMA_COMMIT_HASH / AUDIOCPP_COMMIT_HASH
# above). vLLM / SGLang are deliberately NOT locked so images pick up new
# releases; vLLM-Omni IS version-aligned to the vLLM line (see
# resolve_omni_version). Disabled components skip the lookup entirely.
VLLM_VERSION=""
VLLM_OMNI_VERSION=""
SGLANG_VERSION=""
# VLLM_NIGHTLY=1 installs vLLM from the nightly index (wheels built from
# vLLM's main branch, never published on PyPI). The stable path keeps using
# the newest PyPI release.
VLLM_NIGHTLY="${VLLM_NIGHTLY:-0}"
VLLM_NIGHTLY_INDEX="${VLLM_NIGHTLY_INDEX:-https://wheels.vllm.ai/nightly}"
if [[ "$INCLUDE_VLLM" != "1" ]]; then
    echo "vllm: skipped (INCLUDE_VLLM=0)"
    VLLM_VERSION="disabled"
    VLLM_OMNI_VERSION="disabled"
else
    if [[ "$VLLM_NIGHTLY" == "1" ]]; then
        # The index publishes one wheel per commit. The link TEXT carries the
        # plain version (the href is percent-encoded: %2B instead of +), so match
        # on the text between > and < and take the first x86_64 entry. The
        # version string is pinned so BuildKit re-runs this layer whenever the
        # nightly version changes.
        echo "Resolving vLLM nightly version from ${VLLM_NIGHTLY_INDEX} ..."
        VLLM_VERSION=$(curl -fsSL "${VLLM_NIGHTLY_INDEX}/vllm/" \
            | grep -o '>vllm-[^-]*-cp3[0-9]-abi3-manylinux_2_28_x86_64\.whl<' \
            | head -1 \
            | sed -E 's/^>vllm-(.*)-cp3[0-9]-abi3-.*</\1/' || true)
        if [[ -z "$VLLM_VERSION" ]]; then
            echo "ERROR: could not resolve a vLLM nightly wheel from ${VLLM_NIGHTLY_INDEX}" >&2
            exit 1
        fi
        echo "vllm: nightly version: ${VLLM_VERSION}"
        # vLLM-Omni releases are aligned to the vLLM *release* line; there is no
        # Omni build matching a nightly vLLM, so the add-on stays off.
        VLLM_OMNI_VERSION="disabled"
        echo "vllm-omni: skipped (no Omni release is aligned to a nightly vLLM)"
    else
        echo "Resolving vLLM version from PyPI..."
        if ! VLLM_VERSION=$(curl -fsSL https://pypi.org/pypi/vllm/json | python3 -c "import json,sys; print(json.load(sys.stdin)['info']['version'])" 2>&1); then
            echo "ERROR: Failed to resolve vLLM version from PyPI" >&2
            echo "  curl/python output: ${VLLM_VERSION}" >&2
            exit 1
        fi
        echo "vllm: latest PyPI version: ${VLLM_VERSION}"

        if [[ "$INCLUDE_VLLM_OMNI" == "1" ]]; then
            echo "Resolving vLLM-Omni version (aligned to vLLM ${VLLM_VERSION})..."
            if ! VLLM_OMNI_VERSION=$(resolve_omni_version "${VLLM_VERSION}" 2>&1); then
                echo "ERROR: Failed to resolve a vLLM-Omni version aligned to vLLM ${VLLM_VERSION}" >&2
                echo "  resolver output: ${VLLM_OMNI_VERSION}" >&2
                echo "  Pin one explicitly: VLLM_OMNI_REF=0.31.0rc1 ./build-image.sh --cuda --vllm-omni" >&2
                exit 1
            fi
            echo "vllm-omni: aligned version: ${VLLM_OMNI_VERSION}"
        else
            VLLM_OMNI_VERSION="disabled"
            echo "vllm-omni: skipped (INCLUDE_VLLM_OMNI=0)"
        fi
    fi
fi

if [[ "$INCLUDE_SGLANG" != "1" ]]; then
    echo "sglang: skipped (INCLUDE_SGLANG=0)"
    SGLANG_VERSION="disabled"
else
    echo "Resolving SGLang version from PyPI..."
    if ! SGLANG_VERSION=$(curl -fsSL https://pypi.org/pypi/sglang/json | python3 -c "import json,sys; print(json.load(sys.stdin)['info']['version'])" 2>&1); then
        echo "ERROR: Failed to resolve SGLang version from PyPI" >&2
        echo "  curl/python output: ${SGLANG_VERSION}" >&2
        exit 1
    fi
    echo "sglang: latest PyPI version: ${SGLANG_VERSION}"
fi

echo ""
echo "=========================================="
echo "Starting Docker build..."
echo "=========================================="
echo ""

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DOCKERFILE="${DOCKERFILE:-${SCRIPT_DIR}/Dockerfile}"

echo "Components:"
for pair in "llama.cpp:${INCLUDE_LLAMA}" \
            "audio.cpp:${INCLUDE_AUDIOCPP}" \
            "llama-swap:${INCLUDE_LLAMA_SWAP}" \
            "vLLM:${INCLUDE_VLLM}" \
            "vLLM-Omni:${INCLUDE_VLLM_OMNI}" \
            "SGLang:${INCLUDE_SGLANG}" \
            "Strata runtime:${INCLUDE_STRATA_RUNTIME}" \
            "Strata engine:${STRATA_BUILD_ENGINE}" \
            "Qwen4-35B-A3B (TP engine):${STRATA_BUILD_Q4LITE_TP}" \
            "Tela:${INCLUDE_TELA}" \
            "Qwen4-35B-A3B (release pkg):${INCLUDE_Q4LITE}" \
            "NemoChonk-Nano-95B-A7B:${INCLUDE_NEMOCHONK}" \
            "stable-diffusion.cpp:${INCLUDE_SD}" \
            "hs-decide:${INCLUDE_HSDECIDE}" \
            "Basalt engine:${INCLUDE_BASALT}" \
            "Basalt Qwen4-35B-A3B:${BASALT_QWEN4}" \
            "Basalt Mistral 5 Nano:${BASALT_MISTRAL5}"; do
    name="${pair%%:*}"
    val="${pair##*:}"
    if [ "$val" = "1" ]; then
        echo "  $name: included"
    else
        echo "  $name: SKIPPED"
    fi
done
echo ""

BUILD_ARGS=(
    --build-arg "LLAMA_COMMIT_HASH=${LLAMA_HASH}"
    --build-arg "AUDIOCPP_COMMIT_HASH=${AUDIOCPP_HASH}"
    --build-arg "LS_VERSION=${LS_HASH}"
    --build-arg "VLLM_VERSION=${VLLM_VERSION}"
    --build-arg "VLLM_OMNI_VERSION=${VLLM_OMNI_VERSION}"
    --build-arg "VLLM_NIGHTLY=${VLLM_NIGHTLY}"
    --build-arg "SGLANG_VERSION=${SGLANG_VERSION}"
    --build-arg "STRATA_COMMIT_HASH=${STRATA_HASH}"
    --build-arg "STRATA_RELEASE_TAG=${STRATA_RELEASE_TAG}"
    --build-arg "INCLUDE_LLAMA=${INCLUDE_LLAMA}"
    --build-arg "INCLUDE_AUDIOCPP=${INCLUDE_AUDIOCPP}"
    --build-arg "INCLUDE_LLAMA_SWAP=${INCLUDE_LLAMA_SWAP}"
    --build-arg "INCLUDE_VLLM=${INCLUDE_VLLM}"
    --build-arg "INCLUDE_VLLM_OMNI=${INCLUDE_VLLM_OMNI}"
    --build-arg "INCLUDE_SGLANG=${INCLUDE_SGLANG}"
    --build-arg "INCLUDE_STRATA=${INCLUDE_STRATA}"
    --build-arg "INCLUDE_STRATA_RUNTIME=${INCLUDE_STRATA_RUNTIME}"
    --build-arg "STRATA_BUILD_ENGINE=${STRATA_BUILD_ENGINE}"
    --build-arg "INCLUDE_Q4LITE=${INCLUDE_Q4LITE}" \
    --build-arg "STRATA_BUILD_Q4LITE_TP=${STRATA_BUILD_Q4LITE_TP}" \
    --build-arg "INCLUDE_TELA=${INCLUDE_TELA}" \
    --build-arg "TELA_VERSION=${TELA_VERSION}" \
    --build-arg "TELA_CUDA=${TELA_CUDA}" \
    --build-arg "INCLUDE_NEMOCHONK=${INCLUDE_NEMOCHONK}" \
    --build-arg "INCLUDE_SD=${INCLUDE_SD}"
    --build-arg "INCLUDE_HSDECIDE=${INCLUDE_HSDECIDE}"
    --build-arg "HSDECIDE_SHIM_REF=${HSDECIDE_SHIM_REF}"
    --build-arg "INCLUDE_BASALT=${INCLUDE_BASALT}"
    --build-arg "BASALT_QWEN4=${BASALT_QWEN4}"
    --build-arg "BASALT_MISTRAL5=${BASALT_MISTRAL5}"
    --build-arg "BASALT_REF=${BASALT_REF}"
    -f "${DOCKERFILE}"
)
# NOTE: no `-t` here on purpose. Registry (CI) builds push a STAGING tag first
# and only retag the final name after binary verification, so a broken build
# can never land on a tag consumers track (2026-10-19 empty-shell incident).
# The tag for each mode is appended in the branch below.

if [[ "$NO_CACHE" == true ]]; then
    BUILD_ARGS+=(--no-cache)
    echo "Note: Building without cache"
elif [[ "${GITHUB_ACTIONS:-}" == "true" && "${ACT:-}" != "true" ]]; then
    CACHE_REF="ghcr.io/${GITHUB_REPOSITORY:-sebrinass/infer-images}:${CACHE_TAG}"
    BUILD_ARGS+=(
        --cache-from "type=registry,ref=${CACHE_REF}"
        --cache-to "type=registry,ref=${CACHE_REF},mode=max"
    )
    echo "Note: Using registry cache (${CACHE_REF})"
fi

# In CI the target tag is a registry ref (e.g. ghcr.io/...). `--load` would
# materialize the full ~16GB image in the local docker daemon ON TOP of the
# buildx cache (~20GB), which exceeds the runner's disk. Push a STAGING tag
# straight from the build cache, then prune, pull it back, VERIFY, and only
# then retag it locally to the final name — the workflow's push step runs
# AFTER this script, so the final ghcr tag is only ever updated by a verified
# image. Local builds (no registry in the tag) keep using `--load`.
if [[ "${DOCKER_IMAGE_TAG}" == */* ]]; then
    STAGING_TAG="${DOCKER_IMAGE_TAG}-staging"
    echo "Registry tag detected: pushing STAGING (${STAGING_TAG}) first; final tag only after verification"
    DOCKER_BUILDKIT=1 docker buildx build --push -t "${STAGING_TAG}" "${BUILD_ARGS[@]}" "${SCRIPT_DIR}"
    echo "Freeing build cache before pulling staging image for verification..."
    docker buildx prune -af
    docker pull "${STAGING_TAG}"
    # Promote the verified-candidate to the final tag name locally. The actual
    # `docker push` of the final tag happens in the workflow's push step.
    docker tag "${STAGING_TAG}" "${DOCKER_IMAGE_TAG}"
else
    echo "Local tag detected: building with --load"
    DOCKER_BUILDKIT=1 docker buildx build --load -t "${DOCKER_IMAGE_TAG}" "${BUILD_ARGS[@]}" "${SCRIPT_DIR}"
fi

echo ""
echo "=========================================="
echo "Verifying build artifacts..."
echo "=========================================="
echo ""

# Only check binaries for components that were actually built in.
EXPECTED_BINARIES=(llama-swap)
[[ "$INCLUDE_LLAMA" == "1" ]] && EXPECTED_BINARIES+=(llama-server llama-cli)
[[ "$INCLUDE_AUDIOCPP" == "1" ]] && EXPECTED_BINARIES+=(audiocpp_server audiocpp_cli)
[[ "$INCLUDE_VLLM" == "1" ]] && EXPECTED_BINARIES+=(vllm)
[[ "$INCLUDE_TELA" == "1" ]] && EXPECTED_BINARIES+=(tela)
[[ "$INCLUDE_BASALT" == "1" ]] && EXPECTED_BINARIES+=(basalt)

MISSING_BINARIES=()
for binary in "${EXPECTED_BINARIES[@]}"; do
    if ! docker run --rm --entrypoint which "${DOCKER_IMAGE_TAG}" "${binary}" >/dev/null 2>&1; then
        MISSING_BINARIES+=("${binary}")
    fi
  done

if [[ ${#MISSING_BINARIES[@]} -gt 0 ]]; then
    echo "ERROR: Build succeeded but the following binaries are missing:"
    for binary in "${MISSING_BINARIES[@]}"; do
        echo "  - ${binary}"
    done
    echo ""
    echo "Try running with --no-cache flag:"
    echo "  ./build-image.sh --no-cache"
    exit 1
fi

echo "All expected binaries verified: ${EXPECTED_BINARIES[*]}"

# Static verification for the CUDA image (no GPU required).
# Confirms nvcc (fp8 KV cache / FlashInfer JIT), vLLM version, the
# kv-cache-dtype flag, vllm / flashinfer, and the SGLang version.
echo ""
echo "Running static verification (no GPU required)..."
# NOTE: avoid the `vllm` CLI here.  vLLM 0.27 runs device-type inference
# while building the CLI arg parser, which fails without a GPU ("Failed to
# infer device type").  Use direct Python imports / source greps instead.
# Component toggles are passed into the container so the per-component checks
# below can be skipped for components that were not built.
if ! docker run --rm --entrypoint bash \
    -e INCLUDE_VLLM="$INCLUDE_VLLM" -e INCLUDE_VLLM_OMNI="$INCLUDE_VLLM_OMNI" \
    -e INCLUDE_SGLANG="$INCLUDE_SGLANG" -e INCLUDE_STRATA="$INCLUDE_STRATA" \
    -e INCLUDE_STRATA_RUNTIME="$INCLUDE_STRATA_RUNTIME" -e STRATA_BUILD_ENGINE="$STRATA_BUILD_ENGINE" \
    -e INCLUDE_Q4LITE="$INCLUDE_Q4LITE" \
    -e STRATA_BUILD_Q4LITE_TP="$STRATA_BUILD_Q4LITE_TP" \
    -e INCLUDE_NEMOCHONK="$INCLUDE_NEMOCHONK" \
    -e INCLUDE_BASALT="$INCLUDE_BASALT" \
    -e BASALT_QWEN4="$BASALT_QWEN4" \
    -e BASALT_MISTRAL5="$BASALT_MISTRAL5" \
    "${DOCKER_IMAGE_TAG}" -c '
    set -e
    echo "--- nvcc ---"
    nvcc --version | tail -1
    if [ "$INCLUDE_VLLM" = "1" ]; then
        echo "--- vllm version ---"
        /opt/vllm-venv/bin/python -c "import vllm; print(vllm.__version__)"
        echo "--- kv-cache-dtype flag (vllm) ---"
        grep -rhoE -- "--kv-cache-dtype|kv_cache_dtype" /opt/vllm-venv/lib/python3.12/site-packages/vllm/ | sort -u
        echo "--- pip list (vllm/flashinfer) ---"
        /opt/vllm-venv/bin/pip list 2>/dev/null | grep -i -E "vllm|flashinfer"
        echo "--- vllm-omni ---"
        if [ "$INCLUDE_VLLM_OMNI" = "1" ]; then
            /opt/vllm-venv/bin/python -c "import vllm_omni; print(vllm_omni.__version__)"
        else
            echo "vllm-omni: not installed (INCLUDE_VLLM_OMNI=0)"
        fi
        echo "--- flashinfer import ---"
        /opt/vllm-venv/bin/python -c "import flashinfer; print(flashinfer.__version__)"
    else
        echo "vllm: disabled (INCLUDE_VLLM=0)"
    fi
    if [ "$INCLUDE_SGLANG" = "1" ]; then
        echo "--- sglang version ---"
        /opt/sglang-venv/bin/python -c "import sglang; print(sglang.__version__)"
        echo "--- kv-cache-dtype flag (sglang) ---"
        grep -rhoE -- "kv_cache_dtype|kv-cache-dtype" /opt/sglang-venv/lib/python3.12/site-packages/sglang/ | sort -u
        echo "--- sglang pip list ---"
        /opt/sglang-venv/bin/pip list 2>/dev/null | grep -i -E "sglang|torch|numba" | head -5
    else
        echo "sglang: disabled (INCLUDE_SGLANG=0)"
    fi
    echo "--- curand headers in /usr/local/cuda/include (flashinfer JIT) ---"
    if [ "$INCLUDE_VLLM" = "1" ] || [ "$INCLUDE_SGLANG" = "1" ]; then
        if ! ls /usr/local/cuda/include/curand.h >/dev/null 2>&1; then
            echo "ERROR: curand.h missing (flashinfer sampling JIT will fail)" >&2
            exit 1
        fi
        echo "curand.h present; count: $(ls /usr/local/cuda/include/curand*.h 2>/dev/null | wc -l)"
    else
        echo "no python engine enabled, curand check skipped"
    fi
    echo "--- vulkan ICDs (nvidia + intel) ---"
    ls /usr/share/vulkan/icd.d/
    ls /usr/share/vulkan/icd.d/ | grep -iE "nvidia|intel"
    echo "--- AMD (radeon) must be absent ---"
    if ls /usr/share/vulkan/icd.d/ | grep -iq "radeon\|amd"; then
        echo "ERROR: AMD vulkan ICD present, expected removed" >&2
        exit 1
    fi
    if ls /usr/lib/x86_64-linux-gnu/libvulkan_radeon.so >/dev/null 2>&1; then
        echo "ERROR: libvulkan_radeon.so present, expected removed" >&2
        exit 1
    fi
    echo "AMD vulkan driver removed OK"
    echo "--- strata ---"
    if [ "$INCLUDE_STRATA" = "1" ]; then
        if [ "$STRATA_BUILD_ENGINE" = "1" ]; then
            test -x /opt/strata/terminal/engine/strata && echo "strata engine present: $(/opt/strata/terminal/engine/strata --version 2>/dev/null | head -1 || echo ok)"
            main_exe=$(PYTHONPATH=/opt/strata/terminal /opt/strata/terminal/.venv/bin/python -c "from strata_control import engine_component as e; print(e.expand(\"component:strata-engine\", {\"backend\": \"cuda\"}))")
            test -x "$main_exe"
        else
            echo "strata engine: disabled (STRATA_BUILD_ENGINE=0)"
        fi
        if [ -x /opt/strata/terminal/engine/strata-vision ]; then
            echo "--- picture reader ---"
            ldd /opt/strata/terminal/engine/strata-vision | grep -E "libcublas|libcudart" || echo "strata-vision: cpu-only reader (no CUDA runtime)"
            ls -1 /opt/strata/terminal/engine/ | grep "^strata-vision" || true
        else
            echo "strata-vision: not built"
        fi
        if [ "$STRATA_BUILD_Q4LITE_TP" = "1" ]; then
            q4tp_exe=$(PYTHONPATH=/opt/strata/terminal /opt/strata/terminal/.venv/bin/python -c "from strata_control import engine_component as e; print(e.expand(\"component:strata-q4-lite\", dict(backend=\"cuda\")))")
            test -x "$q4tp_exe"
            case "$(basename "$q4tp_exe")" in
                qwen4-tp) ;;
                *) echo "ERROR: expected the qwen4-tp program, got $(basename "$q4tp_exe")" >&2; exit 1 ;;
            esac
            echo "strata-q4-lite (TP): $q4tp_exe"
            ls -1 "$(dirname "$q4tp_exe")"
        else
            echo "strata-q4-lite (TP): disabled (STRATA_BUILD_Q4LITE_TP=0)"
        fi
        if [ "$INCLUDE_Q4LITE" = "1" ]; then
            q4_exe=$(PYTHONPATH=/opt/strata/terminal /opt/strata/terminal/.venv/bin/python -c "from strata_control import engine_component as e; print(e.expand(\"component:strata-q4-lite\", {\"backend\": \"cuda\"}))")
            test -x "$q4_exe"
            # every line of this block lives inside the docker-run bash string,
            # so none of it may carry a single quote: that would end the string
            # early and the whole verification script then fails to parse.
            echo "strata-q4-lite: $q4_exe"
            ls -1 "$(dirname "$q4_exe")"
        else
            echo "strata-q4-lite: disabled (INCLUDE_Q4LITE=0)"
        fi
        if [ "$INCLUDE_NEMOCHONK" = "1" ]; then
            nemo_exe=$(PYTHONPATH=/opt/strata/terminal /opt/strata/terminal/.venv/bin/python -c "from strata_control import engine_component as e; print(e.expand(\"component:strata-nemochonk\", {\"backend\": \"cuda\"}))")
            test -x "$nemo_exe"
            # every line of this block lives inside the docker-run bash string,
            # so none of it may carry a single quote.
            echo "strata-nemochonk: $nemo_exe"
            ls -1 "$(dirname "$nemo_exe")"
        else
            echo "strata-nemochonk: disabled (INCLUDE_NEMOCHONK=0)"
        fi
        /opt/strata/terminal/.venv/bin/python -c "import numpy, jinja2, yaml, requests, tqdm, PIL" && echo "strata venv ok"
    else
        echo "strata: disabled (INCLUDE_STRATA=0)"
    fi
    echo "--- basalt ---"
    if [ "$INCLUDE_BASALT" = "1" ]; then
        # A missing engine or venv must FAIL the verification, not just skip
        # a line: every check here is written as "test ... || exit 1".
        test -x /opt/basalt/bin/basalt || { echo "ERROR: basalt engine missing" >&2; exit 1; }
        test -x /opt/basalt/.venv/bin/python || { echo "ERROR: basalt venv missing" >&2; exit 1; }
        test -d /opt/basalt/serve || { echo "ERROR: basalt serve tree missing" >&2; exit 1; }
        test -d /opt/basalt/tools || { echo "ERROR: basalt tools tree missing" >&2; exit 1; }
        test -d /opt/basalt/data/profiles || { echo "ERROR: basalt data/profiles missing" >&2; exit 1; }
        test -f /opt/basalt/data/flags.toml || { echo "ERROR: basalt data/flags.toml missing" >&2; exit 1; }
        test -f /opt/basalt/uv.lock || { echo "ERROR: basalt uv.lock missing" >&2; exit 1; }
        echo "basalt engine: /opt/basalt/bin/basalt"
        ls -1 /opt/basalt/data/profiles | head -3
        # The venv against uv.lock, with the check upstream ships (serve/doctor.py):
        # every package the lock pins must be installed, at that version. It
        # names what is missing, so a broken venv is a clear error and not a
        # mystery at the first request.
        ( cd /opt/basalt && .venv/bin/python -c "import sys; from serve.doctor import environment_problems; p = environment_problems(); sys.exit(chr(10).join(p) or 0)" ) \
            || { echo "ERROR: basalt venv is not the one uv.lock pins" >&2; exit 1; }
        /opt/basalt/.venv/bin/python -c "import numpy, jinja2, markupsafe, regex, yaml, tqdm, PIL, pypdf, psutil" \
            || { echo "ERROR: basalt venv packages broken" >&2; exit 1; }
        echo "basalt venv: ok"
        if [ "$BASALT_QWEN4" = "1" ]; then
            test -f /opt/basalt/config/qwen4.json || { echo "ERROR: basalt qwen4 config missing" >&2; exit 1; }
            test -s /opt/basalt/data/profiles/qwen4exp-48x512.prof || { echo "ERROR: basalt qwen4 expert profile missing" >&2; exit 1; }
            ( cd /opt/basalt && .venv/bin/python -m serve.config_check /opt/basalt/config/qwen4.json ) \
                || { echo "ERROR: basalt qwen4 config is not valid" >&2; exit 1; }
            echo "basalt qwen4: ok (config + expert profile)"
        else
            echo "basalt qwen4: disabled (BASALT_QWEN4=0)"
        fi
        if [ "$BASALT_MISTRAL5" = "1" ]; then
            test -f /opt/basalt/config/mistral5.json || { echo "ERROR: basalt mistral5 config missing" >&2; exit 1; }
            test -s /opt/basalt/data/profiles/mistral5-72x512.prof || { echo "ERROR: basalt mistral5 expert profile missing" >&2; exit 1; }
            ( cd /opt/basalt && .venv/bin/python -m serve.config_check /opt/basalt/config/mistral5.json ) \
                || { echo "ERROR: basalt mistral5 config is not valid" >&2; exit 1; }
            echo "basalt mistral5: ok (config + expert profile)"
        else
            echo "basalt mistral5: disabled (BASALT_MISTRAL5=0)"
        fi
        echo "--- basalt venv python ---"
        /opt/basalt/.venv/bin/python -c "import sys; print(sys.version.split()[0])"
    else
        echo "basalt: disabled (INCLUDE_BASALT=0)"
    fi
    echo "--- libvulkan_intel.so linked deps ---"
    if ldd /usr/lib/x86_64-linux-gnu/libvulkan_intel.so | grep -qi "not found"; then
        echo "ERROR: libvulkan_intel.so has missing shared library deps" >&2
        exit 1
    fi
    echo "Vulkan ICD check OK"
'; then
    echo "ERROR: Static verification failed for ${DOCKER_IMAGE_TAG}" >&2
    exit 1
fi
echo "Static verification passed."

echo ""
echo "=========================================="

echo ""
echo "=========================================="
echo "Build complete!"
echo "=========================================="
echo ""
echo "Image tags:"
echo "  ${DOCKER_IMAGE_TAG}"
echo ""
echo "Built with:"
echo "  llama.cpp:            ${LLAMA_HASH}"
echo "  audio.cpp:            ${AUDIOCPP_HASH}"
echo "  llama-swap:           $(docker run --rm --entrypoint cat "${DOCKER_IMAGE_TAG}" /versions.txt | grep llama-swap | cut -d' ' -f2-)"
echo "  strata:               $(docker run --rm --entrypoint cat "${DOCKER_IMAGE_TAG}" /versions.txt | grep '^strata:' | cut -d' ' -f2-)"
echo "  basalt:               $(docker run --rm --entrypoint cat "${DOCKER_IMAGE_TAG}" /versions.txt | grep '^basalt:' | cut -d' ' -f2-)"
echo ""
echo "Run with:"
echo "  docker run -it --rm --gpus all ${DOCKER_IMAGE_TAG}"
