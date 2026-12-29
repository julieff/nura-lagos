#!/usr/bin/env bash
# Run a command in the build image, repo mounted at /src, as the current user.
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
docker image inspect lagos-build >/dev/null 2>&1 ||
    docker build -t lagos-build "$repo/tools" >&2
exec docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp \
    -v "$repo:/src" -w /src lagos-build "$@"
