#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck disable=SC1091
source "${ROOT_DIR}/versions.env"

log() {
    printf '[version-check] %s\n' "$*" >&2
}

die() {
    log "ERROR: $*"
    exit 1
}

curl_retry() {
    curl -fsSL --retry 5 --retry-all-errors --connect-timeout 15 "$@"
}

# Find the highest-versioned x86_64 MUDDOG .deb in the official release index.
muddog_index="$(curl_retry --max-time 60 https://mudfish.net/releases/)"
muddog_filename="$(
    printf '%s' "$muddog_index" \
      | grep -oE 'href="muddog_[0-9]+(\.[0-9]+)*_amd64\.deb"' \
      | cut -d '"' -f 2 \
      | sort -V \
      | tail -n 1
)"
[[ -n "$muddog_filename" ]] || die "No MUDDOG amd64 .deb found in https://mudfish.net/releases/"

latest_muddog_version="${muddog_filename#muddog_}"
latest_muddog_version="${latest_muddog_version%_amd64.deb}"
[[ "$latest_muddog_version" =~ ^[0-9]+(\.[0-9]+)+$ ]] \
    || die "Unexpected MUDDOG version string: ${latest_muddog_version}"

muddog_sha256="$MUDDOG_SHA256"
if [[ "$latest_muddog_version" != "$MUDDOG_VERSION" ]]; then
    log "MUDDOG release changed: ${MUDDOG_VERSION} -> ${latest_muddog_version}"
    tmp_deb="$(mktemp)"
    trap 'rm -f "${tmp_deb:-}"' EXIT
    curl_retry --max-time 180 \
      "https://mudfish.net/releases/${muddog_filename}" \
      -o "$tmp_deb"
    muddog_sha256="$(sha256sum "$tmp_deb" | awk '{print $1}')"
fi

# Query Debian Trixie candidates from the signed APT repositories used by the Dockerfile.
package_candidates="$(
    docker run --rm --pull=always debian:trixie-slim sh -ec '
        apt-get update -qq
        for package in tinyproxy microsocks; do
            candidate="$(apt-cache policy "$package" | awk "\$1 == \"Candidate:\" { print \$2 }")"
            [ -n "$candidate" ] && [ "$candidate" != "(none)" ] || exit 1
            printf "%s=%s\n" "$package" "$candidate"
        done
    '
)" || die "Could not resolve tinyproxy/microsocks candidates from Debian Trixie APT repositories"
latest_tinyproxy_package_version="$(awk -F= '$1 == "tinyproxy" {print $2}' <<< "$package_candidates")"
latest_microsocks_package_version="$(awk -F= '$1 == "microsocks" {print $2}' <<< "$package_candidates")"
[[ -n "$latest_tinyproxy_package_version" ]] || die "Missing Debian tinyproxy candidate"
[[ -n "$latest_microsocks_package_version" ]] || die "Missing Debian microsocks candidate"
changed=false
if [[ "$latest_muddog_version" != "$MUDDOG_VERSION" \
   || "$latest_tinyproxy_package_version" != "$TINYPROXY_PACKAGE_VERSION" \
   || "$latest_microsocks_package_version" != "$MICROSOCKS_PACKAGE_VERSION" ]]; then
    changed=true
fi

# Docker image tags cannot use plus or tilde characters.
tinyproxy_tag_version="$(printf '%s' "$latest_tinyproxy_package_version" | sed -E 's/[^A-Za-z0-9_.-]+/-/g')"
microsocks_tag_version="$(printf '%s' "$latest_microsocks_package_version" | sed -E 's/[^A-Za-z0-9_.-]+/-/g')"

log "MUDDOG ${latest_muddog_version}; Debian tinyproxy ${latest_tinyproxy_package_version}; Debian microsocks ${latest_microsocks_package_version}"
log "new upstream/package version detected: ${changed}"

if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
    {
        echo "changed=${changed}"
        echo "muddog_version=${latest_muddog_version}"
        echo "muddog_sha256=${muddog_sha256}"
        echo "tinyproxy_package_version=${latest_tinyproxy_package_version}"
        echo "tinyproxy_tag_version=${tinyproxy_tag_version}"
        echo "microsocks_package_version=${latest_microsocks_package_version}"
        echo "microsocks_tag_version=${microsocks_tag_version}"
    } >> "$GITHUB_OUTPUT"
else
    printf 'changed=%s\nmuddog_version=%s\nmuddog_sha256=%s\ntinyproxy_package_version=%s\ntinyproxy_tag_version=%s\nmicrosocks_package_version=%s\nmicrosocks_tag_version=%s\n' \
      "$changed" "$latest_muddog_version" "$muddog_sha256" \
      "$latest_tinyproxy_package_version" "$tinyproxy_tag_version" \
      "$latest_microsocks_package_version" "$microsocks_tag_version"
fi
