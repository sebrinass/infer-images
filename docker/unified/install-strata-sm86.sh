#!/bin/bash
# Install the Ampere-tuned Strata fork (alesha-pro/Strata) as an INDEPENDENT
# engine module. It never shares a path with upstream Strata, so either can be
# dropped without touching the other:
#
#   /opt/strata        upstream Strata (Niko1221) - its q4_lite engine comes
#                      from the signed release package (no compile)
#   /opt/strata-sm86   the alesha-pro fork - built here from source for sm_86
#
# Why a fork and not a newer upstream: the fork's CUDA kernels are hand-tuned
# for sm_86 (the RTX 3090 / Tesla A2 class this box runs), it carries native
# GSQ-RCO (IQ2/IQ3) expert kernels that upstream does not have at all, and its
# q4_lite geometry build enables the q4_opt decode/prefill speed-ups. It
# publishes no releases, so the branch head is the version and a build always
# takes the newest commit.
#
# What lands here:
#   terminal/engine/strata          the q4_lite-geometry engine - the program a
#                                   run config's "exe" names
#   terminal/engine/strata-vision   the picture reader (CUDA) + the CPU one
#   terminal/serve, terminal/tools  the fork's own server + model-prep tools
#   terminal/data                   draft vocabularies and profiles
#   terminal/.venv                  the fork's own Python environment
#   engine/                         the sources (a rebuild inside the container
#                                   needs them; BUILD.json says source=local)
#
# Usage: ./install-strata-sm86.sh <ref>     (default: main - the fork has no
#             release tags, so the branch head is what a build follows)
# Env:   CMAKE_CUDA_ARCHITECTURES (from the image, default 86 = sm_86/A2)
#        STRATA_SM86_BUILD_VISION=0 skips the picture reader (text only)
#        STRATA_SM86_WINDOW_MAX_T (default 64: the fork's wide lookup windows,
#             the ones its code-edit benchmarks use; 16 is the q4_lite default)
set -e

SM86_REF="${1:-main}"
SM86_REPO="https://github.com/alesha-pro/Strata.git"
SM86_ARCH="${CMAKE_CUDA_ARCHITECTURES:-86}"
SM86_VISION="${STRATA_SM86_BUILD_VISION:-1}"
SM86_WINDOW="${STRATA_SM86_WINDOW_MAX_T:-64}"
SM86_SRC=/src/StrataSM86
SM86_OUT=/opt/strata-sm86
# The BUILD environment lives in the source tree and dies with it; the RUNTIME
# one is created at its final path after the tree is staged (so its console
# scripts already point at /opt/strata-sm86).
BUILD_VENV="${SM86_SRC}/terminal/.venv"
RUNTIME_VENV="${SM86_OUT}/terminal/.venv"

# exported: the staging heredoc below runs as a child process and reads these
export STRATA_SM86_SRC="${SM86_SRC}"
export STRATA_SM86_OUT="${SM86_OUT}"
export STRATA_SM86_VISION="${SM86_VISION}"

echo "=== Strata sm86 fork ${SM86_REF} (arch ${SM86_ARCH}, window ${SM86_WINDOW}, vision ${SM86_VISION}) ==="

# --- source (init-based fetch so a cached /src dir doesn't break the clone) ---
mkdir -p "$SM86_SRC"
cd "$SM86_SRC"
if [ ! -d .git ]; then
    git init
    git remote add origin "${SM86_REPO}"
fi
git fetch --depth=1 origin "${SM86_REF}"
git checkout -f FETCH_HEAD
# The image needs the sources, not their history.
rm -rf "${SM86_SRC}/.git"

# --- the build environment: the server's requirements plus the build tools
#     (cmake/ninja come from requirements-build.txt: a pip build needs no
#     system cmake). It lives in the source tree - the runtime environment is
#     made at its final path after the tree is staged. ---
python3 -m venv "$BUILD_VENV"
"$BUILD_VENV/bin/pip" install --no-cache-dir --upgrade pip
"$BUILD_VENV/bin/pip" install --no-cache-dir \
    -r "${SM86_SRC}/terminal/requirements.txt" \
    -r "${SM86_SRC}/terminal/requirements-build.txt"

# cmake is called by absolute path below, but it looks for its generator
# (-G Ninja) on PATH - and pip's ninja lands in the venv's bin, not /usr/bin.
export PATH="$BUILD_VENV/bin:$PATH"
NINJA_BIN="$(command -v ninja || true)"
[ -n "$NINJA_BIN" ] || { echo "ERROR: ninja missing from the venv - requirements-build.txt changed?"; exit 1; }

# --- the GPU architectures: the engine and the picture reader are built for the
#     same cards. "86-real;86-virtual": machine code for sm_86 plus PTX for
#     later cards (same rule as install-strata.sh). ---
cd "$SM86_SRC"
real=""
for a in $(echo "${SM86_ARCH}" | tr ';,' '  '); do real="${real};${a}-real"; done
real="${real#;}"
last=$(echo "${SM86_ARCH}" | tr ';,' '  ' | awk '{print $NF}')

