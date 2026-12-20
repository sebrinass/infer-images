#!/usr/bin/env python3
"""Fetch Strata's nemochonk shape engine package from a release, checked against the signed feed.

Mirrors upstream's tools/docker/fetch-engines.py (same signed feed, same
signature checks, same size/SHA-256 checks, same unpacking, same manifest
cross-check), but for ONE shape that upstream's script does not know:
`nemochonk` (Mistral 5 Nano / NemoChonk-Nano-95B-A7B, component
`strata-nemochonk`).

Why not upstream's script: fetch-engines.py walks a fixed list of shapes
(hy4, inkling2, ling32, q4_lite). It lives in the Strata checkout, so a
patch to it would be overwritten by the next build (the checkout is
re-fetched from the pinned ref every time). This file belongs to the image,
so it survives.

    python3 fetch-nemochonk.py --strata-root /src/Strata --release-tag v0.2.35 --flavor cuda12 --out ./pkgs
    python3 fetch-nemochonk.py --strata-root /src/Strata --release-tag v0.2.35 --flavor cuda12 --list

The package lands in <out>/shapes/nemochonk/<version>-<platform>-<backend>[-<variant>]/,
which is where install-strata.sh copies it: components/shapes/nemochonk/engine/.

Only the standard library plus Strata's own terminal modules are used.
"""
from __future__ import annotations

import argparse
import shutil
import sys
from pathlib import Path

#: The one shape this script fetches.
SHAPE = "nemochonk"
PLATFORM = "linux-x86_64"
#: image flavor -> (feed backend, feed variant). CUDA 13 dropped Volta, so the
#: cuda12 flavor is the one that carries sm_70 code (the V100); the cuda13
#: flavor starts at sm_75.
FLAVORS = {
    "cuda13": ("cuda", "cuda13"),
    "cuda12": ("cuda", "cuda12"),
}


def log(message: str) -> None:
    print(message, file=sys.stderr, flush=True)


def load_strata(root: Path):
    """The Strata terminal modules: the signed feed, the trusted keys, the manifest reader."""
    sys.path.insert(0, str(root / "terminal"))
    from strata_control import engine_component as ec, feed as feedmod, shape_engine, signing, transfer, updater
    return ec, feedmod, shape_engine, signing, transfer, updater


def pick_main(feed, feedmod, flavor: str):
    """The main engine package of this flavor (upstream's pick): it carries the archs of this build."""
    backend, variant = FLAVORS[flavor]
    found = [p for p in feed.engine if p.platform == PLATFORM and p.backend == backend and p.variant == variant]
    if not found:
        return None
    return max(found, key=lambda p: feedmod.version_key(p.version))


def pick_shape(feed, feedmod, flavor: str, main_pkg):
    """The newest nemochonk package of this flavor (upstream's pick_shape, one shape)."""
    backend, variant = FLAVORS[flavor]
    pool = [p for p in feed.shape_engines if p.shape == SHAPE and p.platform == PLATFORM and p.backend == backend]
    if not pool:
        return None
    exact = [p for p in pool if p.variant == variant]
    if exact:
        return max(exact, key=lambda p: feedmod.version_key(p.version))
    # No package for this CUDA major: fall back to one whose machine code
    # overlaps the main engine's (upstream does the same for its shapes).
    if main_pkg is not None and main_pkg.archs:
        want = set(main_pkg.archs)
        overlap = [p for p in pool if set(p.archs) & want]
        if overlap:
            return max(overlap, key=lambda p: feedmod.version_key(p.version))
    return None


