#!/usr/bin/env bash
# hs-decide-1-flash: Hindsight's 0.8B decision model.
#
# Unlike every other model in this image, this one is not a generator. Hindsight
# hands it a state plus typed questions (choice / score / noul) and reads back a
# probability per option from a single forward pass. There is no decoding loop
# to schedule - only one pass over the classifier columns.
#
# The forward pass runs on llama.cpp (see install-hsdecide-llamacpp.sh: a
# shared-lib llama.cpp plus a ctypes shim built from hs-decide-llamacpp). That
# keeps torch out of the image entirely: the old transformers path had to pull a
# whole CUDA-12.6 torch stack (~5.9 GB) because no torch wheel matches this
# image's CUDA 13.3 base.
#
# This stage only FETCHES the vendor's serving package - the half that renders
# prompts from decision.json and scores the logits. The wheel is ~50 KB.
#
# The 1.5 GB GGUF stays out of the image, mounted at runtime under /models like
# every other weight file.
set -eu
# No `-o pipefail`: this script has no pipelines that matter, and the build's
# shell rejects the option name (CI: "set: pipefail: invalid option name").
echo "hs-decide: fetching serving package (shell ${BASH_VERSION:-sh})"

SRC=/opt/hsdecide-src
HF_ENDPOINT="${HF_ENDPOINT:-https://huggingface.co}"
# Throwaway venv: it exists only to hold `hf` for the download, and is removed
# before this stage is copied anywhere.
FETCH=/tmp/hsdecide-fetch

python3.12 -m venv "${FETCH}"
"${FETCH}/bin/pip" install --upgrade pip >/dev/null
"${FETCH}/bin/pip" install "huggingface_hub[cli]>=0.34"

echo "hs-decide: fetching the serving package from ${HF_ENDPOINT}"
HF_ENDPOINT="${HF_ENDPOINT}" "${FETCH}/bin/hf" download \
    hindsight-ai/hs-decide-1-flash \
    --include "serving/*" --local-dir "${SRC}"

rm -rf "${FETCH}"

# The launcher the llama-swap entry calls. Kept as a thin wrapper so the config
# never has to know which venv carries the package, and so verify can test one
# stable name.
#
# This venv holds the rendering/scoring half only (hindsight_decision + fastapi
# + uvicorn). The forward pass is llama.cpp's, reached through the ctypes shim
# built by install-hsdecide-llamacpp.sh - so no torch, no CUDA wheel, none of
# the 5.9 GB the transformers path needed.
cat > /usr/local/bin/hs-decide-serve <<'SH'
#!/bin/sh
# Its own venv on purpose: the runtime ships a Debian numpy 1.26 that pip
# refuses to uninstall, and hindsight_decision wants numpy>=2. A venv keeps
# both sides happy without touching the system packages.
exec /opt/hsdecide-venv/bin/python /opt/hsdecide/server.py "$@"
SH
chmod 755 /usr/local/bin/hs-decide-serve

echo "hs-decide: serving package vendored at ${SRC}/serving"
