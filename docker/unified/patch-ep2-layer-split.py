#!/usr/bin/env python3
"""Teach the serve layer not to turn a multi-GPU config into a layer split while
the TP engine (STRATA_EP2=1) is on.

The serve layer decides by itself that a config with more than one GPU is a
layer split and adds --layer-split to the engine's args. The EP2 engine
refuses that argument ("STRATA_EP2=1 cannot be combined with --layer-split"),
so a TP start would fail unless the file inside the container is edited by
hand - and a container rebuild loses that edit. This patches the staged copy
at build time instead.

Idempotent: a tree that already knows about STRATA_EP2 is left alone, so the
patch can be applied again after an upstream merge that fixes it properly.

Usage: patch-ep2-layer-split.py <path to engines.py>
"""
import re
import sys


def main() -> int:
    if len(sys.argv) != 2:
        print("usage: patch-ep2-layer-split.py <engines.py>", file=sys.stderr)
        return 2
    path = sys.argv[1]
    try:
        src = open(path, encoding="utf-8").read()
    except OSError as exc:
        print(f"EP2 layer-split guard: cannot read {path}: {exc}", file=sys.stderr)
        return 1

    if "STRATA_EP2" in src:
        print("EP2 layer-split guard: already present, left alone")
        return 0

    if not re.search(r"^import os$", src, re.M):
        print("EP2 layer-split guard: the serve module does not import os", file=sys.stderr)
        return 1

    # The first "    return " inside layer_split_of() is the one that decides.
    m = re.search(r"(def layer_split_of\([^)]*\)[^\n]*:\n)(.*?)(\n    return )", src, re.S)
    if not m:
        print("EP2 layer-split guard: layer_split_of() not found", file=sys.stderr)
        return 1

    guard = (
        '\n    if os.environ.get("STRATA_EP2") == "1":\n'
        "        return False\n"
    )
    src = src[: m.start(3)] + guard + src[m.start(3) :]
    try:
        open(path, "w", encoding="utf-8").write(src)
    except OSError as exc:
        print(f"EP2 layer-split guard: cannot write {path}: {exc}", file=sys.stderr)
        return 1

    # A patched file that does not parse would break the whole serve layer.
    try:
        compile(src, path, "exec")
    except SyntaxError as exc:
        print(f"EP2 layer-split guard: the patched file does not parse: {exc}", file=sys.stderr)
        return 1

    print("EP2 layer-split guard: added to the serve layer")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
