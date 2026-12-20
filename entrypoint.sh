#!/usr/bin/env bash
set -Eeuo pipefail

ENGINE=/opt/muddog/usr/bin/muddog-engine
ENGINE_FIFO=/tmp/engine.fifo
STATUS_FILE=/tmp/muddog-status.json
DIRECT_IP_FILE=/tmp/direct-ip
EXIT_IP_FILE=/tmp/exit-ip
EXIT_COUNTRY_FILE=/tmp/exit-country
PROXY_CONF=/tmp/tinyproxy.conf
PROXY_PID_FILE=/tmp/tinyproxy.pid
SOCKS_PID_FILE=/tmp/microsocks.pid
PROXY_UID=65534
SOCKS_PORT=1080

ENGINE_PID=""
READER_PID=""
PROXY_PID=""
SOCKS_PID=""
DIRECT_IP=""
SHUTTING_DOWN=0

log() {
    printf '[muddog %s] %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >&2
}

interruptible_sleep() {
    local secs="$1"
    sleep "$secs" &
    wait $! 2>/dev/null || true
}

is_ipv4() {
    [[ "$1" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]
}

kill_graceful() {
    local pid="$1" grace="${2:-5}" i
    [[ -n "$pid" ]] || return 0
    kill -0 "$pid" 2>/dev/null || return 0
    kill -TERM "$pid" 2>/dev/null || true
    for i in $(seq 1 "$grace"); do
        kill -0 "$pid" 2>/dev/null || break
        sleep 1
    done
    kill -KILL "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
}

stop_engine() {
    kill_graceful "$ENGINE_PID" 5
    ENGINE_PID=""
    kill_graceful "$READER_PID" 2
    READER_PID=""
    rm -f "$ENGINE_FIFO" "$STATUS_FILE" "$EXIT_IP_FILE" "$EXIT_COUNTRY_FILE"
}

stop_proxy() {
    local file_pid=""
    [[ -f "$PROXY_PID_FILE" ]] && file_pid="$(cat "$PROXY_PID_FILE" 2>/dev/null || true)"
    kill_graceful "$file_pid" 3
    if [[ -n "$PROXY_PID" && "$PROXY_PID" != "$file_pid" ]]; then
        kill_graceful "$PROXY_PID" 3
    fi
    PROXY_PID=""
    rm -f "$PROXY_PID_FILE"
}

stop_socks_proxy() {
    local file_pid=""
    [[ -f "$SOCKS_PID_FILE" ]] && file_pid="$(cat "$SOCKS_PID_FILE" 2>/dev/null || true)"
    kill_graceful "$file_pid" 3
    SOCKS_PID=""
    rm -f "$SOCKS_PID_FILE"
}

cleanup() {
    if [[ "$SHUTTING_DOWN" == "1" ]]; then
        return 0
    fi
    SHUTTING_DOWN=1
    log "shutting down"
    stop_engine
    stop_proxy
    stop_socks_proxy
}

on_signal() {
    cleanup
    exit 0
}
trap on_signal INT TERM
trap cleanup EXIT

validate_socks_config() {
    case "${SOCKS_ENABLED,,}" in
        true|1|yes) SOCKS_ENABLED=true ;;
        false|0|no|"") SOCKS_ENABLED=false ;;
        *) log "ERROR: SOCKS_ENABLED must be true or false"; return 1 ;;
    esac
}

configure_dns() {
    local d
    if ! grep -qE '^\s*nameserver\s+(127\.|169\.254\.)' /etc/resolv.conf 2>/dev/null \
       && grep -qE '^\s*nameserver\s+[0-9]+\.' /etc/resolv.conf 2>/dev/null; then
        log "using mounted /etc/resolv.conf ($(awk '/^nameserver/{printf "%s ", $2}' /etc/resolv.conf))"
        return 0
    fi
    if [[ -w /etc/resolv.conf ]]; then
        : > /etc/resolv.conf
        for d in $DNS_SERVERS; do
            printf 'nameserver %s\n' "$d" >> /etc/resolv.conf
        done
        # No eth0 bypass routes: once muddog0 is up, DNS traverses the tunnel too.
        log "configured DNS resolvers: ${DNS_SERVERS}"
    else
        log "ERROR: /etc/resolv.conf is read-only and contains unusable resolver ($(cat /etc/resolv.conf))"
        return 1
    fi
}

