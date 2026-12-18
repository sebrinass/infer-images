#!/bin/bash
# Install llama.cpp - clone, build, and install binaries
# Builds a single binary with BOTH CUDA and Vulkan backends enabled, so it
# runs on NVIDIA, AMD and Intel GPUs from the same unified image.
# Usage: ./install-llama.sh <commit_hash>
set -e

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

COMMIT_HASH="${1:-master}"

mkdir -p /install/bin

# Clone and checkout (init-based so cache-mounted /src/llama.cpp/build dir doesn't break clone)
echo "=== Cloning llama.cpp at ${COMMIT_HASH} ==="
mkdir -p /src/llama.cpp
cd /src/llama.cpp
if [ ! -d .git ]; then
    git init
    git remote add origin https://github.com/ggml-org/llama.cpp.git
fi
retry_git git fetch --depth=1 origin "${COMMIT_HASH}"
retry_git git checkout FETCH_HEAD

# Dual backend: CUDA + Vulkan enabled at the same time
CMAKE_FLAGS=(
    -DGGML_NATIVE=OFF
    -DBUILD_SHARED_LIBS=OFF
    -DCMAKE_BUILD_TYPE=Release
    -DCMAKE_C_COMPILER_LAUNCHER=ccache
    -DCMAKE_CXX_COMPILER_LAUNCHER=ccache
    -DLLAMA_BUILD_TESTS=OFF
    -DGGML_LTO=ON
    -DGGML_CUDA_FA_ALL_QUANTS=ON
    -DGGML_CUDA=ON
    -DGGML_CUDA_NCCL=ON
    -DGGML_VULKAN=ON
    "-DCMAKE_CUDA_ARCHITECTURES=${CMAKE_CUDA_ARCHITECTURES:?CMAKE_CUDA_ARCHITECTURES must be set}"
    "-DCMAKE_CUDA_FLAGS=-allow-unsupported-compiler"
    "-DCMAKE_EXE_LINKER_FLAGS=-Wl,-rpath-link,/usr/local/cuda/lib64/stubs -lcuda"
)

# Targets to build.
TARGETS=(llama-cli llama-server)

rm -rf build/CMakeCache.txt build/CMakeFiles 2>/dev/null || true

echo "=== Building llama.cpp (CUDA + Vulkan) ==="
cmake -B build "${CMAKE_FLAGS[@]}"
cmake --build build --config Release -j"$(nproc)" --target "${TARGETS[@]}"

for bin in "${TARGETS[@]}"; do
    if [ ! -f "build/bin/$bin" ]; then
        echo "FATAL: $bin not found in build/bin/" >&2
        exit 1
    fi
    cp "build/bin/$bin" "/install/bin/"
done
echo "=== llama.cpp build complete ==="
ls -la /install/bin/
