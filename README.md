# image-mirror

Digest-pinned mirrors of every third-party container image 100monkeys-ai builds from, tests with, or runs. CI and production pull them from `ghcr.io/100monkeys-ai/mirror/*` and from nowhere else.

Jeshua, 2026-12-16: "Let's mirror everything in our GitHub registry until we build our own package manager." That package manager is ADR-163, AEGIS's native artifact registry. This repository is the stand-in until ADR-163 exists. When it does, the same inventory moves there and this registry is retired.

Docker Hub refuses anonymous pulls from GitHub-hosted runners, and `public.ecr.aws` answers them with 429. The fleet already pins third-party images by digest on public ECR, Quay, and ghcr. This repository copies those digests, all architectures, into a registry the hosts and the runners can pull anonymously.

## What gets copied

`images.yaml` is the inventory. Each entry has:

- `source`, the upstream registry reference with its tag
- `digest`, the manifest that is copied. Where the upstream pin is a multi-arch index, this is that index, so the digest does not change when a repo switches to the mirror
- `target`, `ghcr.io/100monkeys-ai/mirror/<registry-host>/<path>:<tag>`
- `used_by`, the `repo:path` list of the files that pull it

When one tag is pinned at two digests, one entry keeps `:<tag>` and the other is `:<sha256-hex>`. Both digests are copied. A pull by digest works for either. The tag names the digest production, or the runtime registry, pins today.

Our own images are not here: `ghcr.io/100monkeys-ai/aegis-*`, `nuclear-notes/*`, `aegis-pgbouncer`, `aegis-git`, `caddy-cloudflare`.

## How a repo refers to a mirror

```
ghcr.io/100monkeys-ai/mirror/<registry-host>/<path>@sha256:<digest>
```

The digest is the same digest the repo pins today. Example: `public.ecr.aws/docker/library/postgres:15-alpine@sha256:d8b7ec83…` becomes `ghcr.io/100monkeys-ai/mirror/public.ecr.aws/docker/library/postgres@sha256:d8b7ec83…`.

After that switch, each repo's base-image guard allows only `ghcr.io/100monkeys-ai/`. A `docker.io` reference, a `public.ecr.aws` reference, and a short name all fail the guard.

## Adding an image

1. Resolve the upstream multi-arch index digest (the manifest list), or keep the digest a repo already pins.
2. Add an entry to `images.yaml`. `source` includes the tag. `target` is `ghcr.io/100monkeys-ai/mirror/` plus that source. `used_by` names every file that pulls it.
3. Open a pull request. `scripts/check-images.sh` refuses a missing field, a digest that is not `sha256:` and 64 hex characters, a target that does not match the source, or a duplicate target.
4. After merge, the mirror workflow copies it. Do not run that workflow by hand to publish a one-off; the push to `main` runs it.

The weekly run recopies the digests already listed. It does not follow a tag that moved. A moved tag is a new digest and a new entry.

## The workflow

`.github/workflows/mirror.yml` runs on a push to `main` that changes `images.yaml`, on `workflow_dispatch`, and every Monday. It logs in to ghcr.io with `GITHUB_TOKEN` (`packages: write`, `contents: read`) and pulls each source anonymously.

`skopeo copy --all` copies the manifest and every architecture, which preserves the digest. The copy is tagged both `:<tag>` and `:sha256-<digest>`. An image whose target already holds that digest is skipped. After the copy, the target's manifest digest is checked against `digest`.

A source that refuses the runner (Docker Hub and public ECR both do, intermittently) is retried five times with exponential backoff. One image failing does not stop the others. The job fails at the end and lists every failure.

## Visibility

ghcr.io is the Container registry. It uses granular permissions, not repository-scoped packages, so a package pushed from this public repository does not become public just because the repository is public.

GitHub's documentation ("Configuring a package's access control and visibility") says a package linked to a repository inherits the repository's access permissions but not its visibility. The documented way to link before the first publish is the image label `org.opencontainers.image.source=https://github.com/100monkeys-ai/image-mirror`. Adding that label rewrites the image config, which changes the digest. This mirror copies the upstream manifest unchanged, so the workflow does not add the label.

Anonymous pulls need the package's own visibility set to public. After each copy, the workflow calls `PUT /orgs/100monkeys-ai/packages/container/<name>/visibility` with `{"visibility":"public"}`. The package name is the path under `ghcr.io/100monkeys-ai/`, with slashes encoded. A public Container registry package can be pulled without logging in. That is the property hosts and runners need.
