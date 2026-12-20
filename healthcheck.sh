#!/usr/bin/env bash
set -Eeuo pipefail

STATUS_FILE=/tmp/muddog-status.json
DIRECT_IP_FILE=/tmp/direct-ip
HTTP_PORT="${HTTP_PORT:-8080}"
SOCKS_ENABLED="${SOCKS_ENABLED:-true}"
SOCKS_PORT="${SOCKS_PORT:-1080}"
CHECK_URLS="${CHECK_URLS:-https://api.ipify.org https://ifconfig.me/ip https://icanhazip.com}"

# 1. Current (non-stale) engine status must be "connected".
[[ -f "$STATUS_FILE" ]] || exit 1
phase="$(sed -n 's/.*"phase":"\([^"]*\)".*/\1/p' "$STATUS_FILE" 2>/dev/null || true)"
[[ "$phase" == "connected" ]] || exit 1

# 2. Proxy must actually route IPv4 HTTP traffic through the tunnel.
if [[ -n "${PROXY_USER:-}" && -n "${PROXY_PASS:-}" ]]; then
    proxy_url="http://${PROXY_USER}:${PROXY_PASS}@127.0.0.1:${HTTP_PORT}"
else
    proxy_url="http://127.0.0.1:${HTTP_PORT}"
fi

direct_ip=""
[[ -f "$DIRECT_IP_FILE" ]] && direct_ip="$(tr -d '[:space:]' < "$DIRECT_IP_FILE" 2>/dev/null || true)"

for url in $CHECK_URLS; do
    ip="$(curl -4 -fsS --max-time 8 --proxy "$proxy_url" "$url" 2>/dev/null | tr -d '[:space:]' || true)"
    if [[ "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
        # 3. Exit IP must never match the host's direct IP.
        if [[ -n "$direct_ip" && "$ip" == "$direct_ip" ]]; then
            exit 1
        fi
        http_ok=1
        break
    fi
done

[[ "${http_ok:-0}" == "1" ]] || exit 1

if [[ "${SOCKS_ENABLED,,}" == "true" ]]; then
    socks_ok=0
    for url in $CHECK_URLS; do
        ip="$(curl -4 -fsS --max-time 8 --socks5-hostname "127.0.0.1:${SOCKS_PORT}" "$url" 2>/dev/null | tr -d '[:space:]' || true)"
        if [[ "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
            [[ -z "$direct_ip" || "$ip" != "$direct_ip" ]] || exit 1
            socks_ok=1
            break
        fi
    done
    [[ "$socks_ok" == "1" ]] || exit 1
fi

exit 0
