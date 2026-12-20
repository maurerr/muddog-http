#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck disable=SC1091
source "${ROOT_DIR}/versions.env"

IMAGE="${IMAGE:-muddog-http:latest}"
docker build \
  --build-arg "MUDDOG_VERSION=${MUDDOG_VERSION}" \
  --build-arg "MUDDOG_SHA256=${MUDDOG_SHA256}" \
  --build-arg "TINYPROXY_TAG=${TINYPROXY_TAG}" \
  --build-arg "TINYPROXY_VERSION=${TINYPROXY_VERSION}" \
  --build-arg "TINYPROXY_SHA256=${TINYPROXY_SHA256}" \
  -t "${IMAGE}" \
  "${ROOT_DIR}"
