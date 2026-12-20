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

# GitHub's latest endpoint excludes drafts and prereleases.
github_headers=(-H "Accept: application/vnd.github+json" -H "X-GitHub-Api-Version: 2022-11-28")
if [[ -n "${GITHUB_TOKEN:-}" ]]; then
    github_headers+=(-H "Authorization: Bearer ${GITHUB_TOKEN}")
fi
tinyproxy_release="$(curl_retry "${github_headers[@]}" \
    https://api.github.com/repos/tinyproxy/tinyproxy/releases/latest)"
latest_tinyproxy_tag="$(jq -er '.tag_name' <<< "$tinyproxy_release")"
latest_tinyproxy_version="${latest_tinyproxy_tag#v}"
[[ "$latest_tinyproxy_version" =~ ^[0-9]+(\.[0-9]+)+$ ]] \
    || die "Unexpected tinyproxy version/tag: ${latest_tinyproxy_tag}"

tinyproxy_sha256="$TINYPROXY_SHA256"
if [[ "$latest_tinyproxy_tag" != "$TINYPROXY_TAG" ]]; then
    asset_name="tinyproxy-${latest_tinyproxy_version}.tar.gz"
    digest="$(
        jq -er --arg name "$asset_name" \
          '.assets[] | select(.name == $name) | .digest | select(startswith("sha256:"))' \
          <<< "$tinyproxy_release"
    )" || die "No published SHA-256 asset digest for ${asset_name}"
    tinyproxy_sha256="${digest#sha256:}"
    log "tinyproxy release changed: ${TINYPROXY_TAG} -> ${latest_tinyproxy_tag}"
fi

changed=false
if [[ "$latest_muddog_version" != "$MUDDOG_VERSION" \
   || "$latest_tinyproxy_tag" != "$TINYPROXY_TAG" ]]; then
    changed=true
fi

log "MUDDOG ${latest_muddog_version}; tinyproxy ${latest_tinyproxy_version}"
log "new upstream release detected: ${changed}"

if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
    {
        echo "changed=${changed}"
        echo "muddog_version=${latest_muddog_version}"
        echo "muddog_sha256=${muddog_sha256}"
        echo "tinyproxy_tag=${latest_tinyproxy_tag}"
        echo "tinyproxy_version=${latest_tinyproxy_version}"
        echo "tinyproxy_sha256=${tinyproxy_sha256}"
    } >> "$GITHUB_OUTPUT"
else
    printf 'changed=%s\nmuddog_version=%s\nmuddog_sha256=%s\ntinyproxy_tag=%s\ntinyproxy_version=%s\ntinyproxy_sha256=%s\n' \
      "$changed" "$latest_muddog_version" "$muddog_sha256" \
      "$latest_tinyproxy_tag" "$latest_tinyproxy_version" "$tinyproxy_sha256"
fi
