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
INCLUDE_AUDIOCPP="${INCLUDE_AUDIOCPP:-0}"
# llama.cpp's llama-tts tool is opt-in (default off): ~128 MB, unused by any
# live model entry.
INCLUDE_LLAMATTS="${INCLUDE_LLAMATTS:-0}"
INCLUDE_LLAMA_SWAP="${INCLUDE_LLAMA_SWAP:-1}"
INCLUDE_VLLM="${INCLUDE_VLLM:-1}"
# vLLM add-ons are opt-in (default off, like SD): unused by the live config,
# and vllm-omni's stable track lags vLLM's versioning.
INCLUDE_VLLM_OMNI="${INCLUDE_VLLM_OMNI:-0}"
INCLUDE_VLLM_GGUF="${INCLUDE_VLLM_GGUF:-0}"
# SGLang is opt-in (default off): vLLM covers the same models (Ornith verified
# for text/tools/images), and its ~9.5 GB venv crowded the docker disk.
INCLUDE_SGLANG="${INCLUDE_SGLANG:-0}"
INCLUDE_STRATA="${INCLUDE_STRATA:-1}"
# Inkling is opt-in (default off): the dual-A2 EP2 build was slower than Qwen
# for long agent sessions. Keep the component available behind --inkling.
INCLUDE_INKLING="${INCLUDE_INKLING:-0}"
# Qwen4-35B-A3B's q4_lite shape engine. On by default: it is the model that
# replaces the 27B, and the component comes from the signed release package the
# Strata build already resolves (no second geometry compile). --no-q4lite for an
# offline runner or a release whose feed has no q4_lite package for the CUDA major.
INCLUDE_Q4LITE="${INCLUDE_Q4LITE:-1}"
# The Ampere-tuned Strata fork (alesha-pro/Strata) as an independent engine
# module: its own path (/opt/strata-sm86), its own terminal tree, its own
# component - the upstream q4_lite package is untouched by it.
# Opt-in as of 2026-12-12: it showed no decode-speed gain on 2x A2 here.
INCLUDE_Q4LITE_SM86="${INCLUDE_Q4LITE_SM86:-0}"
INCLUDE_STRATA_RUNTIME="${INCLUDE_STRATA_RUNTIME:-1}"
STRATA_BUILD_ENGINE="${STRATA_BUILD_ENGINE:-1}"
# Edge0 (edge0-strata, the latent-MoE fork used by the 145B / 120B packs).
# Opt-in (default off) as of 2026-11-16: the 120B pack measured ~14 tok/s on
# 2x A2 and lost to Swift-Qwen3.8-27B on five of six quality benchmarks, so the
# engine is no longer part of the default image. Enable with --edge0.
INCLUDE_EDGE0="${INCLUDE_EDGE0:-0}"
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
        --llamatts)
            INCLUDE_LLAMATTS=1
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
        --vllm-gguf)
            INCLUDE_VLLM_GGUF=1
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
        --inkling)
            INCLUDE_INKLING=1
            ;;
        --no-inkling)
            INCLUDE_INKLING=0
            ;;
        --q4lite)
            INCLUDE_Q4LITE=1
            ;;
        --no-q4lite)
            INCLUDE_Q4LITE=0
            ;;
        --q4lite-sm86)
            INCLUDE_Q4LITE_SM86=1
            ;;
        --no-q4lite-sm86)
            INCLUDE_Q4LITE_SM86=0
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
        --no-edge0)
            INCLUDE_EDGE0=0
            ;;
        --edge0)
            INCLUDE_EDGE0=1
            ;;
        --sd)
            INCLUDE_SD=1
            ;;
        --hsdecide)
            INCLUDE_HSDECIDE=1
            ;;
        --help|-h)
            echo "Usage: ./build-image.sh [--cuda] [--no-cache] [--no-llama] [--no-audiocpp] [--audiocpp] [--llamatts] [--no-llama-swap] [--no-vllm] [--sglang] [--no-sglang] [--no-strata] [--inkling] [--no-inkling] [--edge0] [--no-edge0] [--vllm-omni] [--vllm-gguf] [--sd] [--hsdecide]"
            echo ""
            echo "Options:"
            echo "  --cuda      Build the unified CUDA image (default)"
            echo "  --no-cache  Force rebuild without using Docker cache"
            echo "  --help, -h  Show this help message"
            echo ""
            echo "Component switches (default: llama.cpp + llama-swap + vLLM + Strata Qwen; SGLang, audio.cpp, llama-tts, SD, Inkling and the vLLM add-ons are opt-in):"
            echo "  --no-llama       Skip llama.cpp (CUDA+Vulkan build, slowest stage)"
            echo "  --no-audiocpp    Skip audio.cpp (TTS/ASR binaries + model_specs)"
            echo "  --audiocpp       Opt IN to audio.cpp"
            echo "  --llamatts       Opt IN to llama.cpp's llama-tts tool"
            echo "  --no-llama-swap  Skip the llama-swap binary (image loses its entrypoint!)"
            echo "  --no-vllm        Skip vLLM + its venv (~4.7 GB)"
            echo "  --sglang         Opt IN to SGLang (~9.5 GB venv; off by default, vLLM covers the same models)"
            echo "  --no-sglang      Skip SGLang (already the default)"
            echo "  --no-strata      Skip Strata Qwen engine + venv (also disables Inkling)"
            echo "  --inkling        Opt IN to Inkling-2-Mini (~555 MB component; requires Strata)"
            echo "  --no-inkling     Skip Inkling-2-Mini (already the default)"
            echo "  --q4lite         Include Qwen4-35B-A3B's q4_lite engine (already the default)"
            echo "  --no-q4lite      Skip Qwen4-35B-A3B's q4_lite engine (requires Strata)"
            echo "  --q4lite-sm86     Include the Ampere-tuned Strata fork's q4_lite engine (opt-in; off by default)"
            echo "  --no-q4lite-sm86  Skip that fork (everything else stays as it is)"
            echo "  --edge0          Opt IN to the Edge0 145B/120B engine (~1 GB; off by default)"
            echo "  --no-edge0       Skip the Edge0 engine + venv (~1 GB; already the default)"
            echo "  --vllm-omni      Opt IN to vLLM-Omni (version auto-aligned to the vLLM line)"
            echo "  --vllm-gguf      Opt IN to vllm-gguf-plugin (GGUF models via vLLM)"
            echo "  --sd             Opt IN to stable-diffusion.cpp (off by default)"
            echo "  --strata-engine  Compile the Strata main engine (Qwen3.8-Flash-Next shape)"
            echo "  --no-strata-engine  Skip that compile: Qwen4 q4_lite only (default: on)"
            echo ""
            echo "Environment variables:"
            echo "  DOCKER_IMAGE_TAG     Set custom image tag (default: infer-images:latest)"
            echo "  LLAMA_REF            Pin llama.cpp to a commit, tag, or branch"
            echo "  AUDIOCPP_REF         Pin audio.cpp to a commit, tag, or branch"
            echo "  EDGE0_REF            Pin Edge0 to a commit or tag (default: main HEAD)"
            echo "  LS_VERSION           Override llama-swap version (e.g., '170' or 'latest')"
            echo "  VLLM_OMNI_REF        Pin vLLM-Omni explicitly (default: auto-aligned to VLLM_VERSION)"
            echo "  VLLM_NIGHTLY=1       Install vLLM from the nightly index (main-branch wheels)"
            echo "  INCLUDE_VLLM_OMNI=1  Same as --vllm-omni (likewise INCLUDE_VLLM_GGUF)"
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
    if [[ "$INCLUDE_VLLM_OMNI" == "1" || "$INCLUDE_VLLM_GGUF" == "1" ]]; then
        echo "NOTE: --no-vllm removes the vLLM venv entirely; forcing vllm-omni/gguf off."
    fi
    INCLUDE_VLLM_OMNI=0
    INCLUDE_VLLM_GGUF=0
