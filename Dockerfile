# Runs a released drip binary; nothing is compiled here. See docs/recipes/fly-deploy.md.
#
# The base must be Debian 13 (trixie) or later: the release binary needs glibc 2.38, and
# Debian 12 (bookworm) has 2.36. SQLite is linked in, so libc and libm are all it loads.

FROM debian:trixie-slim AS fetch
ARG DRIP_VERSION=0.10.8
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl
WORKDIR /fetch
RUN set -eu; \
    name="drip-v${DRIP_VERSION}-linux-x86_64"; \
    base="https://github.com/escherize/drip/releases/download/v${DRIP_VERSION}"; \
    curl -fsSL --proto '=https' --retry 3 -O "${base}/${name}.tar.gz" -O "${base}/SHA256SUMS.txt"; \
    awk -v f="${name}.tar.gz" '$2 == f' SHA256SUMS.txt > want.txt; \
    test "$(wc -l < want.txt)" -eq 1; \
    sha256sum --check --strict want.txt; \
    tar -xzf "${name}.tar.gz" --no-same-owner "${name}/drip"; \
    install -m 0755 "${name}/drip" /usr/local/bin/drip; \
    drip --version

FROM debian:trixie-slim
# The roots are for GitHub sign-in, the only outbound call the server makes.
COPY --from=fetch /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/ca-certificates.crt
COPY --from=fetch /usr/local/bin/drip /usr/local/bin/drip
# The uid is fixed because the runbook gives the uploaded database to it by number.
RUN useradd --uid 10001 --user-group --no-create-home --home-dir /data --shell /usr/sbin/nologin drip \
 && install -d -o drip -g drip -m 0700 /data
USER drip
WORKDIR /data
VOLUME /data
EXPOSE 4747
CMD ["drip", "up", "--host", "0.0.0.0", "--port", "4747", "--db", "/data/drip.db"]
