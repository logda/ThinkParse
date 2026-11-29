#!/bin/sh
# Build the ThinkParse offline delivery bundle. Run through `make offline-bundle`
# so the image tags and ENGINE match docker/docker-compose.yml.
#
# Usage: bundle.sh --version VER [--skip-build] [--dry-run] [--compress gz|none]
# Env:   ENGINE (cpu | gpu | gpu,gpu1 | ""), MINERU_VERSION, MINERU_GPU_TIER,
#        CONTROL_IMAGE, MCP_IMAGE, POSTGRES_IMAGE, DOCKER_PLATFORM (e.g. linux/amd64,
#        empty = host arch; set when the target host differs from the build machine),
#        DIST_DIR (stage dir + images.tar; default <repo>/dist),
#        ARCHIVE_DIR (final tar.gz dir; default DIST_DIR; may be on another disk),
#        OFFLINE_PRUNE_IMAGES=1 (drop the BuildKit cache before docker save and
#        the bundled images right after it; for throwaway CI hosts only)
#
# Bundle layout (the compose-relative paths match the repo so the copied
# Makefile's compose-* targets work unchanged on the target host):
#   thinkparse-offline-<ver>-<engine>/
#     images.tar, images.sha256, MANIFEST.txt, load.sh, README.zh.md
#     Makefile, .env.example, docker/docker-compose.yml
set -eu

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
DIST_DIR=${DIST_DIR:-$ROOT/dist}
ARCHIVE_DIR=${ARCHIVE_DIR:-$DIST_DIR}
OFFLINE_PRUNE_IMAGES=${OFFLINE_PRUNE_IMAGES:-0}

ENGINE=${ENGINE-gpu}
MINERU_VERSION=${MINERU_VERSION:-4.0.10}
MINERU_GPU_TIER=${MINERU_GPU_TIER:-standard}
CONTROL_IMAGE=${CONTROL_IMAGE:-thinkparse-control:2.0}
MCP_IMAGE=${MCP_IMAGE:-thinkparse-mcp:0.1.0}
POSTGRES_IMAGE=${POSTGRES_IMAGE:-postgres:16}
DOCKER_PLATFORM=${DOCKER_PLATFORM-}
# Architecture a bundled image must report: linux/amd64/v2 -> amd64.
TARGET_ARCH=${DOCKER_PLATFORM#*/}; TARGET_ARCH=${TARGET_ARCH%%/*}
PULL_FLAGS=
[ -z "$DOCKER_PLATFORM" ] || PULL_FLAGS="--platform $DOCKER_PLATFORM"

# An image is usable only when it exists and was built for TARGET_ARCH. The
# same tag may already be present in the host architecture (built natively
# before); that copy must not be saved into a bundle for another machine.
image_arch() { docker image inspect --format '{{.Architecture}}' "$1" 2>/dev/null; }
image_present() {
	docker image inspect "$1" >/dev/null 2>&1 || return 1
	[ -z "$TARGET_ARCH" ] || [ "$(image_arch "$1")" = "$TARGET_ARCH" ]
}

VERSION=
COMPRESS=gz
SKIP_BUILD=0
DRY_RUN=0

usage() {
	echo "usage: $0 --version VER [--skip-build] [--dry-run] [--compress gz|none]" >&2
	exit 2
}

while [ $# -gt 0 ]; do
	case "$1" in
		--version) [ $# -ge 2 ] || usage; VERSION=$2; shift 2 ;;
		--version=*) VERSION=${1#--version=}; shift ;;
		--skip-build) SKIP_BUILD=1; shift ;;
		--dry-run) DRY_RUN=1; shift ;;
		--compress) [ $# -ge 2 ] || usage; COMPRESS=$2; shift 2 ;;
		--compress=*) COMPRESS=${1#--compress=}; shift ;;
		*) usage ;;
	esac
