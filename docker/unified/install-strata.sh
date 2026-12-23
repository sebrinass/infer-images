#!/bin/bash
# Install Strata (source layout engine/ + terminal/) - clone, build the engine
# (sm_86, Tesla A2 pair) and its Python venv.
#
# Since 0.2.16 the Python side (setup.py, requirements*.txt, serve/, strata_cli/)
# lives in terminal/ and ggml is vendored in engine/third_party/strata-ggml, so
# nothing is fetched from llama.cpp any more. The build follows Strata's own
# tools/docker/Dockerfile.src (same cmake configure line), so a later setup.py
# run inside the runtime container recognises the engine and skips recompiling.
#
# Usage: ./install-strata.sh <commit_hash_or_tag>
# Env:   CMAKE_CUDA_ARCHITECTURES (from the image, default 86 = sm_86/A2/3060/3090)
#        STRATA_BUILD_VISION=1 also builds the picture reader (default 0: text
#        only - the first-setup here runs `--vision no`)
#        STRATA_BUILD_VISION_CUDA=1 builds that reader with the CUDA kernels
#        (default 1: the reader Strata's own release packages ship - the same
#        program with cuBLAS, so `--gpu` reads pictures on the card and without
#        it on the CPU, exactly like the CPU-only build)
#        STRATA_BUILD_SPLIT=1 also builds strata-split (2-4 cards; it never
#        activates on a 2x A2 pair, so off by default: it only costs build time)
#        STRATA_BUILD_Q4LITE=1 also stages Qwen4-35B-A3B's q4_lite shape engine
#        (default 1: fetched as the signed package the release ships, not built)
#        STRATA_BUILD_Q4LITE_TP=1 builds Qwen4-35B-A3B's q4_lite shape HERE, from
#        the same source tree, as the TP engine (qwen4-tp: the main engine
#        compiled for the q4_lite geometry, carrying the two-card tensor+expert
#        parallel path). Default 1. INCLUDE_Q4LITE=0 turns the signed package off.
#        STRATA_BUILD_NEMOCHONK=1 also stages NemoChonk-Nano-95B-A7B's nemochonk
#        shape engine (default 1: the signed release package as well, fetched by
#        this image's own fetch-nemochonk.py - upstream's fetch-engines.py does
#        not know that shape)
#
#
# Qwen4-35B-A3B is different: the q4_lite geometry is a SECOND program beside the
# engine (engine/src/q4lite, its own CMake project) that engine/CMakeLists.txt
# never builds, so it is fetched from the same release instead of compiled twice.
# NemoChonk-Nano-95B-A7B (Mistral 5 Nano) is a THIRD program, of its own shape,
# fetched the same way.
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

STRATA_REF="${1:-latest}"
# The release tag STRATA_REF was resolved from, when the caller knew it. build-image.sh
# resolves "latest" once (with a token: anonymous api.github.com calls from shared runner
# IPs get 403) and passes the tag here; this script is otherwise called with a commit hash,
# which has no release assets to fetch the q4_lite package from.
STRATA_RELEASE_TAG="${2:-}"
# The Strata source tree this image is built from. Upstream by default: the
# official release, its signed engine packages and its serve layer. The fork
# (sebrinass/Strata) is only used when the self-built TP engine
# (STRATA_BUILD_Q4LITE_TP=1) is wanted - upstream carries no EP2 at all.
STRATA_REPO="${STRATA_REPO:-https://github.com/Niko1221/Strata.git}"
STRATA_ARCH="${CMAKE_CUDA_ARCHITECTURES:-86}"
STRATA_VISION="${STRATA_BUILD_VISION:-0}"
STRATA_VISION_CUDA="${STRATA_BUILD_VISION_CUDA:-1}"
STRATA_SPLIT="${STRATA_BUILD_SPLIT:-0}"
STRATA_BUILD_Q4LITE="${STRATA_BUILD_Q4LITE:-1}"
# Qwen4-35B-A3B on the TP engine: the q4_lite geometry COMPILED here (the main
# engine built for that shape) instead of fetched as a signed release package.
# Two reasons: the release feed stopped carrying a CUDA q4_lite package, and
# the EP2 path only ever existed in source - no released binary has it.
STRATA_BUILD_Q4LITE_TP="${STRATA_BUILD_Q4LITE_TP:-1}"
STRATA_BUILD_NEMOCHONK="${STRATA_BUILD_NEMOCHONK:-1}"
# 0 = do not compile the main engine (Qwen3.8-Flash-Next shape) and do not ship
# its component. The terminal runtime, the vision encoder and q4_lite stay: a
# build that only serves Qwen4 needs those and nothing else.
STRATA_BUILD_ENGINE="${STRATA_BUILD_ENGINE:-1}"
SRC=/src/Strata
VENV="${SRC}/terminal/.venv"

