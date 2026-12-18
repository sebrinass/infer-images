#!/bin/bash
# Build the hs-decide llama.cpp shim.
#
# Two things get produced here:
#   1. a SHARED-LIB build of llama.cpp (libllama.so + libggml*.so) - the static
#      binaries the image already ships cannot be loaded with ctypes.
#   2. the ctypes shim from the hs-decide-llamacpp project, linked against it.
#
# The llama.cpp SOURCE tree is the one install-llama.sh already cloned into
# /src/llama.cpp: this script only adds a second build dir (build-shared), so no
# second clone and the ccache is warm from the static build.
#
# Deliberately NOT pinned: the shim is fetched from its branch head on every
# build. A pin here would rot silently - the project is small and its API
# surface is one header plus one server.py. Set SHIM_REPO to the fork
# (sebrinass/hs-decide-llamacpp) if the upstream repository ever disappears.
#
# Usage: ./install-hsdecide-llamacpp.sh [shim_ref]
set -e

SHIM_REF="${1:-main}"
SHIM_REPO="${SHIM_REPO:-https://github.com/JohnsonRan/hs-decide-llamacpp.git}"

# GitHub sometimes refuses a runner's connection ("Couldn't connect to server",
# "Connection timed out"). One flaky fetch must not kill a build that has
# already spent hours compiling, so every fetch/clone goes through this.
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

if [ ! -d /src/llama.cpp/include ]; then
    echo "FATAL: /src/llama.cpp is missing - the shim needs llama.cpp's source and headers;" >&2
    echo "       build with INCLUDE_LLAMA=1 when INCLUDE_HSDECIDE=1" >&2
    exit 1
fi

echo "=== Building llama.cpp shared libraries (for the hs-decide shim) ==="
cd /src/llama.cpp
# build-shared is its own tree: BUILD_SHARED_LIBS is a configure-time switch, so
# the static build/ dir cannot be reused for it. Vulkan is left out on purpose -
# the shim only ever runs on CUDA.
cmake -B build-shared \
    -DCMAKE_BUILD_TYPE=Release \
    -DBUILD_SHARED_LIBS=ON \
    -DGGML_NATIVE=OFF \
    -DGGML_CUDA=ON \
    -DGGML_VULKAN=OFF \
    -DGGML_CUDA_NCCL=OFF \
    -DGGML_CUDA_FA_ALL_QUANTS=ON \
    -DLLAMA_BUILD_TESTS=OFF \
    -DLLAMA_BUILD_EXAMPLES=OFF \
    -DLLAMA_BUILD_SERVER=OFF \
    -DLLAMA_CURL=OFF \
    -DCMAKE_C_COMPILER_LAUNCHER=ccache \
    -DCMAKE_CXX_COMPILER_LAUNCHER=ccache \
    "-DCMAKE_CUDA_ARCHITECTURES=${CMAKE_CUDA_ARCHITECTURES:?CMAKE_CUDA_ARCHITECTURES must be set}" \
    "-DCMAKE_CUDA_FLAGS=-allow-unsupported-compiler" \
    "-DCMAKE_EXE_LINKER_FLAGS=-Wl,-rpath-link,/usr/local/cuda/lib64/stubs -lcuda" \
    "-DCMAKE_SHARED_LINKER_FLAGS=-Wl,-rpath-link,/usr/local/cuda/lib64/stubs -lcuda"

cmake --build build-shared -j"$(nproc)" --target llama

mkdir -p /install/hsdecide/lib
find build-shared -name 'lib*.so*' ! -path '*/CMakeFiles/*' -exec cp -a {} /install/hsdecide/lib/ \;

echo "=== Fetching the hs-decide shim (${SHIM_REF} from ${SHIM_REPO}, never pinned) ==="
rm -rf /src/hs-decide-llamacpp
retry_git git clone --depth 1 --branch "${SHIM_REF}" "${SHIM_REPO}" /src/hs-decide-llamacpp

echo "=== Compiling libhs_decide_llama.so ==="
g++ -O3 -shared -fPIC -std=c++17 \
    -I/src/llama.cpp/include \
    -I/src/llama.cpp/ggml/include \
    /src/hs-decide-llamacpp/src/hs_llama_shim.cpp \
    -L/install/hsdecide/lib \
    -Wl,-rpath,'$ORIGIN' \
    -Wl,-rpath-link,/install/hsdecide/lib \
    -Wl,-rpath-link,/usr/local/cuda/lib64/stubs \
    -lllama -lggml \
    -o /install/hsdecide/lib/libhs_decide_llama.so

# The FastAPI front-end that renders prompts with decision.json and calls the shim.
cp /src/hs-decide-llamacpp/src/server.py /install/hsdecide/server.py

echo "=== hs-decide llama.cpp shim built ==="
ls -la /install/hsdecide/lib/