detect_direct_ip() {
    local url ip
    for url in $CHECK_URLS; do
        ip="$(curl -4 -fsS --max-time 8 "$url" 2>/dev/null | tr -d '[:space:]' || true)"
        if is_ipv4 "$ip"; then
            DIRECT_IP="$ip"
            printf '%s\n' "$DIRECT_IP" > "$DIRECT_IP_FILE"
            log "direct host IP: ${DIRECT_IP} (will never be allowed to leak via proxy)"
            return 0
        fi
    done
    log "WARN: could not detect direct IP at startup; nftables kill switch still enforces muddog* egress"
    : > "$DIRECT_IP_FILE"
}

# Kernel-level kill switch for tinyproxy (running as nobody / uid 65534):
#  - replies to accepted client sockets are allowed (ct state established,related)
#  - new outbound connections are allowed ONLY over IPv4 via muddog* TUN
#  - everything else (eth0 direct, IPv6, loopback, Docker bridge, 169.254.169.254)
#    is rejected immediately (fail-closed, zero leak, SSRF-safe).
install_killswitch() {
    nft -f - <<EOF
flush ruleset
table inet killswitch {
  chain output {
    type filter hook output priority 0; policy accept;
    meta skuid ${PROXY_UID} ct state established,related accept
    meta skuid ${PROXY_UID} ip daddr { 127.0.0.0/8, 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16, 100.64.0.0/10 } counter reject
    meta skuid ${PROXY_UID} meta nfproto ipv4 oifname "muddog*" accept
    meta skuid ${PROXY_UID} counter reject
  }
}
EOF
    log "installed nftables kill switch for proxy uid=${PROXY_UID}"
}

socks_proxy_alive() {
    [[ "$SOCKS_ENABLED" == "true" ]] || return 0
    local hex_port file_pid=""
    [[ -f "$SOCKS_PID_FILE" ]] && file_pid="$(cat "$SOCKS_PID_FILE" 2>/dev/null || true)"
    [[ -n "$file_pid" ]] && kill -0 "$file_pid" 2>/dev/null || return 1
    printf -v hex_port "%04X" "$SOCKS_PORT"
    awk -v p=":${hex_port}" '$4 == "0A" && index($2, p) { found=1 } END { exit !found }' /proc/net/tcp /proc/net/tcp6 2>/dev/null
}

proxy_alive() {
    local hex_port file_pid=""
    [[ -f "$PROXY_PID_FILE" ]] && file_pid="$(cat "$PROXY_PID_FILE" 2>/dev/null || true)"
    [[ -n "$file_pid" ]] && kill -0 "$file_pid" 2>/dev/null || return 1
    printf -v hex_port '%04X' "$HTTP_PORT"
    awk -v p=":${hex_port}" '$4 == "0A" && index($2, p) { found=1 } END { exit !found }' /proc/net/tcp /proc/net/tcp6 2>/dev/null
}

write_proxy_config() {
    local cidr
    {
        printf 'User nobody\n'
        printf 'Group nogroup\n'
        printf 'Port %s\n' "$HTTP_PORT"
        printf 'Listen 0.0.0.0\n'
        for cidr in $ALLOW_CIDR; do
            printf 'Allow %s\n' "$cidr"
        done
        if [[ -n "${PROXY_USER:-}" && -n "${PROXY_PASS:-}" ]]; then
            printf 'BasicAuth %s %s\n' "$PROXY_USER" "$PROXY_PASS"
        fi
        printf 'Timeout %s\n' "$PROXY_TIMEOUT"
        printf 'MaxClients %s\n' "$PROXY_MAX_CLIENTS"
        printf 'DisableViaHeader Yes\n'
        printf 'Syslog Off\n'
        printf 'LogLevel %s\n' "$PROXY_LOG_LEVEL"
        printf 'PidFile "%s"\n' "$PROXY_PID_FILE"
    } > "$PROXY_CONF"
    chmod 0640 "$PROXY_CONF"
}

start_proxy() {
    local i
    stop_proxy
    write_proxy_config
    tinyproxy -d -c "$PROXY_CONF" &
    PROXY_PID=$!
    for i in $(seq 1 20); do
        if proxy_alive; then
            local auth_note="no-auth"
            [[ -n "${PROXY_USER:-}" && -n "${PROXY_PASS:-}" ]] && auth_note="basic-auth"
            log "HTTP proxy ready on 0.0.0.0:${HTTP_PORT} (${auth_note}, allow: ${ALLOW_CIDR})"
            return 0
        fi
        if ! kill -0 "$PROXY_PID" 2>/dev/null; then
            log "ERROR: tinyproxy exited while starting"
            return 1
        fi
        sleep 0.5
    done
    log "ERROR: tinyproxy failed to bind port ${HTTP_PORT}"
    return 1
}