# exported: the staging heredoc below runs as a child process and reads these
export STRATA_ARCH STRATA_VISION STRATA_VISION_CUDA STRATA_SPLIT STRATA_BUILD_Q4LITE STRATA_BUILD_Q4LITE_TP STRATA_BUILD_NEMOCHONK STRATA_BUILD_ENGINE
# this script's own folder: fetch-nemochonk.py lives beside it
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

# Never pin Strata: an empty or "latest" ref is resolved to the newest release
# tag here, so even a direct call (or a build that forgets to pass a hash) picks
# up the current engine instead of a stale hardcoded one.
if [ -z "${STRATA_REF}" ] || [ "${STRATA_REF}" = "latest" ] || [ "${STRATA_REF}" = "release" ]; then
    STRATA_REF=$(curl -fsSL https://api.github.com/repos/Niko1221/Strata/releases/latest \
        | python3 -c 'import json,sys; print(json.load(sys.stdin)["tag_name"])' 2>/dev/null) \
        || { echo "WARN: could not resolve latest Strata release, falling back to main HEAD" >&2; STRATA_REF=main; }
    echo "strata: resolved latest release -> ${STRATA_REF}"
fi

echo "=== Strata ${STRATA_REF} (arch ${STRATA_ARCH}, vision ${STRATA_VISION}, vision-cuda ${STRATA_VISION_CUDA}, split ${STRATA_SPLIT}, q4lite ${STRATA_BUILD_Q4LITE}, nemochonk ${STRATA_BUILD_NEMOCHONK}) ==="

# --- source (init-based fetch so a cached /src/Strata dir doesn't break clone) ---
mkdir -p "$SRC"
cd "$SRC"
if [ ! -d .git ]; then
    git init
    git remote add origin "${STRATA_REPO}"
fi
retry_git git fetch --depth=1 origin "${STRATA_REF}"
retry_git git checkout -f FETCH_HEAD
# The image needs the sources, not their history: a shallow .git is still a few
# hundred MB in the layer, and the staging copy below leaves it out.
rm -rf "$SRC/.git"

# --- the server's venv + the build tools (cmake/ninja come from
#     requirements-build.txt: a pip build needs no system cmake) ---
python3 -m venv "$VENV"
"$VENV/bin/pip" install --no-cache-dir --upgrade pip
"$VENV/bin/pip" install --no-cache-dir \
    -r "${SRC}/terminal/requirements.txt" \
    -r "${SRC}/terminal/requirements-build.txt"

# cmake is called by absolute path below, but it looks for its generator (`-G
# Ninja`) on PATH - and pip's ninja lands in $VENV/bin, not in /usr/bin. Without
# this, configure dies at once with "unable to find a build program
# corresponding to Ninja" and then a misleading "CMAKE_CXX_COMPILER not set".
# Strata's own tools/docker/Dockerfile.src carries the same line (PATH=/venv/bin).
export PATH="$VENV/bin:$PATH"
NINJA_BIN="$(command -v ninja || true)"
[ -n "$NINJA_BIN" ] || { echo "ERROR: ninja missing from the venv - requirements-build.txt changed?"; exit 1; }
echo "--- ninja: ${NINJA_BIN} ($("$NINJA_BIN" --version 2>/dev/null || echo '?'))"

# --- the GPU architectures: the engine, the picture reader and the packages are
#     all built for the same cards.
#     "86-real;86-virtual": machine code for sm_86 plus PTX for later cards.
#     Computed here, not inside the engine block: a build that skips the engine
#     (STRATA_BUILD_ENGINE=0, q4_lite only) still builds the reader and the
#     packages, and they need the same list. ---
cd "$SRC"
real=""
for a in $(echo "${STRATA_ARCH}" | tr ';,' '  '); do real="${real};${a}-real"; done
real="${real#;}"
last=$(echo "${STRATA_ARCH}" | tr ';,' '  ' | awk '{print $NF}')
sm60=OFF
for a in $(echo "${STRATA_ARCH}" | tr ';,' '  '); do
    if [ "$a" -lt 75 ]; then sm60=ON; fi
