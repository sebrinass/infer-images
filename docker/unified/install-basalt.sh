#!/bin/bash
# Install the Basalt-Ampere engine (dunkman/Basalt-Ampere): the C++/CUDA engine
# for sm_86 plus the Python server and its venv.
#
# This is a SOURCE build, not a release archive: the image's runtime tree is
# the one upstream's own Dockerfile lays down (bin/, serve/, tools/, data/,
# .venv/, pyproject.toml, uv.lock), because the engine finds its install root
# as the directory ABOVE the binary, reads the expert profiles from
# <root>/data/profiles and runs the server with <root>/.venv's python. So the
# tree must be staged under ONE directory and the binary must sit in <root>/bin.
#
# Usage: ./install-basalt.sh <ref>
#   ref: a release tag, a branch or a commit. Empty or "latest" resolves the
#        newest GitHub release (releases/latest) at run time.
#
# Env:
#   BASALT_QWEN4=1      also build the Qwen4-35B-A3B model (id: qwen4exp)
#   BASALT_MISTRAL5=1   also build the Mistral 5 Nano model (id: mistral5)
#   BASALT_ARCH         the CUDA architecture (default 86 = sm_86, the A2 pair)
#   GITHUB_TOKEN        used for the api.github.com release lookup (the
#                       anonymous calls from shared runner IPs get 403s)
#   BASALT_REPO         the source repo (default: the upstream Ampere fork)
#
# The model ids are the ones cmake/models.cmake lists in
# BASALT_BUILTIN_MODELS: a build carries only the models it is asked for, so
# the compile time (the slowest step of this whole image) follows the switches
# instead of always building all twelve model families.
set -euo pipefail

# GitHub sometimes refuses a runner's connection ("Couldn't connect to server",
# "Connection timed out"). One flaky fetch must not kill a build that has
# already spent an hour compiling, so every fetch/clone goes through this.
retry_git() {
    attempt=1
    until "$@"; do
        if [ "$attempt" -ge 8 ]; then
            echo "git failed after ${attempt} attempts: $*" >&2
            return 1
        fi
        attempt=$((attempt + 1))
        echo "git failed (attempt ${attempt}/8), retrying in 20s: $*" >&2
        sleep 20
    done
}

BASALT_REF="${1:-latest}"
BASALT_REPO="${BASALT_REPO:-https://github.com/dunkman/Basalt-Ampere.git}"
BASALT_ARCH="${BASALT_ARCH:-86}"
# The model switches. Both default to 1: this image serves exactly these two
# shapes, and a build with neither of them would carry an engine that can run
# no pack at all.
BASALT_QWEN4="${BASALT_QWEN4:-1}"
BASALT_MISTRAL5="${BASALT_MISTRAL5:-1}"
# The source is built at /opt/basalt, the path the runtime tree has in the
# image. Upstream's own Dockerfile keeps ONE fixed path in both stages and
# says why: the venv's scripts name their absolute path, so a venv built
# elsewhere would point at a folder the image does not have.
SRC=/opt/basalt
INSTALL=/install/basalt

# --- resolve "latest" to the newest release tag ---------------------------------
# Anonymous api.github.com calls from shared Actions runner IPs get random 403
# rate-limits, so the token is used when the caller has one. The lookup is
# retried: one 403 must not turn into a build that follows a branch instead of
# the release the user asked for.
if [ -z "${BASALT_REF}" ] || [ "${BASALT_REF}" = "latest" ] || [ "${BASALT_REF}" = "release" ]; then
    tag=""
    for attempt in 1 2 3; do
        if [ -n "${GITHUB_TOKEN:-}" ]; then
            tag=$(curl -fsSL -H "Authorization: Bearer ${GITHUB_TOKEN}" \
                "https://api.github.com/repos/dunkman/Basalt-Ampere/releases/latest" \
                | python3 -c 'import json,sys; print(json.load(sys.stdin)["tag_name"])' 2>/dev/null) || tag=""
        else
            tag=$(curl -fsSL \
                "https://api.github.com/repos/dunkman/Basalt-Ampere/releases/latest" \
                | python3 -c 'import json,sys; print(json.load(sys.stdin)["tag_name"])' 2>/dev/null) || tag=""
        fi
        [ -n "${tag}" ] && break
        echo "WARN: could not resolve the latest Basalt release (attempt ${attempt}/3), retrying" >&2
        sleep 10
    done
    [ -n "${tag}" ] || {
        echo "ERROR: could not resolve the latest Basalt-Ampere release tag" >&2
        exit 1
    }
    BASALT_REF="${tag}"
    echo "basalt: resolved latest release -> ${BASALT_REF}"
fi

