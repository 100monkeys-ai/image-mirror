#!/usr/bin/env bash
# Copy every images.yaml entry by digest to its ghcr.io target.
# One image failing does not stop the others. The process exits 1
# after the rest, listing the failures.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
file=${1:-"$root/images.yaml"}
# shellcheck source=check-images.sh
"$root/scripts/check-images.sh" "$file"

if ! command -v skopeo >/dev/null 2>&1; then
  echo "skopeo is not installed" >&2
  exit 1
fi

: "${GITHUB_TOKEN:?GITHUB_TOKEN is required to push to ghcr.io}"
actor=${GITHUB_ACTOR:-100monkeys-ai}
echo "$GITHUB_TOKEN" | skopeo login ghcr.io -u "$actor" --password-stdin >/dev/null

mapfile -t records < <(python3 - "$file" << 'PY'
import sys
text = open(sys.argv[1], encoding="utf-8").read()
current = None
rows = []

def close():
    global current
    if current:
        rows.append(current)
    current = None

for raw in text.splitlines():
    line = raw.split("#", 1)[0].rstrip()
    if not line.strip() or line == "images:":
        continue
    if line.startswith("  - source: "):
        close()
        current = {"source": line.split(": ", 1)[1].strip()}
        continue
    if current is None:
        continue
    if line.startswith("    digest: "):
        current["digest"] = line.split(": ", 1)[1].strip()
    elif line.startswith("    target: "):
        current["target"] = line.split(": ", 1)[1].strip()
close()
for row in rows:
    host_path = row["source"].rsplit(":", 1)[0]
    print("\t".join([row["source"], row["digest"], row["target"], host_path]))
PY
)

failed=()

digest_of() {
  local ref=$1 tmp
  tmp=$(mktemp)
  if ! skopeo inspect --raw "docker://${ref}" >"$tmp" 2>/dev/null; then
    rm -f "$tmp"
    return 1
  fi
  skopeo manifest-digest "$tmp"
  rm -f "$tmp"
}

copy_retry() {
  local src=$1 dest=$2 attempt
  for attempt in 1 2 3 4 5; do
    if skopeo copy --all "docker://${src}" "docker://${dest}"; then
      return 0
    fi
    echo "copy attempt ${attempt}/5 failed: ${src} -> ${dest}" >&2
    if [[ "$attempt" -lt 5 ]]; then
      sleep $((2 ** attempt))
    fi
  done
  return 1
}

publish() {
  # Container registry packages do not inherit visibility. See README.
  local target=$1 name encoded
  name=${target#ghcr.io/100monkeys-ai/}
  name=${name%:*}
  encoded=$(python3 -c 'import urllib.parse,sys; print(urllib.parse.quote(sys.argv[1], safe=""))' "$name")
  local attempt
  for attempt in 1 2 3 4 5; do
    if gh api --method PUT -H "Accept: application/vnd.github+json" \
      "/orgs/100monkeys-ai/packages/container/${encoded}/visibility" \
      -f visibility=public >/dev/null; then
      return 0
    fi
    echo "visibility attempt ${attempt}/5 failed for ${name}" >&2
    if [[ "$attempt" -lt 5 ]]; then
      sleep $((2 ** attempt))
    fi
  done
  return 1
}

for record in "${records[@]}"; do
  IFS=$'\t' read -r source digest target host_path <<<"$record"
  src="${host_path}@${digest}"
  echo "== ${source} ${digest}"
  have=""
  if have=$(digest_of "$target"); then
    if [[ "$have" == "$digest" ]]; then
      echo "skip: ${target} already ${digest}"
    else
      echo "retarget: ${target} holds ${have}, copying ${digest}"
      if ! copy_retry "$src" "$target"; then
        failed+=("${source} ${digest} (copy)")
        continue
      fi
    fi
  else
    if ! copy_retry "$src" "$target"; then
      failed+=("${source} ${digest} (copy)")
      continue
    fi
  fi

  sha_tag="${host_path}:sha256-${digest#sha256:}"
  sha_target="ghcr.io/100monkeys-ai/mirror/${sha_tag}"
  if [[ "$sha_target" != "$target" ]]; then
    have_sha=""
    if have_sha=$(digest_of "$sha_target"); then
      if [[ "$have_sha" != "$digest" ]]; then
        if ! copy_retry "$src" "$sha_target"; then
          failed+=("${source} ${digest} (sha tag)")
          continue
        fi
      fi
    else
      if ! copy_retry "$src" "$sha_target"; then
        failed+=("${source} ${digest} (sha tag)")
        continue
      fi
    fi
  fi

  got=$(digest_of "$target" || true)
  if [[ "$got" != "$digest" ]]; then
    echo "verify failed: ${target} is ${got:-missing}, expected ${digest}" >&2
    failed+=("${source} ${digest} (verify ${got:-missing})")
    continue
  fi
  if ! publish "$target"; then
    failed+=("${source} ${digest} (visibility)")
    continue
  fi
  echo "ok: ${target}"
done

if [[ ${#failed[@]} -gt 0 ]]; then
  echo "FAILED ${#failed[@]} image(s):" >&2
  printf '  %s\n' "${failed[@]}" >&2
  exit 1
fi
echo "mirrored ${#records[@]} images"
