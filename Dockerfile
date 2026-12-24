# syntax=docker/dockerfile:1.7

FROM node:20-bookworm-slim AS web-builder

ARG GVA_COMMIT=a6882210a80bb27e3aa5dff0b4c21aa4afe8988a

RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates git \
    && rm -rf /var/lib/apt/lists/*

RUN git clone https://github.com/flipped-aurora/gin-vue-admin.git /src \
    && cd /src \
    && git checkout --detach "${GVA_COMMIT}"

COPY patches/use-local-svg-sprite.patch /tmp/use-local-svg-sprite.patch
RUN git -C /src apply /tmp/use-local-svg-sprite.patch

WORKDIR /src/web

RUN npm install --no-audit --no-fund \
    && npm run build

FROM golang:1.24-bookworm AS server-builder

ARG GVA_COMMIT=a6882210a80bb27e3aa5dff0b4c21aa4afe8988a

RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates git \
    && rm -rf /var/lib/apt/lists/*

RUN git clone https://github.com/flipped-aurora/gin-vue-admin.git /src \
    && cd /src \
    && git checkout --detach "${GVA_COMMIT}"

WORKDIR /src/server

RUN CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /out/gva-server .

FROM debian:bookworm-slim

ARG CLOUDFLARED_VERSION=2026.12.2
ARG CLOUDFLARED_SHA256=758796d8fdea3c095a6899865e50a7a80b99d12d63a6e0e881ac14dcb1da51c2

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8 \
    TZ=Asia/Shanghai

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates \
        curl \
        jq \
        mariadb-client \
        mariadb-server \
        nginx-light \
        supervisor \
        tini \
        tzdata \
    && rm -rf /var/lib/apt/lists/* \
    && curl -fsSL "https://github.com/cloudflare/cloudflared/releases/download/${CLOUDFLARED_VERSION}/cloudflared-linux-amd64" \
        -o /usr/local/bin/cloudflared \
    && echo "${CLOUDFLARED_SHA256}  /usr/local/bin/cloudflared" | sha256sum -c - \
    && chmod 0755 /usr/local/bin/cloudflared \
    && groupadd --system --gid 10001 gva \
    && useradd --system --uid 10001 --gid gva --home-dir /data/gva --shell /usr/sbin/nologin gva \
    && mkdir -p /data/gva/log /data/gva/resource /data/mysql /run/mysqld /opt/gva \
    && chown -R gva:gva /data/gva \
    && chown mysql:mysql /data/mysql /run/mysqld

COPY --from=web-builder /src/web/dist /usr/share/nginx/html
COPY --from=server-builder /out/gva-server /opt/gva/gva-server
COPY --from=server-builder /src/server/resource /opt/gva/resource
COPY rootfs/ /

RUN chmod 0755 \
        /usr/local/bin/entrypoint.sh \
        /usr/local/bin/run-cloudflared.sh \
    && chmod 0644 /etc/nginx/nginx.conf /etc/nginx/conf.d/gva.conf /etc/supervisor/supervisord.conf /opt/gva/config.yaml

EXPOSE 8080
VOLUME ["/data"]

HEALTHCHECK --interval=30s --timeout=5s --start-period=120s --retries=4 \
    CMD curl -fsS -m 4 -X POST http://127.0.0.1:8080/api/init/checkdb | jq -e '.data.needInit == false' >/dev/null || exit 1

ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/entrypoint.sh"]