def fetch_one(feed, pkg, out: Path, trusted: dict, modules) -> Path:
    """Download, unpack and verify one package, exactly as upstream's fetch_one does."""
    ec, feedmod, shape_engine, signing, transfer, updater = modules
    base = out / "shapes" / SHAPE
    base.mkdir(parents=True, exist_ok=True)
    folder = base / updater.folder_name(pkg)
    archive = out / ".partial" / pkg.url.rsplit("/", 1)[-1]
    if folder.is_dir() and (folder / ec.MANIFEST).is_file() and transfer.sha256_file(folder / ec.MANIFEST) == pkg.manifest_sha256:
        log(f"  {folder.name}: already unpacked, manifest matches the feed")
    else:
        log(f"  downloading {pkg.url} ({pkg.size / (1 << 20):.0f} MiB)")
        try:
            transfer.download(feed.url(pkg.url), archive, size=pkg.size, sha256=pkg.sha256)
        except transfer.TransferError as exc:
            raise SystemExit(f"fetch-nemochonk: {exc}")
        log("  size and SHA-256 match the signed feed; unpacking")
        try:
            updater.extract(archive, folder, pkg.format, pkg.installed_bytes)
        except updater.UpdateError as exc:
            raise SystemExit(f"fetch-nemochonk: {exc}")
        finally:
            archive.unlink(missing_ok=True)
    manifest = folder / ec.MANIFEST
    if transfer.sha256_file(manifest) != pkg.manifest_sha256:
        raise SystemExit(f"fetch-nemochonk: {folder.name} has a manifest the signed feed does not name")
    expected_id = shape_engine.component_id(pkg.shape)
    try:
        component = ec.read_manifest(folder, component_id=expected_id)
    except ec.ComponentProblem as exc:
        raise SystemExit(f"fetch-nemochonk: {folder.name}: the package manifest is invalid: {exc}")
    for name, a, b in (("version", component.version, pkg.version), ("platform", component.platform, pkg.platform),
                       ("backend", component.backend, pkg.backend), ("variant", component.variant, pkg.variant),
                       ("shape", component.shape, pkg.shape),
                       ("build_id", component.build_id, pkg.build_id), ("archs", set(component.archs), set(pkg.archs))):
        if a != b:
            raise SystemExit(f"fetch-nemochonk: {folder.name}: the manifest says a different {name} than the signed feed")
    outer = ec._verifier
    signing.install_component_verifier(trusted)
    try:
        ec.verify_signature(component, {ec.ENV_REQUIRE_SIGNED: "1"})
        ec.verify(component, full=True)
    except ec.ComponentProblem as exc:
        raise SystemExit(f"fetch-nemochonk: {folder.name} failed its check: {exc}")
    finally:
        ec.register_signature_verifier(outer)
    log(f"  {folder.name}: signature and every file verified (build {pkg.build_id})")
    return folder


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--strata-root", type=Path, default=None,
                    help="the Strata checkout (its terminal/ carries the feed code and the trusted keys)")
    ap.add_argument("--release-tag", help="the GitHub release tag, for example v0.2.35")
    ap.add_argument("--source", help="a release folder or base URL holding strata-feed.json(.sig) (instead of --release-tag)")
    ap.add_argument("--repo", default="Niko1221/Strata", help="owner/name of the GitHub repository (default %(default)s)")
    ap.add_argument("--flavor", required=True, choices=sorted(FLAVORS))
    ap.add_argument("--out", type=Path, help="where the unpacked package folder goes")
    ap.add_argument("--list", action="store_true", help="only print which package this flavor would use")
    a = ap.parse_args()
    if bool(a.release_tag) == bool(a.source):
        ap.error("give exactly one of --release-tag and --source")
    if not a.list and not a.out:
        ap.error("--out is required")

    root = a.strata_root or Path(__file__).resolve().parents[1]
    modules = load_strata(root.resolve())
    ec, feedmod, shape_engine, signing, transfer, updater = modules

    source = a.source or f"https://github.com/{a.repo}/releases/download/{a.release_tag}"
    trusted = signing.load_trusted_keys()
    log(f"feed: {source}")
    try:
        feed = feedmod.fetch(source, trusted)
    except feedmod.FeedError as exc:
        raise SystemExit(f"fetch-nemochonk: {exc}")
    log(f"feed signature OK (key {feed.key_id}), channel {feed.channel}, sequence {feed.sequence}")

    main_pkg = pick_main(feed, feedmod, a.flavor)
    pkg = pick_shape(feed, feedmod, a.flavor, main_pkg)
    if pkg is None:
        raise SystemExit(
            f"fetch-nemochonk: the {a.release_tag} feed carries no {SHAPE} package "
            f"for {a.flavor} on {PLATFORM}"
        )
    log(f"{a.flavor} [{SHAPE}]: {pkg.label} ({pkg.url})")
    if a.list:
        print(f"{a.flavor}\t{pkg.url}\t{pkg.size}\t{pkg.sha256}\t{pkg.version}\t{pkg.variant}\t{updater.folder_name(pkg)}")
        return 0

    a.out.mkdir(parents=True, exist_ok=True)
    folder = fetch_one(feed, pkg, a.out, trusted, modules)
    print(folder)
    if (a.out / ".partial").is_dir():
        shutil.rmtree(a.out / ".partial", ignore_errors=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
