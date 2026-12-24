# Gin-Vue-Admin on Altare with Cloudflare Tunnel

This image packages the pinned Gin-Vue-Admin v2.9.2-stable release, MariaDB,
Nginx and `cloudflared` in one Altare Docker app.

The Altare public app domain is removed. The origin only accepts traffic that
reaches it through Cloudflare Tunnel. Cloudflare Access is the first identity
gate; the ordinary Gin-Vue-Admin login and authorization remain enabled.

Configuration and database state are stored under `/data`. The first start
creates the database, initializes the administrator and persists a random JWT
signing key. Healthy access owners, the database password and the tunnel token
are supplied only through encrypted Altare environment variables.

The bundled Gin-Vue-Admin source is BSL-1.1 licensed. A test or evaluation
deployment must retain its copyright and license notices. Production or
commercial use requires checking the upstream terms.
