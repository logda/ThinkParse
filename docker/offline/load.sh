#!/bin/sh
# Load the ThinkParse offline bundle into the local Docker daemon and print
# the next steps. Run from the extracted bundle directory: ./load.sh
set -eu

cd "$(dirname "$0")"
[ -f images.tar ] || { echo "images.tar not found; run this from the extracted bundle" >&2; exit 1; }

if command -v sha256sum >/dev/null 2>&1; then
	SHA256="sha256sum"
else
	SHA256="shasum -a 256"
fi

echo "Verifying images.tar ..."
$SHA256 -c images.sha256

echo "Loading images (this can take a while) ..."
docker load -i images.tar

echo
echo "Loaded images:"
for img in $(sed -n 's/^image=\([^ ]*\) .*/\1/p' MANIFEST.txt); do
	docker image inspect "$img" >/dev/null 2>&1 || {
		echo "missing after load: $img" >&2; exit 1; }
	echo "  $img  $(docker image inspect --format '{{.Id}}' "$img" | cut -c8-19)"
done

# Values the target .env must match; the Makefile's ENGINE overrides
# COMPOSE_PROFILES from .env, so pass it on the command line too.
PROFILES=$(sed -n 's/^compose_profiles=//p' MANIFEST.txt)
MINERU_VERSION=$(sed -n 's/^mineru_version=//p' MANIFEST.txt)

cat <<EOF

Next steps:
  1. cp .env.example .env
     (COMPOSE_PROFILES and MINERU_GPU_TIER are already set for this bundle.)
  2. Edit .env: set POSTGRES_PASSWORD; review ports, concurrency and API keys.
EOF
[ "$MINERU_VERSION" = 4.0.10 ] || echo "     Add MINERU_VERSION=$MINERU_VERSION (the bundle was not built on 4.0.10)."
case "$PROFILES" in
	*gpu*) cat <<EOF
     GPU profile: the host needs the NVIDIA driver and NVIDIA Container Toolkit.
     Two GPUs: set COMPOSE_PROFILES=gpu,gpu1 and MINERU_BASE_URLS, see .env.
EOF
	;;
esac
cat <<EOF
  3. make compose-up-offline ENGINE=$PROFILES
     (or without make: docker compose --env-file .env -f docker/docker-compose.yml up -d --no-build --pull never)
  4. make compose-ps / compose-logs
EOF
