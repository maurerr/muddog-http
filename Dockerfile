# syntax=docker/dockerfile:1

# Build tinyproxy from its upstream release tarball for the target architecture.
# BuildKit builds this stage for each target platform (linux/amd64 and linux/arm64).
FROM debian:trixie-slim AS tinyproxy-build

ARG TINYPROXY_TAG
ARG TINYPROXY_VERSION
ARG TINYPROXY_SHA256

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      build-essential ca-certificates curl \
 && rm -rf /var/lib/apt/lists/*

WORKDIR /tmp/tinyproxy

RUN set -eux; \
    curl -fsSL --retry 5 --retry-all-errors \
      "https://github.com/tinyproxy/tinyproxy/releases/download/${TINYPROXY_TAG}/tinyproxy-${TINYPROXY_VERSION}.tar.gz" \
      -o /tmp/tinyproxy.tar.gz; \
    echo "${TINYPROXY_SHA256}  /tmp/tinyproxy.tar.gz" | sha256sum -c -; \
    tar -xzf /tmp/tinyproxy.tar.gz --strip-components=1 -C /tmp/tinyproxy; \
    ./configure --prefix=/usr/local --sysconfdir=/etc --localstatedir=/var; \
    make -j"$(nproc)"; \
    make install; \
    test -x /usr/local/bin/tinyproxy; \
    rm -f /tmp/tinyproxy.tar.gz

FROM debian:trixie-slim

ENV DEBIAN_FRONTEND=noninteractive

# MUDDOG currently ships an x86_64 Linux engine only. The arm64 image uses
# qemu-x86_64-static to execute that engine; tinyproxy itself is native.
RUN dpkg --add-architecture amd64 \
 && apt-get update \
 && apt-get install -y --no-install-recommends \
      ca-certificates curl iproute2 nftables qemu-user-static \
      libc6:amd64 libgcc-s1:amd64 libidn2-0:amd64 libunistring5:amd64 \
 && apt-get clean \
 && rm -rf /var/lib/apt/lists/*

ARG MUDDOG_VERSION
ARG MUDDOG_SHA256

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

COPY --from=tinyproxy-build /usr/local/bin/tinyproxy /usr/local/bin/tinyproxy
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

ARG TINYPROXY_VERSION
LABEL org.opencontainers.image.title="muddog-http" \
      org.opencontainers.image.description="HTTP proxy over a MUDDOG tunnel" \
      org.opencontainers.image.source="https://github.com/maurerr/muddog-http" \
      org.opencontainers.image.version="muddog-${MUDDOG_VERSION}-tinyproxy-${TINYPROXY_VERSION}"

EXPOSE 8080

HEALTHCHECK --interval=30s --timeout=15s --start-period=90s --retries=3 \
    CMD ["/usr/local/bin/healthcheck.sh"]

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