fi

# --no-strata is the master switch: it takes the runtime and every shape with it.
if [[ "$INCLUDE_STRATA" != "1" ]]; then
    if [[ "$STRATA_BUILD_ENGINE" == "1" || "$INCLUDE_Q4LITE" == "1" || "$INCLUDE_INKLING" == "1" ]]; then
        echo "NOTE: --no-strata removes the whole Strata tree; forcing engine/q4_lite/Inkling off."
    fi
    STRATA_BUILD_ENGINE=0
    INCLUDE_Q4LITE=0
    INCLUDE_INKLING=0
    INCLUDE_STRATA_RUNTIME=0
fi

# Inkling is built by the engine's cmake project, so it needs the engine.
if [[ "$STRATA_BUILD_ENGINE" != "1" && "$INCLUDE_INKLING" == "1" ]]; then
    echo "NOTE: --no-strata-engine cannot build Inkling; forcing Inkling off."
    INCLUDE_INKLING=0
fi

# A shape without the terminal runtime cannot start, so the runtime wins.
if [[ "$INCLUDE_STRATA" == "1" && "$INCLUDE_STRATA_RUNTIME" != "1" && ( "$STRATA_BUILD_ENGINE" == "1" || "$INCLUDE_Q4LITE" == "1" || "$INCLUDE_INKLING" == "1" ) ]]; then
    echo "NOTE: a Strata shape needs the terminal runtime; forcing INCLUDE_STRATA_RUNTIME=1."
    INCLUDE_STRATA_RUNTIME=1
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

    # Try tag then branch (exact match)
    local hash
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

