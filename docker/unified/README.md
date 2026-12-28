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
  CUDA 13 stage, which does not serve the V100 and is therefore left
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
- Basalt-Ampere, the Ampere (sm_86) fork of the Basalt engine — the Qwen4-35B-A3B
  and the Mistral 5 Nano shapes, compiled from source (`INCLUDE_BASALT`,
  `--no-basalt`). **Off by default** (the engine is built only when a build
  asks for it), but nothing was removed — one switch turns it back on. A
  SECOND engine beside Strata, not a replacement: the packs are mounted under
  /models like every other weight file. See the Basalt section below.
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
hs-decide) and leave the placeholders out (vLLM, vLLM-Omni, SGLang). The
Basalt engine is **not** part of that set: it is off by default, and only a
manual run that picks a shape in the `basalt_models` dropdown turns it on.

At build time the baked-in config has the entries of disabled components
commented out automatically (matched by what the entry's cmd invokes, not by
its name), so the image config never references a binary that was left out.
A bind-mounted config is NOT touched — keep it in sync manually.

## CUDA 13.5 and the A2 pair (sm_86)

**Rewritten 2026-12-21: the image moved to CUDA 13.5, sm_86 only.**

- The base image is **`nvidia/cuda:13.5.1`** (devel + runtime), pinned. Every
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

## Basalt-Ampere (the Basalt engine on sm_86)

**Off by default.** The Ampere fork did not pay off in the user tests yet, so
the engine is not built any more — but nothing was deleted: the install
script, the run configs, the launcher and the docs below all stay in the
tree, and one switch turns the engine back on:

- locally: `--basalt` on the command line, or `INCLUDE_BASALT=1` as an env
  var (`--basalt-qwen4` / `--basalt-mistral5` pick the shapes);
- in CI: the `basalt_models` dropdown of a manual run (both / qwen4 /
  mistral5; `none` builds no engine, and that is the default).

A build without the engine carries no Basalt binaries, and the two
`basalt-*` entries are commented out of the baked llama-swap config.

With the engine enabled, the image carries a **second inference engine**
beside Strata: `dunkman/Basalt-Ampere`, the community Ampere (`sm_86`) fork
of the Basalt engine. It is compiled from source in its own build stage and
staged under `/opt/basalt`, with a Python server that speaks the OpenAI and
Anthropic APIs.

It does **not** replace Strata. Strata serves the Qwen4-35B-A3B TP shape and
the NemoChonk/Mistral 5 Nano shape from its own signed packages; Basalt
serves the same two model families from their own `.basalt` packs. Both can
be in the image and both have their own llama-swap entries.

### Switches

| Build arg | Default | What it does |
|---|---|---|
| `INCLUDE_BASALT` | `0` | The whole engine. `0` (the default) takes both model shapes with it. |
| `BASALT_QWEN4` | `0` | Compiles the Qwen4-35B-A3B shape (`qwen4exp`) and keeps the `basalt-qwen4` config entry. |
| `BASALT_MISTRAL5` | `0` | Compiles the Mistral 5 Nano shape (`mistral5`) and keeps the `basalt-mistral5` config entry. |
| `BASALT_REF` | *(empty)* | The source to build. Empty follows the newest GitHub release (`releases/latest`); a tag, branch or commit pins it. |

CLI flags: `--basalt` / `--no-basalt`, `--basalt-qwen4` / `--no-basalt-qwen4`,
`--basalt-mistral5` / `--no-basalt-mistral5`. In CI, `basalt_models`
(both / qwen4 / mistral5 / none, default none) and `basalt_ref` are
workflow_dispatch inputs.

The model switches control **both** what is compiled and what is in the
baked llama-swap config: a shape that was left out of the build has its
config entry commented out, so the image never names a model the engine
cannot serve.

### The weights are NOT in the image

Basalt's packs are single `.basalt` files, and they are big. Download them
yourself and mount them under `/models`, like every other weight file here:

