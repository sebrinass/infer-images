# Unified Docker Container

These scripts create a custom llama-swap container. Every component can be
left out of the build to shrink the image. The default set is llama.cpp +
llama-swap + Strata (runtime, main engine, q4_lite) + stable-diffusion.cpp +
audio.cpp; vLLM, vLLM-Omni and SGLang are kept as
placeholders (the code is ready, the components are not built).

- llama-server for LLMs, rerank and embedding model support (CUDA + Vulkan dual backend, runs on NVIDIA/AMD/Intel GPUs) — `--no-llama`
- audiocpp_server for TTS and ASR (opt-in) — `--audiocpp` / `--no-audiocpp`
- vLLM for OpenAI-compatible high-throughput serving — **placeholder**
  (`INCLUDE_VLLM=0` since 2026-12-18; the install code is ready in its own
  CUDA 13.0 stage, which does not serve the V100 and is therefore left
  alone). Nothing in the live config needs it: hs-decide brings its own CUDA
  torch now
- SGLang (isolated venv, **placeholder** for the same reason) — `--sglang` / `--no-sglang` (~9.5 GB)
- Strata is three separable pieces (2026-12-09):
  - the terminal runtime (`INCLUDE_STRATA_RUNTIME`, ~1 GB with the Python
    server environment) — every shape needs it;
  - the main engine, i.e. the Qwen3.8-Flash-Next shape (`STRATA_BUILD_ENGINE`,
    `--strata-engine` / `--no-strata-engine`) — compiled from the latest Strata
    release tag, ~20 min of CUDA (sm_70 + sm_86 since 2026-12-19). Default-on
    for push and scheduled builds;
  - Qwen4-35B-A3B (`INCLUDE_Q4LITE`, `--q4lite` / `--no-q4lite`) — the signed
    q4_lite package from that same release, no compile.
  `--no-strata` remains the master switch and turns all three off.
- Strata's picture reader (`STRATA_BUILD_VISION`, `STRATA_BUILD_VISION_CUDA`):
  two programs in `/opt/strata/terminal/engine/`. `strata-vision` is the CUDA
  build (as in Strata's own release packages): `--gpu` reads pictures on the
  card, without it on the CPU. `strata-vision-cpu` is the CPU-only build, which
  needs no GPU runtime at all. The run config's "vision" section names the
  program and the mode ("gpu": true/false), so the two can be switched at
  runtime. The GPU reader keeps about 1.3 GB of VRAM while it reads, and the
  server then holds that much back from the experts.
- the llama-swap binary itself (the image entrypoint) — `--no-llama-swap`
- stable-diffusion.cpp (default-on for push/scheduled builds; `--sd` / `--no-sd` for a manual run)
- Hindsight's hs-decide-1-flash decision model (`--hsdecide`). It no longer
  needs vLLM: when `INCLUDE_VLLM=0` the package is installed with its own CUDA
  torch (`--extra-index-url .../whl/cu126`) and the build asserts
  `torch.cuda.is_available()`. A 0.8B single-forward classifier, not a generator, so it needs
  neither vLLM nor llama.cpp: the image vendors the `serving/` package (which
  adds `POST /v1/systemone`) and installs it, `--no-deps`, into `/opt/vllm-venv`
  so it runs on that venv's CUDA torch. Adds ~50 KB. The 1.5 GB weights are a
  host mount, not image content. On an A2 a decision with its candidates
  attached takes ~0.39 s, against ~31 s on the CPU cores; the file also ships a
  `hs-decide-serve` launcher. Requires `INCLUDE_VLLM=1`.
- ~~the rootless variant~~ — removed 2026-12-09: the re-chown of ~20 GB of venv
  files cost a full extra layer and nothing here runs as non-root

vLLM-Omni is the only remaining add-on (also a placeholder, off by default):
`--vllm-omni`. Its version is auto-aligned to the vLLM major.minor line
(vLLM 0.31.x -> vLLM-Omni 0.31.x, pre-releases included), because the two
packages release on independent schedules and a stable omni that lags vLLM
breaks with import errors. Override with `VLLM_OMNI_REF`.

Example: `./build-image.sh --cuda --no-sglang --no-vllm` builds a ~3 GB image
with just llama.cpp + Strata. Full image: ~11 GB compressed.

Switches are also available as `INCLUDE_*` env vars (`INCLUDE_SGLANG=1
./build-image.sh --cuda`) and, for manually-triggered CI runs, as
workflow_dispatch checkboxes. Push/scheduled builds include the default set
(llama.cpp, llama-swap, Strata runtime + main engine + q4_lite, SD, audio.cpp,
hs-decide) and leave the placeholders out (vLLM, vLLM-Omni,
SGLang).

At build time the baked-in config has the entries of disabled components
commented out automatically (matched by what the entry's cmd invokes, not by
its name), so the image config never references a binary that was left out.
A bind-mounted config is NOT touched — keep it in sync manually.

## Volta (Tesla V100) support

**Rewritten 2026-12-19, after the CUDA 13 engine turned out to be unable to
run Qwen4-35B-A3B on a V100 at all.**

- The base image is **`nvidia/cuda:12.9.1`** (devel + runtime), pinned.
  CUDA 12.9 is the LAST CUDA release that can still target sm_70 - CUDA 13
  dropped Volta, Pascal and Maxwell - so it is the CUDA major that gives the
  V100 real machine code with no translation layer. It runs fine on the
  R580 driver, whose ceiling is 13.0.
- Everything compiled here is built for **sm_70 + sm_86**
  (`CMAKE_CUDA_ARCHITECTURES="70;86"`, turned into `70-real;86-real` plus
  `86-virtual` by the install scripts): sm_70 is the Tesla V100, sm_86 is
  the Tesla A2 pair. Nothing else is compiled - no sm_75, no sm_89.
- **No volta-forever any more.** The VF compatibility layer was in the image
  from 2026-12-18 to 2026-12-19, to translate CUDA 13 machine code back to
  sm_70. It cannot work for the Strata engine: in the CUDA 13 build the int8
  expert kernels carry a trap body for EVERY architecture (CUDA 13 cannot
  compile sm_70, so there is no code to translate) and the PTX path fails as
  well (CUDA 13's ptxas no longer accepts sm_70). It left the tree together
  with the CUDA 13 base image.
- The Strata q4_lite engine follows the base image's CUDA major, so the
  build now fetches the **cuda12 flavor** of the signed upstream package
  (same engine version, 0.1.83); that flavor is the one carrying sm_70 code.
- **vLLM / SGLang keep their own CUDA 13.0 stage** (unchanged): they do not
  serve the V100 - vLLM requires compute capability 7.5+ and SGLang's
  supported list has no Volta - so they are A2-only and were left alone.
  Switching one of them on inside the CUDA 12 runtime image is an open item
  (its CUDA 13 torch wants a matching ptxas for Triton's JIT).