done

if [ "$STRATA_BUILD_ENGINE" = "1" ]; then
# --- engine: the same configure line as Strata's tools/docker/Dockerfile.src.
#     STRATA_PORTABLE=ON keeps the AVX2 floor: the runner CPU has AVX-512, the
#     Unraid box's Intel ES sample only AVX2 - a native build dies with SIGILL. ---
cd "$SRC"

#     -DGGML_CCACHE=OFF: builder-base puts /usr/lib/ccache first on PATH, and
#     the vendored ggml defaults GGML_CCACHE=ON, which wraps every compile in a
#     global RULE_LAUNCH_COMPILE - nvcc's fatbinary step then fails ("Could not
#     open input file 'device.ptx'"). setup.py turns it off for its own builds;
#     this one has to say it too.
#
#     RUNPATH: newer engines link cublas/cudart, and package_engine.py's elf_check
#     refuses a package whose binary points into the build machine's CUDA dir (the
#     2026-12-04 scheduled build died exactly there: "refusing to package ...
#     strata: /usr/local/cuda-13.3/targets/x86_64-linux/lib"). A shape package is
#     built with these same three flags (tools/packaging/build_cuda_linux.sh):
#     $ORIGIN, so the libs collect_libs.py copies beside the program are found.
"$VENV/bin/cmake" -G Ninja -S engine -B build -DCMAKE_BUILD_TYPE=Release \
    "-DCMAKE_MAKE_PROGRAM=${NINJA_BIN}" \
    -DSTRATA_ENABLE_CUDA=ON -DSTRATA_BUILD_TESTS=OFF \
    -DSTRATA_EXPERIMENTAL_SM60=$sm60 \
    -DSTRATA_NATIVE_EXPERTS=ON -DSTRATA_PORTABLE=ON -DSTRATA_Q6K_EXPERTS=ON \
    -DGGML_CCACHE=OFF \
    -DCMAKE_BUILD_WITH_INSTALL_RPATH=ON -DCMAKE_SKIP_BUILD_RPATH=OFF \
    '-DCMAKE_INSTALL_RPATH=$ORIGIN' \
    "-DCMAKE_CUDA_ARCHITECTURES=${real};${last}-virtual"
# The build tree, not the configure line, decides whether strata_kq exists.
. tools/packaging/engine_targets.sh
targets=$(engine_targets "$VENV/bin/cmake" build)
read -r -a build_targets <<< "$targets"
"$VENV/bin/cmake" --build build --target "${build_targets[@]}" -j "$(nproc)"
else
    echo "--- engine: skipped (STRATA_BUILD_ENGINE=0), q4_lite only"
fi

# --- Qwen4-35B-A3B on the TP engine: the q4_lite geometry, compiled here.
#     Same configure line as the main engine plus -DSTRATA_GEOMETRY=q4_lite, and
#     its own build tree: a build tree carries exactly one geometry, so the
#     flash_next engine and the q4_lite one cannot share one. The program keeps
#     the name `strata` inside its own tree; the staged copy is renamed
#     qwen4-tp so it cannot be mistaken for the flash_next engine staged as
#     `strata`. The TP switch itself (STRATA_EP2=1) is set in the run config at
#     start, not here. ---
if [ "$STRATA_BUILD_Q4LITE_TP" = "1" ]; then
    cd "$SRC"
    "$VENV/bin/cmake" -G Ninja -S engine -B build-q4lite -DCMAKE_BUILD_TYPE=Release \
        "-DCMAKE_MAKE_PROGRAM=${NINJA_BIN}" \
        -DSTRATA_ENABLE_CUDA=ON -DSTRATA_BUILD_TESTS=OFF \
        -DSTRATA_EXPERIMENTAL_SM60=$sm60 \
        -DSTRATA_NATIVE_EXPERTS=ON -DSTRATA_PORTABLE=ON -DSTRATA_Q6K_EXPERTS=ON \
        -DGGML_CCACHE=OFF \
        -DSTRATA_GEOMETRY=q4_lite \
        -DCMAKE_BUILD_WITH_INSTALL_RPATH=ON -DCMAKE_SKIP_BUILD_RPATH=OFF \
        '-DCMAKE_INSTALL_RPATH=$ORIGIN' \
        "-DCMAKE_CUDA_ARCHITECTURES=${real};${last}-virtual"
    "$VENV/bin/cmake" --build build-q4lite --target strata -j "$(nproc)"
    echo "--- q4_lite TP engine: built build-q4lite/strata"