# --- the engine: the fork's own recipe (README, "Clone & build"), with the
#     q4_lite geometry - the same shape upstream's q4_lite package carries, so
#     the same converted GGUF pack runs on it.
#
#     -DGGML_CCACHE=OFF: builder-base puts /usr/lib/ccache first on PATH and
#     the vendored ggml defaults GGML_CCACHE=ON, which wraps every compile in
#     a global RULE_LAUNCH_COMPILE - nvcc's fatbinary step then fails
#     ("Could not open input file 'device.ptx'").
#
#     RUNPATH $ORIGIN: the engine links cublas/cudart; the runtime image ships
#     them in /usr/local/cuda/lib64 (on LD_LIBRARY_PATH), and $ORIGIN lets a
#     copy sit beside the program.
#
#     STRATA_PORTABLE=ON keeps the AVX2 floor: the runner CPU has AVX-512, the
#     Unraid box's Intel ES sample only AVX2 - a native build dies with
#     SIGILL. ---
"$BUILD_VENV/bin/cmake" -G Ninja -S engine -B build -DCMAKE_BUILD_TYPE=Release \
    "-DCMAKE_MAKE_PROGRAM=${NINJA_BIN}" \
    -DSTRATA_ENABLE_CUDA=ON -DSTRATA_BUILD_TESTS=OFF \
    -DSTRATA_GEOMETRY=q4_lite -DSTRATA_WINDOW_MAX_T="${SM86_WINDOW}" \
    -DSTRATA_NATIVE_EXPERTS=ON -DSTRATA_Q6K_EXPERTS=ON -DSTRATA_PORTABLE=ON \
    -DGGML_CCACHE=OFF \
    -DCMAKE_BUILD_WITH_INSTALL_RPATH=ON -DCMAKE_SKIP_BUILD_RPATH=OFF \
    '-DCMAKE_INSTALL_RPATH=$ORIGIN' \
    "-DCMAKE_CUDA_ARCHITECTURES=${real};${last}-virtual"
"$BUILD_VENV/bin/cmake" --build build --target strata -j "$(nproc)"

# --- the picture reader, twice: the CPU-only program and the CUDA one (the
#     reader keeps the CPU path: without --gpu it sets CUDA_VISIBLE_DEVICES=-1
#     and reads on the processor). The reader's architectures must cover the
#     engine's, or it dies with "device kernel image is invalid". ---
if [ "$SM86_VISION" = "1" ] && [ -d "${SM86_SRC}/terminal/tools/vision" ]; then
    "$BUILD_VENV/bin/cmake" -G Ninja -S terminal/tools/vision -B build-vision \
        "-DCMAKE_MAKE_PROGRAM=${NINJA_BIN}" \
        -DCMAKE_BUILD_TYPE=Release -DSTRATA_VISION_CUDA=OFF -DSTRATA_PORTABLE=ON \
        -DGGML_CCACHE=OFF
    "$BUILD_VENV/bin/cmake" --build build-vision --target strata-vision -j "$(nproc)"
    "$BUILD_VENV/bin/cmake" -G Ninja -S terminal/tools/vision -B build-vision-cuda \
        "-DCMAKE_MAKE_PROGRAM=${NINJA_BIN}" \
        -DCMAKE_BUILD_TYPE=Release -DSTRATA_VISION_CUDA=ON -DSTRATA_PORTABLE=ON \
        -DGGML_CCACHE=OFF \
        -DCMAKE_BUILD_WITH_INSTALL_RPATH=ON -DCMAKE_SKIP_BUILD_RPATH=OFF \
        '-DCMAKE_INSTALL_RPATH=$ORIGIN' \
        "-DCMAKE_CUDA_ARCHITECTURES=${real};${last}-virtual"
    "$BUILD_VENV/bin/cmake" --build build-vision-cuda --target strata-vision -j "$(nproc)"
elif [ "$SM86_VISION" = "1" ]; then
    echo "WARN: the fork ships no terminal/tools/vision - the reader stays off (text inference is unaffected)" >&2
fi

# --- stage the tree at the path the runtime uses. The build venv is build-time
#     only and never reaches the image; the runtime venv is made below, at its
#     final path, so its console scripts point at /opt/strata-sm86. ---
cd "$SM86_SRC"
rm -rf "${SM86_OUT}/engine" "${SM86_OUT}/terminal"
mkdir -p "${SM86_OUT}"
cp -a "${SM86_SRC}/engine" "${SM86_OUT}/engine"
cp -a "${SM86_SRC}/terminal" "${SM86_OUT}/terminal"
rm -rf "${SM86_OUT}/terminal/.venv"
find "${SM86_OUT}/terminal" -name '__pycache__' -type d -prune -exec rm -rf {} + 2>/dev/null || true

