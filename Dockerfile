FROM debian:trixie-slim

ENV DEBIAN_FRONTEND=noninteractive

ARG TARGETARCH
ARG MUDDOG_VERSION
ARG MUDDOG_SHA256
ARG TINYPROXY_PACKAGE_VERSION
ARG MICROSOCKS_PACKAGE_VERSION

# Keep the amd64 image native and lean. Only arm64 needs an x86-64 userspace
# emulator because MUDDOG currently ships an amd64 engine only.
#
# tinyproxy and runtime utilities are native Debian packages on both targets.
# On arm64, extract only qemu-x86_64 from Debian's qemu-user package:
# installing qemu-user itself would retain emulators for every supported ISA.
RUN set -eux; \
    if [ "$TARGETARCH" = "arm64" ]; then \
        dpkg --add-architecture amd64; \
    fi; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
        ca-certificates curl iproute2 nftables \
        tinyproxy="${TINYPROXY_PACKAGE_VERSION}" microsocks="${MICROSOCKS_PACKAGE_VERSION}"; \
    if [ "$TARGETARCH" = "arm64" ]; then \
        apt-get install -y --no-install-recommends \
            libc6:amd64 libgcc-s1:amd64 libidn2-0:amd64 libunistring5:amd64; \
        mkdir -p /tmp/qemu; \
        cd /tmp/qemu; \
        apt-get download qemu-user:arm64; \
        dpkg-deb -x qemu-user_*_arm64.deb unpacked; \
        install -m 0755 unpacked/usr/bin/qemu-x86_64 /usr/local/bin/qemu-x86_64; \
        cd /; \
        rm -rf /tmp/qemu; \
    elif [ "$TARGETARCH" = "amd64" ]; then \
        apt-get install -y --no-install-recommends libgcc-s1 libidn2-0 libunistring5; \
    else \
        echo "Unsupported image architecture: $TARGETARCH" >&2; \
        exit 1; \
    fi; \
    command -v tinyproxy; \
    command -v microsocks; \
    command -v start-stop-daemon; \
    if [ "$TARGETARCH" = "amd64" ]; then \
        ! command -v qemu-x86_64; \
    else \
        test -x /usr/local/bin/qemu-x86_64; \
    fi; \
    apt-get clean; \
    rm -rf /var/lib/apt/lists/*

RUN set -eux; \
    curl -fsSL --retry 5 --retry-all-errors --max-time 180 \
      "https://mudfish.net/releases/muddog_${MUDDOG_VERSION}_amd64.deb" \
      -o /tmp/muddog.deb; \
    echo "${MUDDOG_SHA256}  /tmp/muddog.deb" | sha256sum -c -; \
    dpkg-deb -x /tmp/muddog.deb /opt/muddog; \
    test -x /opt/muddog/usr/bin/muddog-engine; \
    rm -f /tmp/muddog.deb; \
    rm -rf /opt/muddog/usr/bin/muddog-desktop \
           /opt/muddog/usr/share \
           /opt/muddog/usr/lib/systemd; \
    chmod 0755 /opt/muddog/usr/bin/muddog-engine

COPY entrypoint.sh /usr/local/bin/entrypoint.sh
COPY healthcheck.sh /usr/local/bin/healthcheck.sh

RUN chmod 0755 /usr/local/bin/entrypoint.sh /usr/local/bin/healthcheck.sh

ENV COUNTRY="WE" \
    WE_COUNTRIES="DE FR NL BE AT CH GB IE LU" \
    SHUFFLE_COUNTRIES="false" \
    CONNECT_WAIT="45" \
    RETRY_DELAY="10" \
    WATCHDOG_INTERVAL="30" \
    WATCHDOG_MAX_FAILS="3" \
    HTTP_PORT="8080" \
    SOCKS_ENABLED="true" \
    SOCKS_PORT="1080" \
    PROXY_TIMEOUT="120" \
    PROXY_MAX_CLIENTS="200" \
    PROXY_LOG_LEVEL="Warning" \
    PROXY_USER="" \
    PROXY_PASS="" \
    ALLOW_CIDR="127.0.0.0/8 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16" \
    DNS_SERVERS="1.1.1.1 8.8.8.8 9.9.9.9" \
    CHECK_URLS="https://api.ipify.org https://ifconfig.me/ip https://icanhazip.com"

LABEL org.opencontainers.image.title="muddog-http" \
      org.opencontainers.image.description="HTTP proxy over a MUDDOG tunnel" \
      org.opencontainers.image.source="https://github.com/maurerr/muddog-http" \
      org.opencontainers.image.version="muddog-${MUDDOG_VERSION}-tinyproxy-debian-${TINYPROXY_PACKAGE_VERSION}-microsocks-debian-${MICROSOCKS_PACKAGE_VERSION}"

EXPOSE 8080 1080


ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