else
    echo "--- q4_lite TP engine: skipped (STRATA_BUILD_Q4LITE_TP=0)"
fi

if [ "$STRATA_VISION" = "1" ]; then
    # The picture reader (Strata's own Qwen vision tower), built twice:
    #  - build-vision: the CPU-only program. It needs no GPU runtime, so it
    #    starts on any machine (and on a card with no room left).
    #  - build-vision-cuda: the same program with the CUDA kernels (cuBLAS).
    #    Strata's own release packages build it this way
    #    (tools/packaging/build_cuda_linux.sh: -DSTRATA_VISION_CUDA=ON), and the
    #    reader keeps the CPU path: without --gpu it sets
    #    CUDA_VISIBLE_DEVICES=-1 and reads on the processor.
    # The reader's architectures must cover the engine's, or it dies with
    # "device kernel image is invalid" on a card the engine runs on (#3669).
    "$VENV/bin/cmake" -G Ninja -S terminal/tools/vision -B build-vision \
        "-DCMAKE_MAKE_PROGRAM=${NINJA_BIN}" \
        -DCMAKE_BUILD_TYPE=Release -DSTRATA_VISION_CUDA=OFF -DSTRATA_PORTABLE=ON \
        -DGGML_CCACHE=OFF
    "$VENV/bin/cmake" --build build-vision --target strata-vision -j "$(nproc)"
    if [ "$STRATA_VISION_CUDA" = "1" ]; then
        "$VENV/bin/cmake" -G Ninja -S terminal/tools/vision -B build-vision-cuda \
            "-DCMAKE_MAKE_PROGRAM=${NINJA_BIN}" \
            -DCMAKE_BUILD_TYPE=Release -DSTRATA_VISION_CUDA=ON -DSTRATA_PORTABLE=ON \
            -DGGML_CCACHE=OFF \
            -DCMAKE_BUILD_WITH_INSTALL_RPATH=ON -DCMAKE_SKIP_BUILD_RPATH=OFF \
            '-DCMAKE_INSTALL_RPATH=$ORIGIN' \
            "-DCMAKE_CUDA_ARCHITECTURES=${real};${last}-virtual"
        "$VENV/bin/cmake" --build build-vision-cuda --target strata-vision -j "$(nproc)"
    fi
fi

if [ "$STRATA_BUILD_ENGINE" = "1" ] && [ "$STRATA_SPLIT" = "1" ]; then
    "$VENV/bin/cmake" -G Ninja -S engine -B build-split \
        "-DCMAKE_MAKE_PROGRAM=${NINJA_BIN}" \
        -DCMAKE_BUILD_TYPE=Release -DSTRATA_ENABLE_CUDA=ON \
        -DSTRATA_BUILD_TESTS=OFF -DSTRATA_BUILD_SPLIT=ON -DSTRATA_PORTABLE=ON \
        -DGGML_CCACHE=OFF \
        -DCMAKE_BUILD_WITH_INSTALL_RPATH=ON -DCMAKE_SKIP_BUILD_RPATH=OFF \
        '-DCMAKE_INSTALL_RPATH=$ORIGIN' \
        "-DCMAKE_CUDA_ARCHITECTURES=${real};${last}-virtual"
    "$VENV/bin/cmake" --build build-split --target strata-split -j "$(nproc)"
fi

# --- stage the engine beside the Terminal, in the folder engine_dir() names
#     (ROOT/engine = terminal/engine), and write the BUILD.json the runtime
#     checks: source "local" + the source hash == no recompile at first start.
#     The constants and both hashes are reproduced from setup.py itself (read
#     with ast, not imported: its top level installs TLS and pulls in
#     strata_control, which has no place in a build stage) - a hand-written
#     value that drifts would make the first container start try to recompile. ---
cd "$SRC/terminal"
"$VENV/bin/python" - <<'PYEOF'
import ast, hashlib, json, os, pathlib, re, shutil

