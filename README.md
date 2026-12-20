# muddog-http

A minimal HTTP proxy exposed over a MUDDOG peer-to-peer tunnel. The MUDDOG engine is executed natively on amd64; arm64 images include only the x86-64 QEMU user-mode emulator needed to run the upstream amd64 engine. tinyproxy is installed from Debian Trixie's signed APT repositories for each target architecture.

## Published image

Image: ghcr.io/maurerr/muddog-http:latest

Multi-platform manifest:
- linux/amd64
- linux/arm64

Versioned tags record the exact MUDDOG and Debian tinyproxy package pair, for example:
ghcr.io/maurerr/muddog-http:muddog-2.0.0-tinyproxy-1.11.2-1

## Automated updates

The GitHub Actions workflow checks upstream/package versions daily at 05:17 UTC.

- MUDDOG: selects the highest versioned muddog_*_amd64.deb in the official MUDDOG release directory. When the version changes, the workflow downloads the DEB and calculates its SHA-256.
- tinyproxy: queries the candidate version of the Debian Trixie tinyproxy APT package. The Dockerfile installs that exact version using apt; it does not download or compile tinyproxy source.
- The image is built and pushed for both architectures only when one of those versions changes. A missing latest image is built on the first run. Source changes pushed to main also trigger a build.
- versions.env is committed only after the image push succeeds. If a build fails, the old pins remain in place and the next daily run retries the new version.

The workflow declares contents: write and packages: write for the repository GITHUB_TOKEN. Set the GHCR package visibility to public if the image should be pullable without authentication.

To run a forced build manually, use Actions > Build and publish > Run workflow and enable force.

## Run

Copy .env.example to .env, edit it only when overriding defaults, then start the service:

    docker compose up -d
    docker compose logs -f

The Compose file binds the proxy to host loopback (127.0.0.1:18080) and the Docker bridge gateway (172.17.0.1:18080). It does not publish the proxy on a public interface. Optional Basic Auth is available through PROXY_USER and PROXY_PASS.

## Local image build

The version pins are stored in versions.env. Build a local image for the current host with:

    ./scripts/build-local.sh

For a multi-platform local build, adapt that script to use docker buildx build with --platform linux/amd64,linux/arm64 and --push.

## Runtime notes

- The MUDDOG DEB is x86_64-only. On amd64, it runs natively with no QEMU installed. On arm64, only qemu-x86_64 is copied from Debian's qemu-user package; the other QEMU emulator binaries and package files are discarded. The amd64 compatibility libraries are installed only in the arm64 image.
- tinyproxy is installed natively from Debian's APT repository on each architecture.
- The startup healthcheck runs once, after the first MUDDOG tunnel is connected. Docker periodic healthchecks are disabled; later tunnel reconnections are handled by the entrypoint watchdog.
- The entrypoint installs an nftables egress kill switch for the proxy process and verifies that the observed proxy exit IP differs from the direct host IP.
- The container needs /dev/net/tun and the NET_ADMIN, SETUID, SETGID, and KILL capabilities specified in docker-compose.yml.
