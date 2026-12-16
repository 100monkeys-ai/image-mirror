#!/usr/bin/env bash
# Validate images.yaml: every field present, digest shape, target path
# derived from source, and no two entries sharing a target.
set -euo pipefail

file=${1:-$(cd "$(dirname "$0")/.." && pwd)/images.yaml}

python3 - "$file" << 'PY'
import sys

path = sys.argv[1]
errors = []
MIRROR = "ghcr.io/100monkeys-ai/mirror/"

def fail(msg):
    errors.append(msg)

try:
    text = open(path, encoding="utf-8").read()
except OSError as exc:
    print(f"images.yaml: cannot read {path}: {exc}", file=sys.stderr)
    sys.exit(1)

images = []
current = None
in_used = False

def close():
    global current, in_used
    if current is not None:
        images.append(current)
    current = None
    in_used = False

for lineno, raw in enumerate(text.splitlines(), 1):
    line = raw.split("#", 1)[0].rstrip()
    if not line.strip():
        continue
    if line == "images:":
        continue
    if line.startswith("  - source: "):
        close()
        current = {"source": line.split(": ", 1)[1].strip(), "_line": lineno, "used_by": []}
        in_used = False
        continue
    if current is None:
        fail(f"line {lineno}: expected an image entry, got {raw.strip()!r}")
        continue
    if line.startswith("    digest: "):
        current["digest"] = line.split(": ", 1)[1].strip()
        in_used = False
        continue
    if line.startswith("    target: "):
        current["target"] = line.split(": ", 1)[1].strip()
        in_used = False
        continue
    if line.strip() == "used_by:":
        in_used = True
        continue
    if in_used and line.startswith("      - "):
        current["used_by"].append(line.split("- ", 1)[1].strip())
        continue
    fail(f"line {lineno}: unrecognized {raw.strip()!r}")

close()

if not images:
    fail("images.yaml has no images")

targets = {}
by_source = {}
for image in images:
    where = f"line {image.get('_line', '?')}"
    for field in ("source", "digest", "target", "used_by"):
        if field not in image or image[field] in ("", []):
            fail(f"{where}: missing {field}")
    source = image.get("source", "")
    digest = image.get("digest", "")
    target = image.get("target", "")
    used = image.get("used_by", [])
    if source and ":" not in source:
        fail(f"{where}: source {source} has no tag")
    host_path, _, tag = source.rpartition(":")
    host = host_path.split("/", 1)[0] if host_path else ""
    if host and "." not in host:
        fail(f"{where}: source {source} has no registry host")
    if digest and (not digest.startswith("sha256:") or len(digest) != 7 + 64 or any(c not in "0123456789abcdef" for c in digest[7:])):
        fail(f"{where}: digest {digest} is not sha256 and 64 hex characters")
    if host_path and target:
        tag_target = f"{MIRROR}{source}"
        sha_target = None
        if digest.startswith("sha256:") and len(digest) == 71:
            sha_target = f"{MIRROR}{host_path}:sha256-{digest[7:]}"
        if target != tag_target and target != sha_target:
            fail(f"{where}: target {target} does not match source {source}")
        image["_tag_target"] = target == tag_target
    if not used:
        fail(f"{where}: used_by is empty")
    for item in used:
        repo, sep, rel = item.partition(":")
        named = rel.endswith((".yml", ".yaml", ".sh", "Dockerfile")) or "/" in rel
        if not sep or not repo or not rel or not named:
            fail(f"{where}: used_by {item!r} is not repo:path")
    if target:
        if target in targets:
            fail(f"{where}: duplicate target {target} (also line {targets[target]})")
        else:
            targets[target] = image.get("_line")
    if source:
        by_source.setdefault(source, []).append(image)

for source, group in by_source.items():
    owners = [g for g in group if g.get("_tag_target")]
    if len(owners) != 1:
        lines = ", ".join(str(g.get("_line")) for g in group)
        fail(f"source {source}: expected one target carrying the upstream tag, found {len(owners)} (lines {lines})")
    digests = [g.get("digest") for g in group]
    if len(digests) != len(set(digests)):
        fail(f"source {source}: duplicate digest")

if errors:
    print(f"{path}: {len(errors)} error(s)", file=sys.stderr)
    for err in errors:
        print(err, file=sys.stderr)
    sys.exit(1)

print(f"{path}: {len(images)} images ok")
PY
