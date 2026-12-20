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
    `--strata-engine` / `--no-strata-engine`) — compiled from source, ~20 min of
    CUDA (sm_86 since 2026-12-21). Default-on for push and scheduled builds;
  - Qwen4-35B-A3B on the **TP engine** (`STRATA_BUILD_Q4LITE_TP`) — the same
    source tree compiled for the q4_lite geometry and staged as `qwen4-tp`,
    carrying the two-card tensor+expert parallel path (EP2). Another ~20 min of
    CUDA. Default-on;
  - Qwen4-35B-A3B from the signed release package (`INCLUDE_Q4LITE`,
    `--q4lite` / `--no-q4lite`) — OFF by default: the v0.2.35 feed carries no
    CUDA q4_lite package, and no released binary has the TP path anyway.
  `--no-strata` remains the master switch and turns all three off.

  The Strata source is a **fork** (`sebrinass/Strata`, branch `ep2-on-main`):
  upstream carries no EP2 at all — the community PR Niko1221/Strata#9420 was
  merged onto upstream v0.2.35 there. `STRATA_REF` in the workflow overrides it.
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

## CUDA 13.5 and the A2 pair (sm_86)

**Rewritten 2026-12-21: the image moved to CUDA 13.5, sm_86 only.**

- The base image is **`nvidia/cuda:13.5.0`** (devel + runtime), pinned. Every
  segment uses it now — builder, runtime, vLLM and SGLang — so the image ships
  exactly one CUDA.
- Everything compiled here is built for **sm_86 only**
  (`CMAKE_CUDA_ARCHITECTURES="86"`, turned into `86-real` plus `86-virtual` by
  the install scripts): sm_86 is the Tesla A2 pair. Nothing else is compiled -
  no sm_70, no sm_75, no sm_89.
- **The Tesla V100 (sm_70, Volta) is gone.** CUDA 13 dropped
  Volta/Pascal/Maxwell, so the whole image had been pinned to CUDA 12.9 — the
  last CUDA that can still target sm_70 — for the sake of that one card. With
  it gone, the image runs the current CUDA instead. The CUDA 12.9 NVIDIA
  compatibility layer that tried to translate CUDA 13 machine code back to
  sm_70 is gone with it: it could not work for the Strata engine anyway (the
  int8 expert kernels carry a trap body for every architecture under CUDA 13,
  and ptxas no longer accepts sm_70).
- **Driver:** CUDA 13.5 wants **R620 or newer** for its new features. Under the
  CUDA 13.x minor-version compatibility rule an R580 driver still runs older
  CUDA 13 applications, but pair this image with an R620-or-newer driver.
- **NCCL** is pinned to `2.32.7-1+cuda13.5`, the newest NCCL built for CUDA
  13.5.
- vLLM and SGLang keep their own CUDA 13.5 stage. They are placeholders (off
  by default), and the torch/torchaudio pairing they were solved for
  (cu130/cu126) needs re-solving against the cu135 index before either is
  turned on.

## The Qwen4 TP engine (qwen4-tp)

Qwen4-35B-A3B runs on the q4_lite geometry. This image **compiles** that
shape from the same source tree as the main engine instead of downloading a
signed package, and stages it as `qwen4-tp`:

- the release feed stopped carrying a CUDA q4_lite package (v0.2.35 has HIP
  and macOS builds only), so there was nothing left to download;
- the **TP (tensor + expert parallel) path** — two cards working on every
  layer instead of taking turns — only ever existed in source. It is the
  community PR Niko1221/Strata#9420, merged onto upstream v0.2.35 on the fork
  `sebrinass/Strata` (branch `ep2-on-main`).

The program is staged through the same component packaging the release
packages use, so a run config keeps naming `"exe": "component:strata-q4-lite"`
and gets `qwen4-tp`.

**Turning it on at runtime** is an environment variable in the run config:

```yaml
env:
  - STRATA_EP2=1
```

**EP2 constraints** (the engine refuses to start otherwise): exactly **two**
CUDA cards, **batch 1**, and no DFlash2 / `--layer-split` / `--peer-device` at
the same time. P2P is not required — the engine probes it at startup and falls
back to a host mailbox (measured 7.1 vs 8.4 us per all-reduce). EP2 also gives
up the cross-card pipelined prefill, so long prompts prefill slower than the
layer split does.