src = pathlib.Path("/src/Strata")
terminal = src / "terminal"
engine = src / "engine"
archs = [int(a.split("-")[0]) for a in os.environ["STRATA_ARCH"].split(";") if a.split("-")[0].isdigit()]

tree = ast.parse((terminal / "setup.py").read_text(encoding="utf-8"))
consts = {}
for node in tree.body:
    if isinstance(node, ast.Assign) and len(node.targets) == 1 and isinstance(node.targets[0], ast.Name):
        if node.targets[0].id in ("LLAMA_CPP_COMMIT", "ENGINE_SOURCES", "VISION_SOURCES"):
            consts[node.targets[0].id] = ast.literal_eval(node.value)
for need in ("LLAMA_CPP_COMMIT", "ENGINE_SOURCES", "VISION_SOURCES"):
    if need not in consts:
        raise SystemExit(f"setup.py no longer defines {need}: update install-strata.sh")

def source_hash(parts):
    """setup.py's source_hash(): the files an engine is built from, in order."""
    h = hashlib.sha256(consts["LLAMA_CPP_COMMIT"].encode())
    for part in parts:
        top = terminal if part.startswith("tools/") else engine
        base = top / part
        files = [base] if base.is_file() else sorted(x for x in base.rglob("*") if x.is_file())
        for f in files:
            h.update(f.relative_to(top).as_posix().encode() + b"\0" + f.read_bytes().replace(b"\r\n", b"\n"))
    return h.hexdigest()[:16]

def source_version():
    """setup.py's source_version(): the project version engine/CMakeLists.txt builds."""
    try:
        m = re.search(r"project\(strata VERSION ([\d.]+)", (engine / "CMakeLists.txt").read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError):
        return "0"
    return m.group(1) if m else "0"

eng = terminal / "engine"
eng.mkdir(parents=True, exist_ok=True)
if os.environ.get("STRATA_BUILD_ENGINE", "1") == "1":
    shutil.copy2(src / "build" / "strata", eng / "strata")
    kq = src / "build" / "libstrata_kq.so"
    if kq.exists():
        shutil.copy2(kq, eng / "libstrata_kq.so")

vision = "none"
if os.environ.get("STRATA_VISION") == "1":
    # The reader that ships as `strata-vision` is the CUDA build (upstream's name
    # and semantics: with --gpu it reads pictures on the card, without it on the
    # CPU). The CPU-only build stays beside it as `strata-vision-cpu`: it needs
    # no GPU runtime at all, so it starts where the CUDA one cannot.
    cpu_reader = src / "build-vision" / "bin" / "strata-vision"
    gpu_reader = src / "build-vision-cuda" / "bin" / "strata-vision"
    if gpu_reader.exists():
        shutil.copy2(gpu_reader, eng / "strata-vision")
        shutil.copy2(cpu_reader, eng / "strata-vision-cpu")
        vision = "gpu"
    else:
        shutil.copy2(cpu_reader, eng / "strata-vision")
        vision = "cpu"

split_note = ""
if os.environ.get("STRATA_SPLIT") == "1":
    split_bin = src / "build-split" / "src" / "split" / "strata-split"
    if split_bin.exists():
        shutil.copy2(split_bin, eng / "strata-split")
    else:
        split_note = " (strata-split binary not found, skipped)"

version = source_version()
if version == "0":
    raise SystemExit("engine/CMakeLists.txt carries no project(strata VERSION x.y.z): cannot stamp BUILD.json")

meta = {
    "source": "local",
    "version": version,
    "archs": archs,
    "vision": vision,
    "vision_archs": archs if vision != "none" else None,
    "src": source_hash(consts["ENGINE_SOURCES"]),
    "vision_src": source_hash(consts["VISION_SOURCES"]) if vision != "none" else None,
}
(eng / "BUILD.json").write_text(json.dumps(meta, indent=1))
print(f"engine staged: {eng / 'strata'} (version {version}, archs {archs}, vision {vision}){split_note}")
PYEOF