# Resolve llama.cpp ref (skipped entirely when the component is disabled)
if [[ "$INCLUDE_LLAMA" != "1" ]]; then
    echo "llama.cpp: skipped (INCLUDE_LLAMA=0)"
    LLAMA_HASH="disabled"
elif [[ -n "${LLAMA_REF:-}" ]]; then
    LLAMA_HASH=$(resolve_ref "${LLAMA_REPO}" "${LLAMA_REF}") || exit 1
    echo "llama.cpp: ${LLAMA_REF} -> ${LLAMA_HASH}"
else
    LLAMA_HASH=$(get_latest_hash "${LLAMA_REPO}")
    if [[ -z "${LLAMA_HASH}" ]]; then
        echo "ERROR: Could not determine latest commit for llama.cpp" >&2
        exit 1
    fi
    echo "llama.cpp: latest HEAD: ${LLAMA_HASH}"
fi

# Resolve audio.cpp ref (skipped entirely when the component is disabled)
if [[ "$INCLUDE_AUDIOCPP" != "1" ]]; then
    echo "audio.cpp: skipped (INCLUDE_AUDIOCPP=0)"
    AUDIOCPP_HASH="disabled"
elif [[ -n "${AUDIOCPP_REF:-}" ]]; then
    AUDIOCPP_HASH=$(resolve_ref "${AUDIOCPP_REPO}" "${AUDIOCPP_REF}") || exit 1
    echo "audio.cpp: ${AUDIOCPP_REF} -> ${AUDIOCPP_HASH}"
else
    AUDIOCPP_HASH=$(get_latest_hash "${AUDIOCPP_REPO}")
    if [[ -z "${AUDIOCPP_HASH}" ]]; then
        echo "ERROR: Could not determine latest commit for audio.cpp" >&2
        exit 1
    fi
    echo "audio.cpp: latest HEAD: ${AUDIOCPP_HASH}"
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

