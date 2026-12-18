#!/bin/bash
# Install volta-forever (VF) - the compatibility layer that lets CUDA 13
# programs (built for sm_75 and later, with no code for sm_70) run on a
# Tesla V100 through the R580 driver.
#
# VF ships as a prebuilt release (Rust launcher + a forward-compat library
# set), so nothing is compiled here: the archive is downloaded, its SHA-256
# is checked against the release's SHA256SUMS, and it is unpacked under
# VF_PREFIX. The launcher finds the rest of the archive from its own place,
# so a link in /usr/local/bin is all that is needed to use it.
#
# The CUDA 12.9.2 runtime libraries that VF needs (cuBLAS, cuBLASLt,
# nvJitLink: 1.0 GB) are NOT redistributed by the project: `vf fetch`
# downloads them from NVIDIA's public archives. That step is best effort
# here - a build must not fail because NVIDIA's archive was slow - and it
# can be repeated inside the running container.
#
# Usage: ./install-vf.sh <version>
# Env:   VF_PREFIX (default /opt/volta-forever)
#        VF_FETCH (default 1: run `vf fetch` after unpacking)
set -e

VF_VERSION="${1:-0.1.7}"
VF_PREFIX="${VF_PREFIX:-/opt/volta-forever}"
VF_FETCH="${VF_FETCH:-1}"
VF_REPO="https://github.com/nbald/volta-forever"
ARCHIVE="volta-forever-${VF_VERSION}-linux-x86_64.tar.gz"
VF_HOME="${VF_PREFIX}/volta-forever-${VF_VERSION}-linux-x86_64"
WORK=/tmp/vf-install

rm -rf "$WORK"
mkdir -p "$WORK"

echo "=== volta-forever ${VF_VERSION} -> ${VF_PREFIX} ==="

curl -fsSL -o "$WORK/${ARCHIVE}" \
    "${VF_REPO}/releases/download/v${VF_VERSION}/${ARCHIVE}"
curl -fsSL -o "$WORK/SHA256SUMS" \
    "${VF_REPO}/releases/download/v${VF_VERSION}/SHA256SUMS"

# Check the archive against the release's SHA256SUMS before unpacking it.
expected=$(grep " ${ARCHIVE}$" "$WORK/SHA256SUMS" | awk '{print $1}')
[ -n "$expected" ] || { echo "ERROR: ${ARCHIVE} is not listed in SHA256SUMS" >&2; exit 1; }
actual=$(sha256sum "$WORK/${ARCHIVE}" | awk '{print $1}')
[ "$expected" = "$actual" ] || { echo "ERROR: SHA-256 mismatch for ${ARCHIVE}" >&2; exit 1; }
echo "SHA-256 ok: $actual"

mkdir -p "$VF_PREFIX"
tar -xzf "$WORK/${ARCHIVE}" -C "$VF_PREFIX"
rm -rf "$WORK"

if [ "$VF_FETCH" = "1" ]; then
    # ~1 GB of CUDA 12.9.2 libraries from NVIDIA's archives. Best effort:
    # a failure here still leaves a usable launcher, and `vf fetch` can be
    # run again inside the running container.
    echo "--- vf fetch (CUDA 12.9.2 libraries, ~1 GB) ---"
    if ! "$VF_HOME/bin/vf" fetch; then
        echo "WARN: vf fetch failed - run 'vf fetch' inside the container before using VF" >&2
    fi
fi

"$VF_HOME/bin/vf" version || true
echo "=== volta-forever installed ==="
ls -la "$VF_PREFIX"