# --- stage the main engine as a signed-feed-compatible component package. The
#     runtime resolves component:strata-engine through STRATA_COMPONENTS_DIR. ---
cd "$SRC"
version=$("$VENV/bin/python" -c 'import json; print(json.load(open("terminal/engine/BUILD.json"))["version"])')
cudafull=$(nvcc --version | sed -n 's/.*release \([0-9][0-9]*\.[0-9][0-9]*\).*/\1/p' | head -1)
cudamajor=${cudafull%%.*}
if [ "$cudamajor" = "13" ]; then
    mindriver=580.65
else
    mindriver=575.51
fi
arch_args=()
for a in $(echo "${STRATA_ARCH}" | tr ';,' '  '); do arch_args+=(--arch "sm_${a}"); done
arch_args+=(--arch "compute_${last}")
build_id="infer-images-${STRATA_REF}-cuda${cudafull}"
components=/install/strata/components
stage_root=/tmp/strata-component-stage
rm -rf "$components" "$stage_root"
mkdir -p "$components/engine" "$stage_root"

package_component() {
    # name = the program name inside the package; entrypoint = the name
    # package_engine.py records as the package's exe. They are the same for the
    # main engine (strata) and different for the TP engine (qwen4-tp), so the
    # manifest points at the program the run config should launch.
    local name="$1" shape="$2" binary="$3" stage="$4" entrypoint="${5:-strata}"
    local out="$6"
    mkdir -p "$stage"
    cp "$binary" "$stage/$name"
    cp "$SRC/terminal/engine/BUILD.json" "$stage/BUILD.json"
    cp "$SRC/LICENSE" "$stage/LICENSE"
    if [ "$name" = "strata" ]; then
        if [ -f "$SRC/terminal/engine/libstrata_kq.so" ]; then
            cp "$SRC/terminal/engine/libstrata_kq.so" "$stage/"
        fi
        if [ -f "$SRC/terminal/engine/strata-vision" ]; then
            cp "$SRC/terminal/engine/strata-vision" "$stage/"
        fi
    fi
    "$VENV/bin/python" "$SRC/tools/packaging/collect_libs.py" \
        --binary "$stage/$name" --search /usr/local/cuda/lib64 --out "$stage" \
        --also 'libcublasLt.so*'
    # The reader is a CUDA program too: the libs it needs (cublas, cublasLt,
    # cudart) have to be in the package beside it, or it starts nowhere.
    if [ -x "$stage/strata-vision" ]; then
        "$VENV/bin/python" "$SRC/tools/packaging/collect_libs.py" \
            --binary "$stage/strata-vision" --search /usr/local/cuda/lib64 --out "$stage" \
            --also 'libcublasLt.so*'
    fi
    local package_args=(
        --src "$stage" --backend cuda --version "$version"
        --platform linux-x86_64 --variant "cuda${cudamajor}"
        --min-driver "nvidia=${mindriver}" --build-id "$build_id"
        --include SYSTEM-LIBS.txt --include 'licenses/*'
        --entrypoint "$entrypoint"
        "${arch_args[@]}"
    )
    if [ -n "$shape" ]; then
        package_args+=(--shape "$shape")
    fi
    "$VENV/bin/python" "$SRC/tools/packaging/package_engine.py" "${package_args[@]}" --out "$out"
}

if [ "$STRATA_BUILD_ENGINE" = "1" ]; then
    package_component strata "" "$SRC/build/strata" "$stage_root/main" strata "$components/engine"
else
    echo "--- components: strata-engine not packaged (STRATA_BUILD_ENGINE=0)"
    rmdir "$components/engine" 2>/dev/null || true
fi

# --- the Qwen4 TP engine, staged as a q4_lite component: the same
#     package_component path the release packages go through, so the runtime
#     resolves "component:strata-q4-lite" to it exactly as it did to the signed
#     package (same manifest, same engine-component.json, same shape). Only the
#     program name differs - qwen4-tp instead of strata - so a run config that
#     names the component keeps working and the flash_next engine stays
#     `strata`. ---
if [ "$STRATA_BUILD_Q4LITE_TP" = "1" ]; then
    mkdir -p "$components/shapes/q4_lite/engine"
    package_component qwen4-tp "q4_lite" "$SRC/build-q4lite/strata" "$stage_root/q4lite" qwen4-tp "$components/shapes/q4_lite/engine"
    echo "qwen4-tp staged: $(ls -1 "$components"/shapes/q4_lite/engine/)"
