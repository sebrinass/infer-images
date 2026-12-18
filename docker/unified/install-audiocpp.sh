#!/bin/bash
# Install audio.cpp - clone, build, and install binaries
# Usage: BACKEND=cuda|vulkan ./install-audiocpp.sh <commit_hash_or_branch>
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

COMMIT_HASH="${1:-main}"
BACKEND="${BACKEND:-cuda}"

mkdir -p /install/bin

# Clone and checkout (init-based so cache-mounted /src/audio.cpp/build dir doesn't break clone)
echo "=== Cloning audio.cpp at ${COMMIT_HASH} ==="
mkdir -p /src/audio.cpp
cd /src/audio.cpp
if [ ! -d .git ]; then
    git init
    git remote add origin https://github.com/0xShug0/audio.cpp.git
fi
retry_git git fetch --depth=1 origin "${COMMIT_HASH}"
retry_git git checkout FETCH_HEAD

# Common cmake flags
CMAKE_FLAGS=(
    -DCMAKE_BUILD_TYPE=Release
    # Self-contained build: compile the whole model_specs/*.json catalogs into
    # engine_runtime (generated/model_specs.inc) so audiocpp_cli/server work
    # without a source tree or an external model_specs/ dir. audio.cpp main
    # builds the specs as runtime-only data by default, which would leave the
    # image with bare binaries and no model contract at runtime.
    -DAUDIOCPP_DEPLOYMENT_BUILD=ON
    # Build the full model catalog (all families), not just core.
    # Some downstream models (e.g. qwen3_tts) are only included in full.
    -DAUDIOCPP_MODEL_SET=full
    -DENGINE_ENABLE_LLAMAFILE=ON
    -DENGINE_ENABLE_OPENMP=ON
    -DENGINE_BUILD_EXAMPLES=OFF
    -DENGINE_BUILD_TESTS=OFF
    -DENGINE_BUILD_WARMBENCH=OFF
    -DCMAKE_C_COMPILER_LAUNCHER=ccache
    -DCMAKE_CXX_COMPILER_LAUNCHER=ccache
)

if [ "$BACKEND" = "cuda" ]; then
    CMAKE_FLAGS+=(
        -DENGINE_ENABLE_CUDA=ON
        -DENGINE_ENABLE_CUDA_GRAPHS=ON
        -DENGINE_ENABLE_VULKAN=OFF
        -DENGINE_ENABLE_NATIVE_CPU=OFF
        "-DCMAKE_CUDA_ARCHITECTURES=${CMAKE_CUDA_ARCHITECTURES:?CMAKE_CUDA_ARCHITECTURES must be set}"
        "-DCMAKE_CUDA_FLAGS=-allow-unsupported-compiler"
        "-DCMAKE_EXE_LINKER_FLAGS=-Wl,-rpath-link,/usr/local/cuda/lib64/stubs -lcuda"
    )
elif [ "$BACKEND" = "vulkan" ]; then
    CMAKE_FLAGS+=(
        -DENGINE_ENABLE_CUDA=OFF
        -DENGINE_ENABLE_VULKAN=ON
        -DENGINE_ENABLE_NATIVE_CPU=OFF
    )
fi

TARGETS=(audiocpp_cli audiocpp_server)

# Drop CMake cache + generated spec headers so a changed AUDIOCPP_DEPLOYMENT_BUILD
# (or a changed model_specs catalog) always rebuilds. The build/ dir is a BuildKit
# cache mount, so without this an old configure/output could be reused.
rm -rf build/CMakeCache.txt build/CMakeFiles build/generated 2>/dev/null || true

echo "=== Building audio.cpp for ${BACKEND} ==="
cmake -S . -B build "${CMAKE_FLAGS[@]}"
cmake --build build --config Release -j"$(nproc)" --target "${TARGETS[@]}"

for bin in "${TARGETS[@]}"; do
    if [ ! -f "build/bin/$bin" ]; then
        echo "FATAL: $bin not found in build/bin/" >&2
        exit 1
    fi
    cp "build/bin/$bin" "/install/bin/"
done

# Belt-and-suspenders: also drop the model_specs/*.json catalog into the image.
# The deployment build embeds them in engine_runtime, but shipping the directory
# too gives the CLI/server an external source found via the runtime's upward
# search (install model_specs/<family>.json), so it works even if the embedded
# fallback is unavailable (e.g. model set narrowed to core).
mkdir -p /install/share/audiocpp
rm -rf /install/share/audiocpp/model_specs
cp -r model_specs /install/share/audiocpp/model_specs
echo "=== audio.cpp build complete ==="
ls -la /install/bin/
echo "=== model_specs catalog ==="
ls /install/share/audiocpp/model_specs/ | head -30