done
[ -n "$VERSION" ] || usage
case "$COMPRESS" in gz|none) ;; *) echo "unsupported --compress $COMPRESS" >&2; exit 2 ;; esac

# Every bundle carries the control plane, the MCP server and Postgres.
# Only the MinerU engine image depends on ENGINE; the gpu profile also
# carries MINERU_GPU_TIER in its tag.
IMAGES="$CONTROL_IMAGE $MCP_IMAGE $POSTGRES_IMAGE"
BUILD_TARGETS=
case "$ENGINE" in
	"") LABEL=external ;;
	cpu) LABEL=cpu
		IMAGES="$IMAGES thinkparse-mineru:$MINERU_VERSION-cpu"
		BUILD_TARGETS=docker-build-mineru-cpu ;;
	gpu*) LABEL="gpu-$MINERU_GPU_TIER"
		IMAGES="$IMAGES thinkparse-mineru:$MINERU_VERSION-gpu-$MINERU_GPU_TIER"
		BUILD_TARGETS=docker-build-mineru-gpu ;;
	*) echo "unsupported ENGINE=$ENGINE (use cpu, gpu, gpu,gpu1 or empty)" >&2; exit 2 ;;
esac

NAME="thinkparse-offline-$VERSION-$LABEL"
STAGE="$DIST_DIR/$NAME"
ARCHIVE="$ARCHIVE_DIR/$NAME.tar"
[ "$COMPRESS" = gz ] && ARCHIVE="$ARCHIVE.gz"

echo "Bundle : $ARCHIVE"
echo "Engine : ENGINE='$ENGINE' MINERU_GPU_TIER=$MINERU_GPU_TIER MINERU_VERSION=$MINERU_VERSION"
echo "Platform: ${DOCKER_PLATFORM:-native}"
echo "Images :"
for img in $IMAGES; do echo "         $img"; done

if [ "$DRY_RUN" -eq 1 ]; then
	echo "Dry run: nothing built or written."
	exit 0
fi

command -v docker >/dev/null 2>&1 || { echo "docker not found" >&2; exit 1; }

if [ "$SKIP_BUILD" -eq 0 ]; then
	make -C "$ROOT" docker-build-control docker-build-mcp $BUILD_TARGETS \
		CONTROL_IMAGE=$CONTROL_IMAGE MCP_IMAGE=$MCP_IMAGE \
		MINERU_VERSION=$MINERU_VERSION MINERU_GPU_TIER=$MINERU_GPU_TIER \
		DOCKER_PLATFORM=$DOCKER_PLATFORM
	# BuildKit keeps its own copy of the layer blobs next to the image store.
	# On a throwaway CI host that copy is dead weight once the images are
	# tagged; dropping it here takes a large chunk off the save's disk peak.
	if [ "$OFFLINE_PRUNE_IMAGES" -eq 1 ]; then docker builder prune -af >/dev/null; fi
fi
# docker pull --platform retags a same-tag image of the other architecture.
image_present "$POSTGRES_IMAGE" || docker pull $PULL_FLAGS "$POSTGRES_IMAGE"

for img in $IMAGES; do
	docker image inspect "$img" >/dev/null 2>&1 || {
		echo "missing image $img (build it first, or drop --skip-build)" >&2; exit 1; }
	image_present "$img" || {
		echo "image $img is $(image_arch "$img"), bundle needs $TARGET_ARCH" \
			"(rebuild with DOCKER_PLATFORM=$DOCKER_PLATFORM)" >&2; exit 1; }
done

rm -rf "$STAGE"
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/docker" "$ARCHIVE_DIR"

echo "Saving images (this can take a while) ..."
docker save -o "$STAGE/images.tar" $IMAGES

cp "$ROOT/docker/docker-compose.yml" "$STAGE/docker/"
cp "$ROOT/Makefile" "$STAGE/"
cp "$ROOT/docker/offline/load.sh" "$STAGE/load.sh"
chmod +x "$STAGE/load.sh"