fi

# --- Qwen4-35B-A3B: the q4_lite geometry is a second program beside the engine
#     (`strata` built for q4_lite + `strata-q4-lite`, engine/src/q4lite - its own
#     CMake project the main one never builds). Strata ships that pair as a signed
#     package in every release, so fetch it from the tag the engine came from:
#     no second geometry compile, no pin, and the package carries the machine
#     code of this CUDA major. OFF by default now (the v0.2.35 feed carries no
#     CUDA q4_lite package): the shape is COMPILED here instead, as qwen4-tp.
#     carry it). The flavor follows the base image's CUDA major (cudamajor).
#     Where the runtime looks: components/shapes/<shape>/engine/<folder>/ - beside
#     components/engine/, never inside it (shape_engine.py refuses a copy there).
#     The run config's "exe": "component:strata-q4-lite" resolves to the package's
#     `strata` (the qwen4exp engine at this geometry: it runs the converted GGUF);
#     "component:strata-q4-lite/strata-q4-lite" is the .strata host.
# The engine packages of the model shapes are release assets: they are fetched
# by tag, and a commit hash has none. The tag the engine came from is resolved
# once here and used by every shape that needs a package.
pkg_tag="$STRATA_RELEASE_TAG"
if [ -z "$pkg_tag" ]; then
    case "$STRATA_REF" in
        v[0-9]*) pkg_tag="$STRATA_REF" ;;
    esac
fi

if [ "$STRATA_BUILD_Q4LITE" = "1" ]; then
    q4_tag="$pkg_tag"
    [ -n "$q4_tag" ] || {
        echo "ERROR: STRATA_BUILD_Q4LITE=1 needs the release tag the engine came from." >&2
        echo "       ref '${STRATA_REF}', release tag '${STRATA_RELEASE_TAG}' - a commit has no" >&2
        echo "       release assets. Run build-image.sh (it resolves the tag and passes it), or" >&2
        echo "       set INCLUDE_Q4LITE=0 to build without Qwen4-35B-A3B." >&2
        exit 1
    }
    q4_flavor="cuda${cudamajor}"
    q4_out=/tmp/strata-fetch
    rm -rf "$q4_out"
    "$VENV/bin/python" "$SRC/tools/docker/fetch-engines.py" \
        --release-tag "$q4_tag" --flavors "$q4_flavor" --out "$q4_out"
    q4_shape="$q4_out/shapes/q4_lite"
    [ -d "$q4_shape" ] || {
        echo "ERROR: the ${q4_tag} feed carries no q4_lite package for ${q4_flavor}" >&2
        echo "       (set INCLUDE_Q4LITE=0 to build without Qwen4-35B-A3B)" >&2
        exit 1
    }
    mkdir -p "$components/shapes/q4_lite/engine"
    cp -a "$q4_shape"/. "$components/shapes/q4_lite/engine/"
    rm -rf "$q4_out"
    echo "q4_lite staged: $(ls -1 "$components"/shapes/q4_lite/engine/)"
fi