start_socks_proxy() {
    local i
    [[ "$SOCKS_ENABLED" == "true" ]] || return 0
    stop_socks_proxy
    start-stop-daemon --start --quiet --background --make-pidfile \
        --pidfile "$SOCKS_PID_FILE" --chuid nobody:nogroup \
        --exec /usr/bin/microsocks -- -i 0.0.0.0 -p "$SOCKS_PORT"
    SOCKS_PID="$(cat "$SOCKS_PID_FILE" 2>/dev/null || true)"
    for i in $(seq 1 20); do
        if socks_proxy_alive; then
            log "SOCKS5 TCP proxy ready on 0.0.0.0:${SOCKS_PORT} (no authentication)"
            return 0
        fi
        if [[ -n "$SOCKS_PID" ]] && ! kill -0 "$SOCKS_PID" 2>/dev/null; then
            log "ERROR: microsocks exited while starting"
            return 1
        fi
        sleep 0.5
    done
    log "ERROR: microsocks failed to bind port ${SOCKS_PORT}"
    return 1
}

proxy_curl_auth_args() {
    if [[ -n "${PROXY_USER:-}" && -n "${PROXY_PASS:-}" ]]; then
        printf '%s' "http://${PROXY_USER}:${PROXY_PASS}@127.0.0.1:${HTTP_PORT}"
    else
        printf '%s' "http://127.0.0.1:${HTTP_PORT}"
    fi
}

verify_exit_ip() {
    local proxy_url url ip
    proxy_url="$(proxy_curl_auth_args)"
    for url in $CHECK_URLS; do
        ip="$(curl -4 -fsS --max-time 10 --proxy "$proxy_url" "$url" 2>/dev/null | tr -d '[:space:]' || true)"
        if is_ipv4 "$ip"; then
            if [[ -n "$DIRECT_IP" && "$ip" == "$DIRECT_IP" ]]; then
                log "CRITICAL: exit IP ${ip} matches direct IP! rejecting"
                return 1
            fi
            printf '%s\n' "$ip"
            return 0
        fi
    done
    return 1
}

# Consumes muddog-engine's 1Hz JSON status stream into a single atomic file so
# tmpfs never fills up and status is never stale. Logs only transitions & non-JSON lines.
engine_log_reader() {
    local line prev_key="" phase peer key
    while IFS= read -r line; do
        if [[ "$line" == '{"phase":'* ]]; then
            printf '%s\n' "$line" > "${STATUS_FILE}.tmp"
            mv -f "${STATUS_FILE}.tmp" "$STATUS_FILE"
            phase="$(printf '%s' "$line" | sed -n 's/.*"phase":"\([^"]*\)".*/\1/p')"
            peer="$(printf '%s' "$line" | sed -n 's/.*"peer":\("[^"]*"\|null\).*/\1/p')"
            key="${phase}|${peer}"
            if [[ "$key" != "$prev_key" ]]; then
                log "engine phase=${phase} peer=${peer}"
                prev_key="$key"
            fi
        else
            log "engine: ${line}"
        fi
    done
}

current_phase() {
    [[ -f "$STATUS_FILE" ]] || return 1
    sed -n 's/.*"phase":"\([^"]*\)".*/\1/p' "$STATUS_FILE" 2>/dev/null || true
}

start_engine() {
    local cc="$1" i phase exit_ip
    stop_engine
    mkfifo "$ENGINE_FIFO"
    engine_log_reader < "$ENGINE_FIFO" &
    READER_PID=$!

    case "$(dpkg --print-architecture)" in
        amd64)
            "$ENGINE" --client --country "$cc" >"$ENGINE_FIFO" 2>&1 &
            ;;
        arm64)
            qemu-x86_64 -L / "$ENGINE" --client --country "$cc" >"$ENGINE_FIFO" 2>&1 &
            ;;
        *)
            log "ERROR: unsupported architecture: $(dpkg --print-architecture)"
            return 1
            ;;
    esac
    ENGINE_PID=$!

    for i in $(seq 1 "$CONNECT_WAIT"); do
        if ! kill -0 "$ENGINE_PID" 2>/dev/null; then
            log "engine exited during connect attempt for ${cc}"
            return 1
        fi
        phase="$(current_phase || true)"
        if [[ "$phase" == "connected" ]]; then
            # Give routes a moment to settle, then verify real HTTP egress through the peer.
            sleep 1
            if exit_ip="$(verify_exit_ip)"; then
                printf '%s\n' "$exit_ip" > "$EXIT_IP_FILE"
                printf '%s\n' "$cc" > "$EXIT_COUNTRY_FILE"
                log "verified residential tunnel via ${cc} (exit IP: ${exit_ip})"
                return 0
            fi
            log "peer in ${cc} connected ICE but failed HTTP egress verification; switching"
            return 1
        fi
        sleep 1
    done
    log "no working peer for ${cc} within ${CONNECT_WAIT}s"
    return 1
}

