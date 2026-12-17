#!/usr/bin/env bash
# Check that each ghcr.io/100monkeys-ai target's package is public, so a
# host or runner can pull it with no credentials. It only reads:
# GET /orgs/100monkeys-ai/packages/container/<name>, the name being the
# path under ghcr.io/100monkeys-ai/ with slashes encoded. Exits 1 naming
# every package that is not public or that the API will not answer for.
set -euo pipefail

if [[ $# -eq 0 ]]; then
  echo "usage: check-visibility.sh <ghcr.io/100monkeys-ai/...:tag>..." >&2
  exit 2
fi

pause=${VISIBILITY_RETRY_SLEEP:-2}
bad=()
for target in "$@"; do
  name=${target#ghcr.io/100monkeys-ai/}
  name=${name%%@*}
  name=${name%:*}
  encoded=$(python3 -c 'import urllib.parse,sys; print(urllib.parse.quote(sys.argv[1], safe=""))' "$name")
  visibility=""
  for attempt in 1 2 3; do
    if body=$(gh api -H "Accept: application/vnd.github+json" \
      "/orgs/100monkeys-ai/packages/container/${encoded}" 2>/dev/null) &&
      visibility=$(python3 -c 'import json,sys; print(json.load(sys.stdin)["visibility"])' <<<"$body" 2>/dev/null) &&
      [[ -n "$visibility" ]]; then
      break
    fi
    visibility=""
    if [[ "$attempt" -lt 3 ]]; then
      sleep $((pause * attempt))
    fi
  done
  if [[ -z "$visibility" ]]; then
    bad+=("${name} could not be read from the packages API")
  elif [[ "$visibility" != "public" ]]; then
    bad+=("${name} is ${visibility}, not public")
  else
    echo "public: ${name}"
  fi
done

if [[ ${#bad[@]} -gt 0 ]]; then
  echo "NOT PUBLIC ${#bad[@]} package(s); set each to public in the package's settings:" >&2
  printf '  %s\n' "${bad[@]}" >&2
  exit 1
fi