# --- the model list ------------------------------------------------------------
# cmake/models.cmake takes a SEMICOLON-separated list of the architecture ids
# in BASALT_BUILTIN_MODELS ("all" or a subset) and refuses anything else, so
# the list is built here and joined with the separator CMake expects.
models=""
if [ "${BASALT_QWEN4}" = "1" ]; then
    models="${models};qwen4exp"
fi
if [ "${BASALT_MISTRAL5}" = "1" ]; then
    models="${models};mistral5"
fi
models="${models#;}"
if [ -z "${models}" ]; then
    echo "ERROR: neither BASALT_QWEN4 nor BASALT_MISTRAL5 is on: the engine would carry no model" >&2
    exit 1
fi

echo "=== Basalt ${BASALT_REF} (arch ${BASALT_ARCH}, models ${models}) ==="

# --- source --------------------------------------------------------------------
# init-based fetch, like install-strata.sh: a cached /src/Basalt-Ampere from an
# earlier layer must not make the clone fail.
mkdir -p "${SRC}"
cd "${SRC}"
if [ ! -d .git ]; then
    git init
    git remote add origin "${BASALT_REPO}"
fi
retry_git git fetch --depth=1 origin "${BASALT_REF}"
retry_git git checkout -f FETCH_HEAD
# The image needs the sources, not their history.
rm -rf "${SRC}/.git"

# --- the build tools ------------------------------------------------------------
# cmake >= 3.24 and Ninja come from the builder base; GCC 13+ is what the
# sources need and ubuntu24.04's gcc-14 is already the default there.
command -v cmake >/dev/null || { echo "ERROR: cmake is missing" >&2; exit 1; }
command -v ninja >/dev/null || { echo "ERROR: ninja is missing" >&2; exit 1; }
command -v nvcc >/dev/null || { echo "ERROR: nvcc is missing" >&2; exit 1; }

# --- uv -------------------------------------------------------------------------
# The server's Python environment (.venv) is made by the build itself
# (cmake/python_env.cmake runs `uv sync --locked --inexact`), so uv must be on
# PATH. It is installed with pip because the builder base has python3-pip but
# no uv package.
#
# UV_PYTHON=/usr/bin/python3 with UV_PYTHON_PREFERENCE=only-system and
# UV_PYTHON_DOWNLOADS=never is the upstream Dockerfile's own setting, and it is
# NOT optional here: the final stage copies the venv and nothing else, so the
# venv's interpreter must be the SYSTEM python3 of the same ubuntu24.04 base.
# A python uv downloaded into the builder's home would leave the copied venv
# pointing at a file the runtime does not have.
export UV_PYTHON=/usr/bin/python3
export UV_PYTHON_PREFERENCE=only-system
export UV_PYTHON_DOWNLOADS=never
if ! command -v uv >/dev/null; then
    echo "--- installing uv"
    pip install --break-system-packages --no-cache-dir uv
fi
export PATH="/usr/local/bin:${PATH}"
command -v uv >/dev/null || { echo "ERROR: uv is missing after the pip install" >&2; exit 1; }
echo "--- uv: $(uv --version)"

# --- configure ------------------------------------------------------------------
# The upstream build line, with the model list this image wants:
#   -DCMAKE_CUDA_ARCHITECTURES=86 is the A2 pair (sm_86) and is REQUIRED:
#   without it the build silently targets sm_120 and the engine then refuses
#   the card as its main GPU (upstream AGENTS.md).
#   -DBASALT_MODELS carries the two ids; "all" would build twelve model
#   families for hours.
cd "${SRC}"
cmake -S . -B build -G Ninja \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_CUDA_ARCHITECTURES="${BASALT_ARCH}" \
    -DBASALT_MODELS="${models}"

# --- build ----------------------------------------------------------------------
# The compile needs no GPU: the engine is built for sm_86 with no device
# present and nothing runs CUDA during the build.
echo "--- building the engine (no GPU needed)"
if ! cmake --build build -j "$(nproc)"; then
    echo "ERROR: the Basalt build failed" >&2
    echo "       models: ${models}, arch: ${BASALT_ARCH}" >&2
    echo "       re-run with --no-cache and read the CMake/nvcc error above" >&2
    exit 1
fi