build_country_list() {
    local offset="$1"
    local -a base=()
    if [[ "$COUNTRY" == "WE" || -z "$COUNTRY" ]]; then
        read -ra base <<< "$WE_COUNTRIES"
        if [[ "${SHUFFLE_COUNTRIES,,}" == "true" ]]; then
            mapfile -t COUNTRIES < <(printf '%s\n' "${base[@]}" | shuf)
            return
        fi
    else
        base=("$COUNTRY")
    fi

    local n="${#base[@]}" idx i
    COUNTRIES=()
    for ((i = 0; i < n; i++)); do
        idx=$(( (offset + i) % n ))
        COUNTRIES+=("${base[$idx]}")
    done
}

validate_socks_config
configure_dns
detect_direct_ip
install_killswitch
start_proxy
start_socks_proxy

STARTUP_HEALTHCHECK_DONE=0
ROTATION=0
while [[ "$SHUTTING_DOWN" == "0" ]]; do
    if ! proxy_alive; then
        log "proxy socket down, restarting tinyproxy"
        start_proxy
    fi
    if ! socks_proxy_alive; then
        log "SOCKS5 socket down, restarting microsocks"
        start_socks_proxy
    fi

    build_country_list "$ROTATION"
    connected=0
    for cc in "${COUNTRIES[@]}"; do
        [[ "$SHUTTING_DOWN" == "0" ]] || break
        log "attempting country ${cc}"
        if start_engine "$cc"; then
            if [[ "$STARTUP_HEALTHCHECK_DONE" == "0" ]]; then
                log "running one-time startup healthcheck"
                if ! /usr/local/bin/healthcheck.sh; then
                    log "ERROR: startup healthcheck failed"
                    exit 1
                fi
                log "startup healthcheck passed"
                STARTUP_HEALTHCHECK_DONE=1
            fi
            connected=1
            break
        fi
        stop_engine
        sleep 1
    done

    if [[ "$connected" == "1" ]]; then
        fails=0
        while [[ "$SHUTTING_DOWN" == "0" ]]; do
            interruptible_sleep "$WATCHDOG_INTERVAL"
            [[ "$SHUTTING_DOWN" == "0" ]] || break

            if ! proxy_alive; then
                log "watchdog: proxy socket down, restarting tinyproxy"
                start_proxy || true
            fi
            if ! socks_proxy_alive; then
                log "watchdog: SOCKS5 socket down, restarting microsocks"
                start_socks_proxy || true
            fi

            if ! kill -0 "$ENGINE_PID" 2>/dev/null; then
                log "watchdog: engine process exited"
                break
            fi

            phase="$(current_phase || true)"
            if [[ "$phase" != "connected" ]]; then
                log "watchdog: engine phase is '${phase}' (not connected)"
                fails=$((fails + 1))
            elif exit_ip="$(verify_exit_ip)"; then
                fails=0
                printf '%s\n' "$exit_ip" > "$EXIT_IP_FILE"
            else
                fails=$((fails + 1))
                log "watchdog: egress check failed (${fails}/${WATCHDOG_MAX_FAILS})"
            fi

            if (( fails >= WATCHDOG_MAX_FAILS )); then
                log "watchdog: tunnel unhealthy after ${fails} consecutive failures; failing over"
                break
            fi
        done

        stop_engine
        ROTATION=$((ROTATION + 1))
    else
        log "no peer connected across (${COUNTRIES[*]}); retrying in ${RETRY_DELAY}s"
    fi

    [[ "$SHUTTING_DOWN" == "0" ]] || break
    interruptible_sleep "$RETRY_DELAY"
done
