#!/bin/sh
# Tag LOCAL_IMAGE (already built by make docker-build-*) as IMAGE:<tag> for every
# tag in IMAGE_TAGS and push it to the CNB Docker registry. Called from .cnb.yml
# after the build step; the `services: docker` login covers the push.
set -eu
: "${LOCAL_IMAGE:?}" "${IMAGE:?}" "${IMAGE_TAGS:?}"
for tag in $IMAGE_TAGS; do
    docker tag "$LOCAL_IMAGE" "$IMAGE:$tag"
    docker push "$IMAGE:$tag"
done
echo "pushed $IMAGE: $IMAGE_TAGS"
