#!/usr/bin/env python3
"""Build a deduplicated list of the license files in the locked Mac dependency tree."""
from pathlib import Path
import json
import subprocess

root = Path(__file__).resolve().parents[1]
metadata = json.loads(subprocess.check_output([
    "cargo", "metadata", "--locked", "--offline", "--format-version", "1",
    "--filter-platform", "aarch64-apple-darwin",
], cwd=root))
packages = [p for p in metadata["packages"] if p["source"]]
out = [
    "Coset · Third-party software",
    "",
    "The following Rust crates are dependencies of the macOS build, including build tools.",
    "The license column reproduces the expressions in their manifests. Identical texts are",
    "collected once. Numbers in brackets refer to those texts below.",
    "MacTeX and Git are separate programs provided by the user.",
    "",
    "libsqlite3-sys includes SQLite. The core SQLite source is in the public domain.",
    "https://www.sqlite.org/copyright.html",
    "",
]
licenses = {}
extra = root / "docs" / "licenses"
for p in sorted(packages, key=lambda p: (p["name"], p["version"])):
    base = Path(p["manifest_path"]).parent
    files = sorted(q for q in base.iterdir() if q.is_file() and q.name.upper().startswith(
        ("LICENSE", "LICENCE", "COPYING", "NOTICE", "COPYRIGHT")))
    if not files:
        fallback = extra / (("objc2" if p["name"].startswith("objc2-") else p["name"]) + ".txt")
        if not fallback.is_file():
            raise SystemExit("Missing license text for " + p["name"])
        files.append(fallback)
    references = []
    for path in files:
        text = path.read_text(errors="replace").strip()
        if text:
            nr = licenses.setdefault(text, len(licenses)+1)
            references.append(f"[{nr}]")
    out.append(f"{p['name']} {p['version']}  ·  {p['license']}  {' '.join(references)}")
    out.append("  " + (p["repository"] or f"https://crates.io/crates/{p['name']}"))
out += ["", "License texts"]
for text, number in licenses.items():
    out += ["", "-" * 72, f"[{number}]", "", text]
dest = root / "docs" / "ThirdParty.txt"
dest.write_text("\n".join(out) + "\n")
print(f"{len(packages)} dependencies, {len(licenses)} distinct license texts in {dest}")
