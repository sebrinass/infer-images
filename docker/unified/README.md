# Unified Docker Container

These scripts create a custom llama-swap container. Every component can be
left out of the build to shrink the image. The default set is llama.cpp +
llama-swap + vLLM + Strata; everything marked "opt-in" below is off
unless you ask for it:

- llama-server for LLMs, rerank and embedding model support (CUDA + Vulkan dual backend, runs on NVIDIA/AMD/Intel GPUs) — `--no-llama`
- llama.cpp's llama-tts tool (opt-in, ~128 MB) — `--llamatts`
- audiocpp_server for TTS and ASR (opt-in) — `--audiocpp` / `--no-audiocpp`
- vLLM for OpenAI-compatible high-throughput serving — opt-in since 2026-12-09,
  `--vllm` (~4.7 GB). Nothing in the live config needs it: hs-decide brings its
  own CUDA torch now
- SGLang (isolated venv, opt-in: vLLM covers the same models) — `--sglang` / `--no-sglang` (~9.5 GB)
- Strata is three separable pieces (2026-12-09):
  - the terminal runtime (`INCLUDE_STRATA_RUNTIME`, ~1 GB with the Python
    server environment) — every shape needs it;
  - the main engine, i.e. the Qwen3.8-Flash-Next shape (`STRATA_BUILD_ENGINE`,
    `--strata-engine` / `--no-strata-engine`) — compiled from the latest Strata
    release tag, ~20 min of sm_86 CUDA. Off by default: the live image is
    Qwen4-only, so the compile is skipped and the Flash-Next shape is not shipped;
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
- Inkling-2-Mini engine (opt-in, ~555 MB component) — `--inkling` /
  `--no-inkling`. Off by default after the dual-A2 EP2 build proved slower
  than Qwen for long agent sessions; it uses the same Strata checkout and is
  installed as the `strata-inkling` shape component only when requested.
- Edge0 145B / 120B latent-MoE engine (`edge0-strata`, installed to
  `/opt/edge0`, separate from `/opt/strata`) — opt-in since 2026-11-16, `--edge0`
  / `--no-edge0` (~1 GB). Model packs are host mounts, not image content;
  launch with `/opt/edge0/run <pack>`. Dropped from the default set because the
  120B pack ran ~14 tok/s on 2x A2 and lost to Swift-Qwen3.8-27B on five of six
  published quality benchmarks.
- the llama-swap binary itself (the image entrypoint) — `--no-llama-swap`
- stable-diffusion.cpp (off by default, opt in with `--sd`)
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

Two vLLM add-ons are opt-in as well (off by default):

- vLLM-Omni — `--vllm-omni`. Its version is auto-aligned to the vLLM
  major.minor line (vLLM 0.31.x -> vLLM-Omni 0.31.x, pre-releases included),
  because the two packages release on independent schedules and a stable
  omni that lags vLLM breaks with import errors. Override with `VLLM_OMNI_REF`.
- vllm-gguf-plugin (GGUF models served directly by vLLM) — `--vllm-gguf`

Example: `./build-image.sh --cuda --no-sglang --no-vllm` builds a ~3 GB image
with just llama.cpp + Strata. Full image: ~11 GB compressed.

Switches are also available as `INCLUDE_*` env vars (`INCLUDE_SGLANG=1
./build-image.sh --cuda`) and, for manually-triggered CI runs, as
workflow_dispatch checkboxes. Push/scheduled builds include the default set
and leave every opt-in component out (SGLang, audio.cpp, llama-tts, SD,
Inkling, hs-decide, the vLLM add-ons, the rootless variant).

At build time the baked-in config has the entries of disabled components
commented out automatically (matched by what the entry's cmd invokes, not by
its name), so the image config never references a binary that was left out.
A bind-mounted config is NOT touched — keep it in sync manually.

## The sm86 Strata fork (independent engine module)

**Status (2026-12-12): retired on this box.** The fork showed no decode-speed
gain over upstream's q4_lite engine (GSQ on the fork ~41 tok/s vs IQ4_XS on
upstream ~47, Q8 on upstream ~33), and the model it existed for was dropped, so
the module is opt-in only now.

`INCLUDE_Q4LITE_SM86` (default **off** since 2026-12-12) adds a second, independent Strata
engine to the image: `alesha-pro/Strata`, the Ampere-tuned fork of
Niko1221/Strata, built here from source for sm_86 (the RTX 3090 / Tesla A2
class this box runs).

| path | what |
|---|---|
| `/opt/strata` | upstream Strata (q4_lite engine = the signed release package) |
| `/opt/strata-sm86` | the fork: its own engine, its own terminal tree, its own venv |

The two never share a path, a component id or a config key, so the fork is
purely additive: the live Qwen4-35B-A3B entry keeps using upstream's package
until a run config points at the fork. `--no-q4lite-sm86` (or
`INCLUDE_Q4LITE_SM86=0`) drops it again.

The fork publishes no releases, so its branch head is the version: every build
(push, the 3-day cron, a manual run) takes the newest commit - the module
follows upstream automatically. `STRATA_SM86_REF` pins it to a commit when a
build must be reproducible.

What the fork brings that upstream does not have: CUDA kernels hand-tuned for
sm_86, the q4_opt decode/prefill speed-ups in the q4_lite geometry, native
GSQ-RCO (IQ2/IQ3) expert kernels, the wide lookup windows (`--lookup-max-t`)
and the runtime control vectors.

Using it:

1. copy the shipped template to the model dir and adjust the paths
   (`/opt/strata-sm86/configs/strata-qwen4-35b-a3b-sm86.json`),
2. point a llama-swap entry at `/opt/strata-sm86/run <that config>`
   (llama-swap sets `PORT`; the launcher passes it to the fork's server).

The run config's flags are the fork's own vocabulary (its engine refuses
flags it does not know): `--pack`, `--native`, `--expert-cache <n>`,
`--draft dflash2`, `--lookup-max-t 64`, `--prefill 512`. The upstream
config's `--native-dense-gguf` / `--kv-resident` are NOT accepted by the
fork's engine.