# --- NemoChonk-Nano-95B-A7B (Mistral 5 Nano): the nemochonk geometry is a
#     program of its own (strata-nemochonk), shipped as a signed package in
#     the release, and it goes to the same place as the other shapes:
#     components/shapes/nemochonk/engine/<package>/ - the run config's
#     "exe": "component:strata-nemochonk" resolves there. Upstream's
#     fetch-engines.py walks a fixed list of shapes (hy4, inkling2, ling32,
#     q4_lite) and does not know nemochonk, so the image fetches it with its
#     own fetch-nemochonk.py: the same signed feed, the same size/SHA-256 and
#     signature checks, the same unpacking. The weights are NOT in the image:
#     they are downloaded at runtime from the model's own repository.
if [ "$STRATA_BUILD_NEMOCHONK" = "1" ]; then
    nemo_tag="$pkg_tag"
    [ -n "$nemo_tag" ] || {
        echo "ERROR: STRATA_BUILD_NEMOCHONK=1 needs the release tag the engine came from." >&2
        echo "       ref '${STRATA_REF}', release tag '${STRATA_RELEASE_TAG}' - a commit has no" >&2
        echo "       release assets. Run build-image.sh (it resolves the tag and passes it), or" >&2
        echo "       set INCLUDE_NEMOCHONK=0 to build without NemoChonk-Nano-95B-A7B." >&2
        exit 1
    }
    nemo_flavor="cuda${cudamajor}"
    nemo_out=/tmp/strata-fetch-nemochonk
    rm -rf "$nemo_out"
    "$VENV/bin/python" "$SCRIPT_DIR/fetch-nemochonk.py" \
        --strata-root "$SRC" --release-tag "$nemo_tag" --flavor "$nemo_flavor" --out "$nemo_out"
    nemo_shape="$nemo_out/shapes/nemochonk"
    [ -d "$nemo_shape" ] || {
        echo "ERROR: the ${nemo_tag} feed carries no nemochonk package for ${nemo_flavor}" >&2
        echo "       (set INCLUDE_NEMOCHONK=0 to build without NemoChonk-Nano-95B-A7B)" >&2
        exit 1
    }
    mkdir -p "$components/shapes/nemochonk/engine"
    cp -a "$nemo_shape"/. "$components/shapes/nemochonk/engine/"
    rm -rf "$nemo_out"
    echo "nemochonk staged: $(ls -1 "$components"/shapes/nemochonk/engine/)"
fi

package_dirs=("$components"/engine/*/)
if [ "$STRATA_BUILD_Q4LITE" = "1" ] || [ "$STRATA_BUILD_Q4LITE_TP" = "1" ]; then
    package_dirs+=("$components"/shapes/q4_lite/engine/*/)
fi
if [ "$STRATA_BUILD_NEMOCHONK" = "1" ]; then
    package_dirs+=("$components"/shapes/nemochonk/engine/*/)
fi
for package_dir in "${package_dirs[@]}"; do
    [ -d "$package_dir" ] || continue
    "$VENV/bin/python" "$SRC/tools/packaging/package_engine.py" --verify "$package_dir"
    "$VENV/bin/python" "$SRC/tools/packaging/binary_deps.py" "$package_dir"
done
rm -rf "$stage_root"

# --- stage the install tree (build dirs are build-time only) ---
cd "$SRC"
rm -rf build build-q4lite build-vision build-vision-cuda build-split
mkdir -p /install/strata
cp -a "$SRC"/. /install/strata/

# --- EP2 and the layer split: the serve layer turns a multi-GPU config into a
#     layer split by itself, and the engine refuses --layer-split beside
#     STRATA_EP2=1 ("STRATA_EP2=1 cannot be combined with --layer-split"). Teach
#     the serve layer to leave the split alone while EP2 is on, so the TP engine
#     starts without anyone hand-editing the file inside the running container.
#     The patch is idempotent: a tree that already knows about STRATA_EP2 is
#     left alone. ---
ENGINES_PY=/install/strata/terminal/serve/server_parts/engines.py
if [ "$STRATA_BUILD_Q4LITE_TP" = "1" ]; then
    if [ -f "$ENGINES_PY" ]; then
        "$VENV/bin/python" "$SCRIPT_DIR/patch-ep2-layer-split.py" "$ENGINES_PY" || {
            echo "ERROR: the EP2 layer-split guard could not be applied" >&2
            exit 1
        }
    else
        echo "ERROR: the EP2 layer-split guard needs $ENGINES_PY" >&2
        exit 1
    fi
else
    echo "EP2 layer-split guard: no TP engine in this image, skipped"
fi

# The venv was created at /src/Strata during the build, so its console scripts
# (cmake, ninja, ...) carry that path in their shebang and fail with "not found"
# once the tree lives at /opt/strata. Rewrite them (text scripts only - the loop
# skips the ELF binaries and the python symlinks).
for f in /install/strata/terminal/.venv/bin/*; do
    if head -1 "$f" 2>/dev/null | grep -q "^#!/src/Strata/terminal/.venv/bin/python"; then
        sed -i "1s|.*|#!/opt/strata/terminal/.venv/bin/python3|" "$f"
    fi
done
echo "=== Strata build complete ==="
ls -la /install/strata/terminal/engine/