# Resolve Strata ref. Always "latest" unless a caller overrides it: follow
# Strata's newest GitHub release so every build (manual, push, and the 3-day
# cron) picks up the current engine without anyone remembering to bump a pin.
STRATA_REPO="https://github.com/Niko1221/Strata.git"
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
    # builds Strata's main HEAD, so the q4_lite package is taken from the newest
    # release instead. It is a separate program from the engine beside it (the
    # qwen4exp geometry), and the newest released one is the closest match. An
    # explicit commit pin still leaves the tag empty, so install-strata.sh stops
    # loudly rather than pairing an engine with a foreign package.
    if [[ -z "${STRATA_RELEASE_TAG}" && "${INCLUDE_Q4LITE}" == "1" ]]; then
        case "${STRATA_REF}" in
            main|master|HEAD)
                STRATA_RELEASE_TAG=$(resolve_latest_strata_release)
                [[ -n "${STRATA_RELEASE_TAG}" ]] || {
                    echo "ERROR: could not resolve a Strata release tag for the q4_lite package" >&2
                    exit 1; }
                echo "strata: q4_lite package taken from release ${STRATA_RELEASE_TAG}"
                ;;
        esac
    fi
fi

# Resolve the Ampere-tuned Strata fork's ref. The fork publishes no releases,
# so its branch head IS the version: every build (manual, push, and the 3-day
# cron) takes the newest commit - that is the auto-follow. Pin STRATA_SM86_REF
# to a commit when a build must be reproducible.
SM86_REPO="https://github.com/alesha-pro/Strata.git"
STRATA_SM86_REF="${STRATA_SM86_REF:-main}"
if [[ "$INCLUDE_Q4LITE_SM86" != "1" ]]; then
    echo "strata-sm86: skipped (INCLUDE_Q4LITE_SM86=0)"
    STRATA_SM86_HASH="disabled"
else
    STRATA_SM86_HASH=$(resolve_ref "${SM86_REPO}" "${STRATA_SM86_REF}") || exit 1
    echo "strata-sm86: ${STRATA_SM86_REF} -> ${STRATA_SM86_HASH}"
fi

# Resolve the Edge0 ref. Default: HEAD of the repository (the project ships
# nearly every day and the models, not the engine, are what a release pins).
# Pin EDGE0_REF to a commit when a build must be reproducible - a bad HEAD
# would otherwise fail the whole image build.
EDGE0_REPO="https://github.com/Edge0-AI/Edge0.git"
EDGE0_REF="${EDGE0_REF:-latest}"
if [[ "$INCLUDE_EDGE0" != "1" ]]; then
    echo "edge0: skipped (INCLUDE_EDGE0=0)"
    EDGE0_HASH="disabled"
