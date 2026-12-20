FROM debian:trixie-slim

ENV DEBIAN_FRONTEND=noninteractive

ARG MUDDOG_VERSION
ARG MUDDOG_SHA256
ARG TINYPROXY_PACKAGE_VERSION

# tinyproxy is installed from Debian's signed APT repository for the target
# architecture. The package version is locked by versions.env and refreshed
# by the daily workflow when Debian publishes a newer candidate.
#
# MUDDOG currently ships only an amd64 engine. On arm64, qemu-x86_64-static
# executes that engine while tinyproxy and the rest of the container remain
# native arm64 packages.
RUN dpkg --add-architecture amd64 \
 && apt-get update \
 && apt-get install -y --no-install-recommends \
      ca-certificates curl iproute2 nftables qemu-user-static \
      tinyproxy=\${TINYPROXY_PACKAGE_VERSION} \
      libc6:amd64 libgcc-s1:amd64 libidn2-0:amd64 libunistring5:amd64 \
 && command -v tinyproxy \
 && apt-get clean \
 && rm -rf /var/lib/apt/lists/*

RUN set -eux; \
    curl -fsSL --retry 5 --retry-all-errors --max-time 180 \
      "https://mudfish.net/releases/muddog_\${MUDDOG_VERSION}_amd64.deb" \
      -o /tmp/muddog.deb; \
    echo "\${MUDDOG_SHA256}  /tmp/muddog.deb" | sha256sum -c -; \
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
      org.opencontainers.image.version="muddog-\${MUDDOG_VERSION}-tinyproxy-debian-\${TINYPROXY_PACKAGE_VERSION}"

EXPOSE 8080

HEALTHCHECK --interval=30s --timeout=15s --start-period=90s --retries=3 \
    CMD ["/usr/local/bin/healthcheck.sh"]

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