# --- stage ----------------------------------------------------------------------
# The runtime tree, exactly the layout upstream's Dockerfile installs: the
# binary in <root>/bin, the server in <root>/serve, the tools it imports in
# <root>/tools, the data it reads (the expert profiles) in <root>/data, the
# venv in <root>/.venv, and the two files that name the environment's
# contents. The engine finds its install root as the directory above the
# binary, so these must land under ONE directory.
rm -rf "${INSTALL}"
mkdir -p "${INSTALL}/bin" "${INSTALL}/serve" "${INSTALL}/tools" "${INSTALL}/data"
cp -a "${SRC}/bin/." "${INSTALL}/bin/"
# The CONTENTS of each tree, not the tree itself: the target directories
# already exist (mkdir -p above), so "cp -a src/data install/data" would copy
# the source INTO the existing directory and stage it as data/data/profiles.
# That is exactly what happened on 2026-12-27: the engine was built fine and
# the image was rejected by the verify stage with "data/profiles MISSING".
cp -a "${SRC}/serve/." "${INSTALL}/serve/"
cp -a "${SRC}/tools/." "${INSTALL}/tools/"
cp -a "${SRC}/data/." "${INSTALL}/data/"
# The two files that name the environment's contents. The venv is checked
# against uv.lock at run time, so a tree without it is a broken tree.
for f in pyproject.toml uv.lock; do
    if [ ! -f "${SRC}/${f}" ]; then
        echo "ERROR: the source tree has no ${f}" >&2
        exit 1
    fi
    cp -a "${SRC}/${f}" "${INSTALL}/"
done
cp -a "${SRC}/.venv" "${INSTALL}/.venv"
# The RESOLVED ref goes next to the engine: "latest" was resolved to a real tag
# at build time, and the image's versions.txt must name that tag - not the word
# "latest", which names nothing a user can pull.
printf '%s\n' "${BASALT_REF}" > "${INSTALL}/BASALT_REF"
[ -f "${SRC}/LICENSE" ] && cp -a "${SRC}/LICENSE" "${INSTALL}/"
[ -f "${SRC}/THIRD_PARTY_LICENSES" ] && cp -a "${SRC}/THIRD_PARTY_LICENSES" "${INSTALL}/"

# The layout is checked HERE, in the build stage: a tree the engine cannot
# read (profiles nested one level too deep, a missing serve tree) is a build
# error, not a runtime surprise. The list is upstream's own COPY list (its
# Dockerfile) plus the two files the engine reads by name: the flag table
# (data/flags.toml, the server's whole option set) and the expert profiles.
for required in \
    "${INSTALL}/bin/basalt" \
    "${INSTALL}/bin/basalt-bench" \
    "${INSTALL}/bin/basalt-device" \
    "${INSTALL}/bin/basalt-vision" \
    "${INSTALL}/serve" \
    "${INSTALL}/tools" \
    "${INSTALL}/data" \
    "${INSTALL}/data/profiles" \
    "${INSTALL}/data/flags.toml" \
    "${INSTALL}/.venv/bin/python" \
    "${INSTALL}/pyproject.toml" \
    "${INSTALL}/uv.lock"; do
    if [ ! -e "${required}" ]; then
        echo "ERROR: the staged tree is missing ${required}" >&2
        echo "       staged layout:" >&2
        ls -R "${INSTALL}" 2>/dev/null | head -30 >&2
        exit 1
    fi
done
# The expert profile of every shape this build carries: the engine reads it
# before any weight loads and refuses the start without it (upstream's
# include/basalt/core/shipped_profiles.hpp names the file it wants).
profiles=""
if [ "${BASALT_QWEN4}" = "1" ]; then
    profiles="${profiles} qwen4exp-48x512.prof"
fi
if [ "${BASALT_MISTRAL5}" = "1" ]; then
    profiles="${profiles} mistral5-72x512.prof"
fi
for prof in ${profiles}; do
    if [ ! -s "${INSTALL}/data/profiles/${prof}" ]; then
        echo "ERROR: the staged tree is missing the expert profile ${prof}" >&2
        echo "       the engine refuses to start a model whose profile is not there" >&2
        exit 1
    fi
done
# A nested copy is the failure this catches: data/data/profiles.
if [ -d "${INSTALL}/data/data" ] || [ -d "${INSTALL}/serve/serve" ]; then
    echo "ERROR: the staged tree has nested directories (data/data or serve/serve)" >&2
    exit 1
fi

# The engine and the server are useless without the venv, so the build fails
# here rather than in the runtime: a missing interpreter is a build error.
[ -x "${INSTALL}/.venv/bin/python" ] || {
    echo "ERROR: the server's venv was not built (no .venv/bin/python)" >&2
    exit 1
}
[ -x "${INSTALL}/bin/basalt" ] || {
    echo "ERROR: the basalt engine was not built (no bin/basalt)" >&2
    exit 1
}
# The venv's interpreter must be the SYSTEM python3 of the runtime stage: a
# python uv downloaded into the builder's home would leave the copied venv
# pointing at a file the runtime does not have.
venv_home=$("${INSTALL}/.venv/bin/python" -c 'import sys; print(sys.base_prefix)' 2>/dev/null || echo "?")
echo "--- venv base prefix: ${venv_home}"

echo "--- staged:"
ls -1 "${INSTALL}/bin"
du -sh "${INSTALL}" "${INSTALL}/.venv"
