#!/usr/bin/env python3
"""Rewrites a sonora tree to use a vendored sonora-core checkout instead of the git pin.

- Cargo.toml: every `sonora-core` git dependency becomes a path dependency into
  `vendor/sonora-core/crates/<name>`.
- Cargo.lock: entries of crates from the pinned `sonora-core` revision lose their git
  `source`/`checksum` (path packages have none), and any workspace crate the fork adds and the
  upstream lock does not know yet (currently `yandex`) gets its package block, plus its name in
  the dependent package's `dependencies` list.
"""
import re
import sys
import tomllib
from pathlib import Path

root = Path(sys.argv[1])
core = root / "vendor" / "sonora-core"
if not core.is_dir():
    sys.exit("vendor/sonora-core is missing")

GIT = re.compile(
    r'^([A-Za-z0-9_-]+) = \{ git = "https://github\.com/sonorahq/sonora-core", rev = "[0-9a-f]+" \}$',
    re.M,
)

toml_path = root / "Cargo.toml"
text = toml_path.read_text()
text, count = GIT.subn(r'\1 = { path = "vendor/sonora-core/crates/\1" }', text)
if count == 0:
    sys.exit("no sonora-core git dependencies found in Cargo.toml")
toml_path.write_text(text)

lock_path = root / "Cargo.lock"
raw = lock_path.read_text()
header, sep, body = raw.partition("[[package]]")
if not sep:
    sys.exit("Cargo.lock has no packages")
blocks = [b for b in ("[[package]]" + body).split("[[package]]") if b.strip()]
preamble = header

def block_name(block: str):
    m = re.search(r'^name = "([^"]+)"', block, re.M)
    return m.group(1) if m else None

def block_field(block: str, field: str):
    m = re.search(rf'^{field} = "([^"]+)"', block, re.M)
    return m.group(1) if m else None

# Normalize: path crates carry neither source nor checksum.
for i, block in enumerate(blocks):
    src = block_field(block, "source") or ""
    if src.startswith("git+https://github.com/sonorahq/sonora-core"):
        blocks[i] = re.sub(r"^(source|checksum) = .*\n", "", block, flags=re.M)

names = {}
for block in blocks:
    name = block_name(block)
    version = block_field(block, "version")
    if name and version:
        names.setdefault(name, []).append(version)

core_toml = tomllib.loads((core / "Cargo.toml").read_text())
ws = core_toml.get("workspace", {})
ws_version = ws.get("package", {}).get("version")
ws_deps = ws.get("dependencies", {})

def lock_dep(name: str) -> str:
    versions = sorted(names.get(name, []))
    if len(versions) <= 1:
        return name
    spec = ws_deps.get(name)
    req = spec if isinstance(spec, str) else (spec.get("version") if isinstance(spec, dict) else None)
    if req:
        prefix = req.lstrip("^~=<> ").split(",")[0].strip()
        for v in versions:
            if v.startswith(prefix):
                return f"{name} {v}"
    return f"{name} {versions[-1]}"

# Add package blocks for workspace crates the upstream lock lacks.
present = set(names)
added = []
for crate_dir in sorted((core / "crates").iterdir()):
    manifest = crate_dir / "Cargo.toml"
    if not manifest.is_file():
        continue
    data = tomllib.loads(manifest.read_text())
    crate_name = data.get("package", {}).get("name")
    if not crate_name or crate_name in present:
        continue
    if f'path = "vendor/sonora-core/crates/{crate_dir.name}"' not in text:
        continue
    dep_map = {**data.get("dependencies", {}), **data.get("dev-dependencies", {})}
    deps = sorted(lock_dep(d) for d in dep_map)
    block = (
        '[[package]]\n'
        f'name = "{crate_name}"\n'
        f'version = "{ws_version}"\n'
        'dependencies = [\n' + "".join(f' "{d}",\n' for d in deps) + "]\n\n"
    )
    insert_at = next((i for i, b in enumerate(blocks) if (block_name(b) or "") > crate_name), len(blocks))
    blocks.insert(insert_at, block)
    present.add(crate_name)
    added.append(crate_name)

# Every new workspace crate joins its dependents' dependencies arrays.
for crate in added:
    for i, block in enumerate(blocks):
        name = block_name(block) or ""
        manifest = next(
            (p for p in (root / "crates" / name / "Cargo.toml", core / "crates" / name / "Cargo.toml") if p.is_file()),
            None,
        )
        if manifest is None:
            continue
        if crate not in tomllib.loads(manifest.read_text()).get("dependencies", {}):
            continue
        m = re.search(r"dependencies = \[\n(.*?)\]\n", block, re.S)
        if not m:
            continue
        items = [line.strip().rstrip(",").strip('"') for line in m.group(1).splitlines() if line.strip()]
        if crate in items:
            continue
        items.append(crate)
        items.sort()
        new = "dependencies = [\n" + "".join(f' "{d}",\n' for d in items) + "]\n"
        blocks[i] = block[: m.start()] + new + block[m.end():]

lock_path.write_text(preamble + "".join(b if b.startswith("[[package]]") else "[[package]]" + b for b in blocks))
print(f"rewrote {count} sonora-core dependencies; added lock blocks: {', '.join(added) or 'none'}")
