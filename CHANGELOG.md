# Changelog

## 2.2.0

- MCP server (`mcp/`) exposing `parse_document`, `get_result` (paginated across markdown, middle_json and images), `list_tiers`, `get_job`, `cancel_job`, `submit_batch`, `get_batch`. stdio and HTTP transports; HTTP takes trusted-proxy header or static-token identity. Local path allowlist with symlink and magic-number checks, SSRF guard for URL sources, `healthz` / `readyz` / `metrics`, JSONL logs.
- Offline delivery: `make offline-bundle ENGINE=gpu-standard|gpu-basic|cpu|external` packs the images, compose file and docs into `dist/thinkparse-offline-<version>-<engine>.tar.gz`. `docker/offline/load.sh` installs it on an air-gapped host and `make compose-up-offline` starts the stack without any build or pull.
- Bundles build in CI: a `v*` tag runs `.github/workflows/offline-bundle.yml`, which builds the four bundle types in parallel on `ubuntu-24.04`, splits each archive under the 2GB asset cap, and attaches parts, checksums, MANIFEST and build log to a draft Release. `workflow_dispatch` rebuilds one type into the same Release.
- Root setuptools discovery pins to `control*`, so the presence of `mcp/` no longer breaks flat-layout builds.

## 2.1.0

- Reconciler stays up when MinerU is unreachable, drops a connection, or returns a partial body. Those tasks wait and resume after the engine recovers. `THINKPARSE_MAX_ATTEMPTS` does not fail that wait. Cancelling a task still completes locally if the upstream cannot be reached.

## 2.0.1

- Reconciler admits every free MinerU slot in one cycle. Polling and submission run in parallel, bounded by `THINKPARSE_SLOTS` and a 32-thread cap.
- A claim records its target MinerU URL before submission, so one address cannot take another address's slots.
- Chinese deployment guide, security and operations notes. Dependabot configuration removed.

## 2.0.0

Enterprise document parsing system rebuilt for MinerU 4.0 and durable orchestration.

- Persistent jobs in PostgreSQL; sources and artifacts on a local directory, or external S3 when several hosts share them
- Gateway + reconciler (no Celery / Redis task bus)
- Multi-GPU and distributed-friendly deploy modes: `gpu`, `cpu`, `external`
- Public `/api/v1` (async tasks) and `/api/v2` (uploads, jobs, files, tiers, stats, batches)
- MinerU 4.0 adapter with stable projection for `content_list` / `middle_json`
- Optional Docling adapter for `.xml` / `.tex` / `.eml`

Earlier 1.x releases remain on the `1.x` branch and git tags through `v1.4.3`.