# --- the runtime environment: the fork's own requirements, plus the build
#     tools so a rebuild inside the container can still work (BUILD.json says
#     source=local and its hash matches, so no rebuild is expected). ---
python3 -m venv "$RUNTIME_VENV"
"$RUNTIME_VENV/bin/pip" install --no-cache-dir --upgrade pip
"$RUNTIME_VENV/bin/pip" install --no-cache-dir \
    -r "${SM86_OUT}/terminal/requirements.txt" \
    -r "${SM86_OUT}/terminal/requirements-build.txt"

# --- stage the built programs beside the terminal, and write the BUILD.json
#     the runtime checks (source "local" + the source hash == no recompile at
#     first start). The constants and both hashes are reproduced from the
#     fork's setup.py itself (read with ast, not imported: its top level
#     installs TLS and pulls in strata_control, which has no place in a build
#     stage) - a hand-written value that drifts would make the first start try
#     to recompile. ---
mkdir -p "${SM86_OUT}/terminal/engine"
cp -a "${SM86_SRC}/build/strata" "${SM86_OUT}/terminal/engine/strata"
if [ -f "${SM86_SRC}/build/libstrata_kq.so" ]; then
    cp -a "${SM86_SRC}/build/libstrata_kq.so" "${SM86_OUT}/terminal/engine/"
fi
vision="none"
if [ "$SM86_VISION" = "1" ] && [ -f "${SM86_SRC}/build-vision/bin/strata-vision" ]; then
    cpu_reader="${SM86_SRC}/build-vision/bin/strata-vision"
    gpu_reader="${SM86_SRC}/build-vision-cuda/bin/strata-vision"
    if [ -f "$gpu_reader" ]; then
        cp -a "$gpu_reader" "${SM86_OUT}/terminal/engine/strata-vision"
        cp -a "$cpu_reader" "${SM86_OUT}/terminal/engine/strata-vision-cpu"
        vision="gpu"
    else
        cp -a "$cpu_reader" "${SM86_OUT}/terminal/engine/strata-vision"
        vision="cpu"
    fi
fi

"$RUNTIME_VENV/bin/python" - <<'PYEOF'
import ast, hashlib, json, os, pathlib, re

src = pathlib.Path(os.environ["STRATA_SM86_SRC"])
terminal = src / "terminal"
engine = src / "engine"
# the BUILD.json belongs to the STAGED tree (the runtime reads it beside the
# program), not to the source tree it was built from
eng_dir = pathlib.Path(os.environ["STRATA_SM86_OUT"]) / "terminal" / "engine"
archs = [int(a.split("-")[0]) for a in os.environ.get("CMAKE_CUDA_ARCHITECTURES", "86").split(";")
         if a.split("-")[0].isdigit()]

tree = ast.parse((terminal / "setup.py").read_text(encoding="utf-8"))
consts = {}
for node in tree.body:
    if isinstance(node, ast.Assign) and len(node.targets) == 1 and isinstance(node.targets[0], ast.Name):
        if node.targets[0].id in ("LLAMA_CPP_COMMIT", "ENGINE_SOURCES", "VISION_SOURCES"):
            consts[node.targets[0].id] = ast.literal_eval(node.value)
for need in ("LLAMA_CPP_COMMIT", "ENGINE_SOURCES", "VISION_SOURCES"):
    if need not in consts:
        raise SystemExit(f"setup.py no longer defines {need}: update install-strata-sm86.sh")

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

version = source_version()
if version == "0":
    raise SystemExit("engine/CMakeLists.txt carries no project(strata VERSION x.y.z): cannot stamp BUILD.json")

vision = "none"
if (eng_dir / "strata-vision").exists():
    vision = "gpu" if (eng_dir / "strata-vision-cpu").exists() else "cpu"

meta = {
    "source": "local",
    "version": version,
    "archs": archs,
    "vision": vision,
    "vision_archs": archs if vision != "none" else None,
    "src": source_hash(consts["ENGINE_SOURCES"]),
    "vision_src": source_hash(consts["VISION_SOURCES"]) if vision != "none" else None,
}
(eng_dir / "BUILD.json").write_text(json.dumps(meta, indent=1))
print(f"sm86 engine staged: {eng_dir / 'strata'} (version {version}, archs {archs}, vision {vision})")
PYEOF

# --- the engine must name its shape: it refuses a GGUF of another geometry ---
geometry="$("${SM86_OUT}/terminal/engine/strata" --geometry 2>/dev/null | head -n 1)"
[ "$geometry" = "q4_lite" ] || {
    echo "ERROR: the engine says --geometry '$geometry', not 'q4_lite'" >&2
    exit 1
}
echo "sm86 engine: geometry $geometry, version $(python3 -c "import json;print(json.load(open('${SM86_OUT}/terminal/engine/BUILD.json'))['version'])")"

echo "=== Strata sm86 fork build complete ==="
ls -la "${SM86_OUT}/terminal/engine/"
