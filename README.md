# infer-images

Rolling Docker images for the local inference stack. This repository holds
build recipes only; every component is fetched at its latest version on each
build.

    docker pull ghcr.io/sebrinass/infer-images:latest

The image carries CUDA and Vulkan backends, llama.cpp, llama-swap, Strata
(runtime + main engine + q4_lite), stable-diffusion.cpp, audio.cpp and
hs-decide by default; vLLM, vLLM-Omni and SGLang are placeholders that are not
built. Basalt-Ampere (the Ampere fork of the Basalt engine: the Qwen4-35B-A3B
and the Mistral 5 Nano shapes) is off by default and built only on request. The CUDA base is 12.9.1, compiled for sm_70 (Tesla V100) and
sm_86 (Tesla A2); vLLM/SGLang keep their own CUDA 13 stage.
Individual components are toggled with `INCLUDE_*` build args - see
`docker/unified/README.md`.

Builds run on pushes to `docker/unified/**` or the workflow, every 3 days, and
on manual dispatch. Not a fork; the llama-swap binary comes from its upstream
release.