| Model | Pack file | Where from |
|---|---|---|
| Qwen4-35B-A3B | `Qwen4-35B-A3B-STQ-3.000bpw-16GB.basalt` | [florian862-art/Qwen4-35B-A3B-STQ-Basalt](https://huggingface.co/florian862-art/Qwen4-35B-A3B-STQ-Basalt) |
| Mistral 5 Nano | `Mistral-5-Nano-Preview-MXFP4.basalt` | [jesdga/Mistral-5-Nano-Basalt](https://huggingface.co/jesdga/Mistral-5-Nano-Basalt) |

```sh
hf download florian862-art/Qwen4-35B-A3B-STQ-Basalt \
  Qwen4-35B-A3B-STQ-3.000bpw-16GB.basalt --local-dir models
hf download jesdga/Mistral-5-Nano-Basalt \
  Mistral-5-Nano-Preview-MXFP4.basalt --local-dir models
```

**Why these two packs** (2x A2 16 GB, no NVLink):

- **Qwen4**: the STQ-Trellis 3.000 bpw tier is the one built for a 16 GB
  card - 11.40 GiB of routed experts plus ~4.5 GiB of fixed overhead, which
  is what one A2 holds. The published NVFP4 pack needs 16.88 GiB of experts
  and so does not fit one 16 GB card, and the next STQ tier up (4.000 bpw,
  15.15 GiB of experts) leaves no room for the KV cache.
- **Mistral 5 Nano**: the MXFP4 pack is the only published one (59 GB), and
  its experts run in **peer** mode across the two cards - the second card
  holds expert homes the first one cannot, which is what the `gpu-mode
  peer` setting in the run config asks for.

Note that the STQ (EXL3/STQ-PAIR1) expert format runs on **one GPU only** in
this engine: upstream's model page says "EXL3/STQ packs run on one GPU only
(`--gpu-mode peer` and `split` are refused at start)". That is why the
Qwen4 run config names a single card and the Mistral one names both.

### Running it

The baked config has two entries, both through the `basalt-serve` launcher
(with the engine off, both are commented out):

```yaml
"basalt-qwen4":
  cmd: >
    /usr/local/bin/basalt-serve
    --config /opt/basalt/config/qwen4.json
    --port ${PORT}
```

The launcher exists because the engine cannot serve from a read-only root:
it points `HOME` at `/data/basalt` (the server writes its per-model folder
under `$HOME/.cache/basalt`) and copies the config there (the server writes
its lifetime token counters to a totals file **next to the config**). The
model paths inside the config are absolute (`/models/...`), so the copy keeps
pointing at the mounted packs.

The port in the run configs (8080) is only a fallback: llama-swap starts the
model with `--port ${PORT}`, and the command line wins over the config file
(upstream's rule: "the command line wins for every model").

The server binds **loopback** (`127.0.0.1`), which is upstream's own
default. llama-swap reaches the model over localhost - its default upstream
URL is `http://localhost:${PORT}` - and upstream refuses an api-key in a
config file, so a config file can never make a `0.0.0.0` bind safe. To
publish the engine directly, give it an api-key on the command line:

```sh
docker run --rm --gpus all -p 8081:8081 \
  --entrypoint /usr/local/bin/basalt-serve IMAGE \
  --config /opt/basalt/config/qwen4.json \
  --host 0.0.0.0 --port 8081 --api-key YOUR_KEY
```

### Where things live

```
/opt/basalt/bin/basalt      the engine (it finds its install root as the
                             directory above itself, so it must stay in bin/)
/opt/basalt/serve/          the Python server
/opt/basalt/tools/          the tools the server imports
/opt/basalt/data/            data/profiles/*.prof (the expert profiles the
                             engine reads, one per model shape) and
                             data/flags.toml (the server's whole option set)
/opt/basalt/.venv/          the server's Python environment
/opt/basalt/uv.lock         the packages that venv must hold (the image
                             checks the venv against it)
/opt/basalt/config/         the two run configs
/usr/local/bin/basalt-serve the launcher llama-swap calls
/data/basalt/               HOME at run time: the cache and the totals files
```

The tree is the one upstream's own Dockerfile lays down, because the engine
reads it by that shape: the install root is the directory **above** the
binary, the profiles are under `<root>/data/profiles` and the server runs
with `<root>/.venv`'s python.

