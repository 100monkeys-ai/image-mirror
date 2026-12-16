#!/usr/bin/env bash
# Red/green for scripts/check-images.sh. A bad fixture must fail.
# The repository's images.yaml must pass.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
check=$root/scripts/check-images.sh
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

cat >"$tmp/bad-digest.yaml" << 'EOF'
images:
  - source: docker.io/library/alpine:3.20
    digest: sha256:not-a-digest
    target: ghcr.io/100monkeys-ai/mirror/docker.io/library/alpine:3.20
    used_by:
      - example:Dockerfile
EOF

cat >"$tmp/bad-target.yaml" << 'EOF'
images:
  - source: docker.io/library/alpine:3.20
    digest: sha256:d9e853e87e55526f6b2917df91a2115c36dd7c696a35be12163d44e6e2a4b6bc
    target: ghcr.io/100monkeys-ai/mirror/docker.io/library/alpine:3.21
    used_by:
      - example:Dockerfile
EOF

cat >"$tmp/bad-duplicate.yaml" << 'EOF'
images:
  - source: docker.io/library/alpine:3.20
    digest: sha256:d9e853e87e55526f6b2917df91a2115c36dd7c696a35be12163d44e6e2a4b6bc
    target: ghcr.io/100monkeys-ai/mirror/docker.io/library/alpine:3.20
    used_by:
      - example:Dockerfile
  - source: docker.io/library/busybox:1.36
    digest: sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
    target: ghcr.io/100monkeys-ai/mirror/docker.io/library/alpine:3.20
    used_by:
      - example:Dockerfile
EOF

cat >"$tmp/bad-missing.yaml" << 'EOF'
images:
  - source: docker.io/library/alpine:3.20
    target: ghcr.io/100monkeys-ai/mirror/docker.io/library/alpine:3.20
    used_by:
      - example:Dockerfile
EOF

red() {
  local name=$1
  if "$check" "$tmp/$name" >/tmp/check-red.out 2>/tmp/check-red.err; then
    echo "RED FAILED: $name was accepted" >&2
    exit 1
  fi
  echo "red: $name rejected"
}

red bad-digest.yaml
red bad-target.yaml
red bad-duplicate.yaml
red bad-missing.yaml

if ! "$check" "$root/images.yaml"; then
  echo "GREEN FAILED: images.yaml was rejected" >&2
  exit 1
fi
echo "green: images.yaml accepted"