# Pre-fill the engine lines so the target .env matches the bundled image tags.
sed \
	-e "s|^COMPOSE_PROFILES=.*|COMPOSE_PROFILES=$ENGINE|" \
	-e "s|^MINERU_GPU_TIER=.*|MINERU_GPU_TIER=$MINERU_GPU_TIER|" \
	"$ROOT/.env.example" > "$STAGE/.env.example"

MANIFEST_IMAGES=
IMAGE_TABLE="| 镜像 | digest | 大小 |
|---|---|---|
"
for img in $IMAGES; do
	set -- $(docker image inspect --format '{{.Id}} {{.Size}}' "$img")
	MANIFEST_IMAGES="${MANIFEST_IMAGES}image=$img digest=$1 size=$2
"
	IMAGE_TABLE="${IMAGE_TABLE}| \`$img\` | \`${1#sha256:}\` | $(( $2 / 1048576 )) MB |
"
done

GIT_COMMIT=$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || echo unknown)
{
	echo "version=$VERSION"
	echo "date=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
	echo "git_commit=$GIT_COMMIT"
	echo "compose_profiles=$ENGINE"
	echo "mineru_gpu_tier=$MINERU_GPU_TIER"
	echo "mineru_version=$MINERU_VERSION"
	echo "compress=$COMPRESS"
	echo "platform=${DOCKER_PLATFORM:-native}"
	printf '%s' "$MANIFEST_IMAGES"
} > "$STAGE/MANIFEST.txt"

# awk instead of sed: the image table is multi-line, which sed cannot take
# from a shell variable. Values arrive through the environment (BSD awk
# rejects newlines in -v) and subst() avoids gsub's special meaning of "&".
OFFLINE_VERSION="$VERSION" OFFLINE_LABEL="$LABEL" OFFLINE_IMAGES="$IMAGE_TABLE" awk '
	function subst(s, pat, rep,   n, a, out, i) {
		n = split(s, a, pat); out = a[1]
		for (i = 2; i <= n; i++) out = out rep a[i]
		return out
	}
	{
		line = $0
		line = subst(line, "@VERSION@", ENVIRON["OFFLINE_VERSION"])
		line = subst(line, "@LABEL@", ENVIRON["OFFLINE_LABEL"])
		line = subst(line, "@IMAGES@", ENVIRON["OFFLINE_IMAGES"])
		print line
	}' "$ROOT/docker/offline/README.zh.md" > "$STAGE/README.zh.md"

# Every docker image inspect is done by now; on a CI host the images are no
# longer needed once saved, and freeing them halves the disk peak before packing.
if [ "$OFFLINE_PRUNE_IMAGES" -eq 1 ]; then
	echo "Removing bundled images from the local store (OFFLINE_PRUNE_IMAGES=1) ..."
	docker image rm -f $IMAGES >/dev/null
fi

if command -v sha256sum >/dev/null 2>&1; then
	(cd "$STAGE" && sha256sum images.tar > images.sha256)
else
	(cd "$STAGE" && shasum -a 256 images.tar > images.sha256)
fi

echo "Packing $ARCHIVE ..."
# pigz keeps the .tar.gz format and cuts minutes off multi-GB bundles
# (--use-compress-program is understood by both GNU tar and bsdtar).
if command -v pigz >/dev/null 2>&1; then GZIP="--use-compress-program=pigz"; else GZIP="-z"; fi
case "$COMPRESS" in
	gz) tar $GZIP -cf "$ARCHIVE" -C "$DIST_DIR" "$NAME" ;;
	none) tar -cf "$ARCHIVE" -C "$DIST_DIR" "$NAME" ;;
esac

echo "Done   : $ARCHIVE ($(du -h "$ARCHIVE" | cut -f1))"
echo "Next   : copy it to the target host, extract, run ./load.sh, then 'make compose-up-offline ENGINE=$ENGINE'"
