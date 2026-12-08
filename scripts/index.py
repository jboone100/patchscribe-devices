#!/usr/bin/env python3
"""Writes index.yaml: the catalogue PatchScribe's More synths reads (its core catalog.h).

Each definition's id, maker, model, status and authors (from its own file), its path here, size and
SHA-256, so the app can check that what it downloads is that file. Run on every push to main by
.github/workflows/index.yml, which commits the result; run it yourself to see what it would list:

    scripts/index.py            # writes index.yaml
    scripts/index.py --check    # exit 1 if index.yaml isn't up to date
"""

import glob
import hashlib
import json
import os
import sys

import yaml

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def entry(path):
    with open(os.path.join(ROOT, path), "rb") as f:
        data = f.read()
    d = yaml.safe_load(data)
    return {
        "id": d["id"],
        "manufacturer": d["manufacturer"],
        "model": d["model"],
        "status": d.get("status", "experimental"),
        "path": path,
        "size": len(data),
        "sha256": hashlib.sha256(data).hexdigest(),
        "authors": list(d.get("authors", [])),
    }


def render(entries):
    # Written by hand rather than yaml.dump, so the file reads the same way every run.
    q = json.dumps  # a JSON string is a YAML string
    lines = ["# Made by scripts/index.py: don't edit. PatchScribe's More synths reads it.", "version: 1", "definitions:"]
    for e in entries:
        lines += [
            f"  - id: {q(e['id'])}",
            f"    manufacturer: {q(e['manufacturer'])}",
            f"    model: {q(e['model'])}",
            f"    status: {q(e['status'])}",
            f"    path: {q(e['path'])}",
            f"    size: {e['size']}",
            f"    sha256: {q(e['sha256'])}",
            f"    authors: [{', '.join(q(a) for a in e['authors'])}]",
        ]
    return "\n".join(lines) + "\n"


def main():
    paths = sorted(os.path.relpath(p, ROOT) for p in glob.glob(os.path.join(ROOT, "*", "*.yaml")))
    paths = [p for p in paths if not p.startswith(("docs/", "scripts/", "."))]
    entries = sorted((entry(p) for p in paths), key=lambda e: (e["manufacturer"].lower(), e["model"].lower()))
    ids = [e["id"] for e in entries]
    if len(ids) != len(set(ids)):
        sys.exit("index: two definitions share an id: " + ", ".join(sorted({i for i in ids if ids.count(i) > 1})))
    text = render(entries)
    target = os.path.join(ROOT, "index.yaml")
    if "--check" in sys.argv:
        current = open(target).read() if os.path.exists(target) else ""
        if current != text:
            sys.exit("index.yaml isn't up to date: run scripts/index.py")
        return
    with open(target, "w") as f:
        f.write(text)
    print(f"index.yaml: {len(entries)} definitions")


if __name__ == "__main__":
    main()
