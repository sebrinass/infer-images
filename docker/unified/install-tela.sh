#!/bin/bash
# Install Tela - download the prebuilt release archive, verify it, and stage a
# copy for the image. Tela is a C++/CUDA inference engine (MiniMax-H3, Ideogram
# 4.6, upscalers); upstream ships prebuilt Linux archives, so nothing is
# compiled here.
#
# Usage: ./install-tela.sh <version>        Env: TELA_CUDA (default cu134)
#
# The cu134 build needs an NVIDIA driver with CUDA 13.0+; the cu128 build is the
# fallback for older drivers. The release archives carry fatbins for
# sm_86/sm_89/sm_120, so an A2 (sm_86) is covered.
#
# The archive is verified against the release's SHA256SUMS.txt before anything
# is unpacked, and the staged copy is checked with tela --help (doctor needs a
# GPU and is only run when one is present).
set -euo pipefail

VERSION="${1:-${TELA_VERSION:-latest}}"
CUDA_VARIANT="${TELA_CUDA:-cu134}"
REPO="sfumato-ai/tela"
ASSET="tela-linux-x86_64-${CUDA_VARIANT}.tar.gz"
BASE_URL="https://github.com/${REPO}/releases"
STAGE=/install/tela
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

fail() {
    echo "tela: $1" >&2
    exit 1
}

command -v curl >/dev/null 2>&1 || fail "curl is required"
command -v tar >/dev/null 2>&1 || fail "tar is required"
command -v sha256sum >/dev/null 2>&1 || fail "sha256sum is required"

case "$VERSION" in
    latest|release)
        # The rolling release: the archive and its checksum file both come from
        # the newest tag, so they always match each other.
        tag="latest"
        url="${BASE_URL}/latest/download/${ASSET}"
        sums_url="${BASE_URL}/latest/download/SHA256SUMS.txt"
        ;;
    v*)
        tag="$VERSION"
        url="${BASE_URL}/download/${tag}/${ASSET}"
        sums_url="${BASE_URL}/download/${tag}/SHA256SUMS.txt"
        ;;
    *)
        tag="v$VERSION"
        url="${BASE_URL}/download/${tag}/${ASSET}"
        sums_url="${BASE_URL}/download/${tag}/SHA256SUMS.txt"
        ;;
esac

echo "tela: fetching ${ASSET} (${tag}, ${CUDA_VARIANT})"
curl -fsSL --retry 5 --retry-delay 3 -o "$TMP/$ASSET" "$url" || fail "download failed: $url"

# --- verify against the release's checksum file before unpacking anything ---
echo "tela: verifying the archive checksum"
curl -fsSL --retry 5 --retry-delay 3 -o "$TMP/SHA256SUMS.txt" "$sums_url" \
    || fail "could not fetch SHA256SUMS.txt for $tag"
want=$(grep -F " $ASSET" "$TMP/SHA256SUMS.txt" | awk '{print $1}' | head -1)
[ -n "$want" ] || fail "SHA256SUMS.txt carries no entry for $ASSET"
have=$(sha256sum "$TMP/$ASSET" | awk '{print $1}')
[ "$have" = "$want" ] || fail "checksum mismatch for $ASSET (expected $want, got $have)"
echo "tela: checksum ok ($want)"

echo "tela: unpacking"
mkdir -p "$TMP/x"
tar -xzf "$TMP/$ASSET" -C "$TMP/x" || fail "unpack failed"
[ -x "$TMP/x/bin/tela" ] || fail "the archive carries no bin/tela"

# --- keep what the runtime needs, drop what the image already has ---
#   lib/libcublasLt.so*, lib/libcudart.so* : the image carries CUDA 13.5's own
#   lib/: KEEPED for now. The archive's own ffmpeg libs may not match the
#   image's, and a wrong soname there breaks the binary at load time; the
#   trimming is a follow-up once tela doctor passes on real hardware.
#   include/: C API headers, not needed at runtime.
echo "tela: staging"
mkdir -p "$STAGE"
cp -a "$TMP/x/bin" "$STAGE/"
cp -a "$TMP/x/lib" "$STAGE/"
[ -d "$TMP/x/assets" ] && cp -a "$TMP/x/assets" "$STAGE/"
[ -d "$TMP/x/presets" ] && cp -a "$TMP/x/presets" "$STAGE/"
for f in LICENSE THIRD_PARTY_NOTICES.txt LICENSE.LGPL-2.1; do
    [ -f "$TMP/x/$f" ] && cp -a "$TMP/x/$f" "$STAGE/"
done
chmod -R a+rX "$STAGE"

[ -x "$STAGE/bin/tela" ] || fail "staged tree carries no bin/tela"
"$STAGE/bin/tela" --help >/dev/null 2>&1 || fail "$STAGE/bin/tela failed --help"

if command -v nvidia-smi >/dev/null 2>&1 && nvidia-smi >/dev/null 2>&1; then
    "$STAGE/bin/tela" doctor || echo "tela: doctor reported problems (the image build has no GPU state to check)"
else
    echo "tela: no GPU here, skipping doctor"
fi

echo "tela: installed to $STAGE ($(du -sh "$STAGE" | cut -f1)) version=$VERSION"