else
    if [[ "${EDGE0_REF}" == "latest" || "${EDGE0_REF}" == "main" ]]; then
        EDGE0_HASH=$(get_latest_hash "${EDGE0_REPO}")
        [[ -n "${EDGE0_HASH}" ]] || { echo "ERROR: could not determine latest commit for Edge0" >&2; exit 1; }
        echo "edge0: main HEAD: ${EDGE0_HASH}"
    else
        EDGE0_HASH=$(resolve_ref "${EDGE0_REPO}" "${EDGE0_REF}") || exit 1
        echo "edge0: ${EDGE0_REF} -> ${EDGE0_HASH}"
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
            "llama-tts:${INCLUDE_LLAMATTS}" \
            "audio.cpp:${INCLUDE_AUDIOCPP}" \
            "llama-swap:${INCLUDE_LLAMA_SWAP}" \
            "vLLM:${INCLUDE_VLLM}" \
            "vLLM-Omni:${INCLUDE_VLLM_OMNI}" \
            "vLLM-GGUF-plugin:${INCLUDE_VLLM_GGUF}" \
            "SGLang:${INCLUDE_SGLANG}" \
            "Strata runtime:${INCLUDE_STRATA_RUNTIME}" \
            "Strata engine:${STRATA_BUILD_ENGINE}" \
            "Inkling-2-Mini:${INCLUDE_INKLING}" \
            "Qwen4-35B-A3B:${INCLUDE_Q4LITE}" \
            "Qwen4-35B-A3B sm86 fork:${INCLUDE_Q4LITE_SM86}" \
            "Edge0:${INCLUDE_EDGE0}" \
            "stable-diffusion.cpp:${INCLUDE_SD}" \
            "hs-decide:${INCLUDE_HSDECIDE}"; do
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
    --build-arg "EDGE0_COMMIT_HASH=${EDGE0_HASH}"
    --build-arg "INCLUDE_LLAMA=${INCLUDE_LLAMA}"
    --build-arg "INCLUDE_AUDIOCPP=${INCLUDE_AUDIOCPP}"
    --build-arg "INCLUDE_LLAMATTS=${INCLUDE_LLAMATTS}"
    --build-arg "INCLUDE_LLAMA_SWAP=${INCLUDE_LLAMA_SWAP}"
    --build-arg "INCLUDE_VLLM=${INCLUDE_VLLM}"
    --build-arg "INCLUDE_VLLM_OMNI=${INCLUDE_VLLM_OMNI}"
    --build-arg "INCLUDE_VLLM_GGUF=${INCLUDE_VLLM_GGUF}"
    --build-arg "INCLUDE_SGLANG=${INCLUDE_SGLANG}"
    --build-arg "INCLUDE_STRATA=${INCLUDE_STRATA}"
    --build-arg "INCLUDE_STRATA_RUNTIME=${INCLUDE_STRATA_RUNTIME}"
    --build-arg "STRATA_BUILD_ENGINE=${STRATA_BUILD_ENGINE}"
    --build-arg "INCLUDE_INKLING=${INCLUDE_INKLING}"
    --build-arg "INCLUDE_Q4LITE=${INCLUDE_Q4LITE}" \
    --build-arg "STRATA_SM86_REF=${STRATA_SM86_HASH}"
    --build-arg "INCLUDE_Q4LITE_SM86=${INCLUDE_Q4LITE_SM86}"
    --build-arg "INCLUDE_EDGE0=${INCLUDE_EDGE0}"
    --build-arg "INCLUDE_SD=${INCLUDE_SD}"
    --build-arg "INCLUDE_HSDECIDE=${INCLUDE_HSDECIDE}"
    --build-arg "HSDECIDE_SHIM_REF=${HSDECIDE_SHIM_REF}"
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
# kv-cache-dtype flag, vllm / flashinfer / gguf, and the SGLang version.
echo ""
echo "Running static verification (no GPU required)..."
# NOTE: avoid the `vllm` CLI here.  vLLM 0.27 runs device-type inference
# while building the CLI arg parser, which fails without a GPU ("Failed to
# infer device type").  Use direct Python imports / source greps instead.
# Component toggles are passed into the container so the per-component checks
# below can be skipped for components that were not built.
if ! docker run --rm --entrypoint bash \
    -e INCLUDE_VLLM="$INCLUDE_VLLM" -e INCLUDE_VLLM_OMNI="$INCLUDE_VLLM_OMNI" -e INCLUDE_VLLM_GGUF="$INCLUDE_VLLM_GGUF" \
    -e INCLUDE_SGLANG="$INCLUDE_SGLANG" -e INCLUDE_STRATA="$INCLUDE_STRATA" -e INCLUDE_INKLING="$INCLUDE_INKLING" \
    -e INCLUDE_STRATA_RUNTIME="$INCLUDE_STRATA_RUNTIME" -e STRATA_BUILD_ENGINE="$STRATA_BUILD_ENGINE" \
    -e INCLUDE_Q4LITE="$INCLUDE_Q4LITE" -e INCLUDE_Q4LITE_SM86="$INCLUDE_Q4LITE_SM86" \
    -e INCLUDE_EDGE0="$INCLUDE_EDGE0" \
    "${DOCKER_IMAGE_TAG}" -c '
    set -e
    echo "--- nvcc ---"
    nvcc --version | tail -1
    if [ "$INCLUDE_VLLM" = "1" ]; then
        echo "--- vllm version ---"
        /opt/vllm-venv/bin/python -c "import vllm; print(vllm.__version__)"
        echo "--- kv-cache-dtype flag (vllm) ---"
        grep -rhoE -- "--kv-cache-dtype|kv_cache_dtype" /opt/vllm-venv/lib/python3.12/site-packages/vllm/ | sort -u
        echo "--- pip list (vllm/flashinfer[/gguf]) ---"
        if [ "$INCLUDE_VLLM_GGUF" = "1" ]; then
            /opt/vllm-venv/bin/pip list 2>/dev/null | grep -i -E "vllm|flashinfer|gguf"
        else
            /opt/vllm-venv/bin/pip list 2>/dev/null | grep -i -E "vllm|flashinfer"
            echo "vllm-gguf-plugin: not installed (INCLUDE_VLLM_GGUF=0)"
        fi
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
        if [ "$INCLUDE_INKLING" = "1" ]; then
            ink_exe=$(PYTHONPATH=/opt/strata/terminal /opt/strata/terminal/.venv/bin/python -c "from strata_control import engine_component as e; print(e.expand(\"component:strata-inkling\", {\"backend\": \"cuda\"}))")
            test -x "$ink_exe"
            "$ink_exe" --version
        else
            echo "strata-inkling: disabled (INCLUDE_INKLING=0)"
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
        /opt/strata/terminal/.venv/bin/python -c "import numpy, jinja2, yaml, requests, tqdm, PIL" && echo "strata venv ok"
    else
        echo "strata: disabled (INCLUDE_STRATA=0)"
    fi
    echo "--- strata sm86 fork ---"
    if [ "$INCLUDE_Q4LITE_SM86" = "1" ]; then
        test -x /opt/strata-sm86/terminal/engine/strata
        echo "sm86 geometry: $(/opt/strata-sm86/terminal/engine/strata --geometry 2>/dev/null | head -1)"
        ls -1 /opt/strata-sm86/terminal/engine/
        /opt/strata-sm86/terminal/.venv/bin/python -c "import numpy, jinja2, yaml, requests, tqdm, PIL" && echo "strata-sm86 venv ok"
        test -x /opt/strata-sm86/run && echo "sm86 launcher present"
    else
        echo "strata-sm86: disabled (INCLUDE_Q4LITE_SM86=0)"
    fi
    echo "--- edge0 ---"
    if [ "$INCLUDE_EDGE0" = "1" ]; then
        test -x /opt/edge0/edge0-strata/build/strata && echo "edge0 engine present"
        test -x /opt/edge0/run && echo "edge0 launcher present"
        /opt/edge0/edge0-strata/.venv/bin/python -c "import numpy, jinja2, yaml, requests, tqdm, PIL, psutil" && echo "edge0 venv ok"
        # generate a config from the shipped template without touching weights
        EDGE0_MODEL=/tmp/none \
        EDGE0_TEMPLATE=/opt/edge0/edge0-strata/edge0/models/edge0-120b.json \
            /opt/edge0/run --check >/dev/null \
            && echo "edge0 launcher check ok"
        ls /opt/edge0/edge0-strata/edge0/models/
    else
        echo "edge0: disabled (INCLUDE_EDGE0=0)"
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
echo "  strata-sm86:          $(docker run --rm --entrypoint cat "${DOCKER_IMAGE_TAG}" /versions.txt | grep '^strata-sm86:' | cut -d' ' -f2-)"
echo "  edge0:                $(docker run --rm --entrypoint cat "${DOCKER_IMAGE_TAG}" /versions.txt | grep '^edge0:' | cut -d' ' -f2-)"
echo ""
echo "Run with:"
echo "  docker run -it --rm --gpus all ${DOCKER_IMAGE_TAG}"
