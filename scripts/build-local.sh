#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck disable=SC1091
source "${ROOT_DIR}/versions.env"

IMAGE="${IMAGE:-muddog-http:latest}"
docker build \
  --build-arg "MUDDOG_VERSION=${MUDDOG_VERSION}" \
  --build-arg "MUDDOG_SHA256=${MUDDOG_SHA256}" \
  --build-arg "TINYPROXY_PACKAGE_VERSION=${TINYPROXY_PACKAGE_VERSION}" \
  --build-arg "MICROSOCKS_PACKAGE_VERSION=${MICROSOCKS_PACKAGE_VERSION}" \
  -t "${IMAGE}" \
  "${ROOT_DIR}"
