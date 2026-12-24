# Gin-Vue-Admin on Altare with Cloudflare Tunnel

This image packages the pinned Gin-Vue-Admin v2.9.2-stable release, MariaDB,
Nginx and `cloudflared` in one Altare Docker app.

The Altare public app domain is removed. The origin only accepts traffic that
reaches it through Cloudflare Tunnel. Cloudflare Access is the first identity
gate; the ordinary Gin-Vue-Admin login and authorization remain enabled.

The build removes the upstream `vite-auto-import-svg` dependency, whose
registry package was unpublished, and uses a small local SVG symbol registry
instead. This avoids fetching a removed dependency from a stale mirror.

Configuration and database state are stored under `/data`. The first start
creates the database, initializes the administrator and persists a random JWT
signing key. Healthy access owners, the database password and the tunnel token
are supplied only through encrypted Altare environment variables.

The bundled Gin-Vue-Admin source is BSL-1.1 licensed. A test or evaluation
deployment must retain its copyright and license notices. Production or
commercial use requires checking the upstream terms.
