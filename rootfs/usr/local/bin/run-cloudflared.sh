#!/bin/bash
set -euo pipefail

if [[ -z "${TUNNEL_TOKEN:-}" ]]; then
    echo "TUNNEL_TOKEN is not set; Cloudflare Tunnel is disabled." >&2
    exec sleep infinity
fi

exec /usr/local/bin/cloudflared tunnel --no-autoupdate run
