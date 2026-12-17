#!/usr/bin/env bash
# Red/green for scripts/check-visibility.sh, with a stub gh on PATH.
# A public package passes. A private or internal package fails, and so
# does one the API will not answer for, each named in the output.
# The check only reads: a write to the API fails the test.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
check=$root/scripts/check-visibility.sh
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

mkdir -p "$tmp/bin"
cat >"$tmp/bin/gh" << 'STUB'
#!/usr/bin/env bash
# Answers GET /orgs/100monkeys-ai/packages/container/<name> from
# $STUB_DIR/<name>.json; refuses anything else.
echo "$*" >>"$STUB_DIR/calls"
for arg in "$@"; do
  case "$arg" in
    PUT|POST|PATCH|DELETE|--method=PUT|--method=POST|--method=PATCH|--method=DELETE|-X)
      echo "stub gh: write refused: $*" >&2; exit 9 ;;
  esac
done
path=""
for arg in "$@"; do
  case "$arg" in /orgs/*) path=$arg ;; esac
done
name=${path#/orgs/100monkeys-ai/packages/container/}
file="$STUB_DIR/${name}.json"
if [[ -z "$path" || ! -f "$file" ]]; then
  echo "gh: Not Found (HTTP 404)" >&2
  exit 1
fi
cat "$file"
STUB
chmod +x "$tmp/bin/gh"
export STUB_DIR=$tmp PATH="$tmp/bin:$PATH"

# Package names are encoded: slashes become %2F.
pkg() { printf '{"name":"%s","visibility":"%s"}\n' "$1" "$2" >"$tmp/$(python3 -c 'import urllib.parse,sys;print(urllib.parse.quote(sys.argv[1],safe=""))' "$1").json"; }

pkg mirror/public.ecr.aws/docker/library/alpine public
pkg mirror/docker.io/library/postgres private
pkg mirror/quay.io/example/thing internal

public=ghcr.io/100monkeys-ai/mirror/public.ecr.aws/docker/library/alpine:3.20
private=ghcr.io/100monkeys-ai/mirror/docker.io/library/postgres:15-alpine
internal=ghcr.io/100monkeys-ai/mirror/quay.io/example/thing:1
missing=ghcr.io/100monkeys-ai/mirror/docker.io/library/nothing:1

if ! "$check" "$public" >"$tmp/out" 2>&1; then
  cat "$tmp/out" >&2
  echo "GREEN FAILED: a public package was refused" >&2
  exit 1
fi
echo "green: public package accepted"

red() {
  local want=$1
  shift
  if "$check" "$@" >"$tmp/out" 2>&1; then
    echo "RED FAILED: $* accepted" >&2
    exit 1
  fi
  if ! grep -qF "$want" "$tmp/out"; then
    cat "$tmp/out" >&2
    echo "RED FAILED: the refusal does not name $want" >&2
    exit 1
  fi
  echo "red: $want refused and named"
}

red "mirror/docker.io/library/postgres is private" "$private"
red "mirror/quay.io/example/thing is internal" "$internal"
red "mirror/docker.io/library/nothing" "$missing"
# One bad package among good ones still fails, and names only the bad one.
red "mirror/docker.io/library/postgres is private" "$public" "$private"
if grep -qF "library/alpine is" "$tmp/out"; then
  echo "RED FAILED: the public package was named as a failure" >&2
  exit 1
fi

if grep -qE "visibility" "$tmp/calls" && grep -qE "(PUT|--method)" "$tmp/calls"; then
  echo "FAILED: the check wrote to the API" >&2
  exit 1
fi
echo "green: the check only reads"
