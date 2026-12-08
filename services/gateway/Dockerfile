# Public gateway: the official Caddy image, pinned by digest, plus our Caddyfile.
# No plugins: the stock build has everything needed (h2c, header rules, log filters).
FROM caddy:2.11.9-alpine@sha256:003a97808e781aa9f7e75cc2f43d34d461099031faf5e20faefb9f61126836f0

COPY Caddyfile /etc/caddy/Caddyfile
RUN caddy fmt --diff /etc/caddy/Caddyfile \
 && ZITADEL_UPSTREAM=zitadel:8080 LOGIN_UPSTREAM=login:3000 caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile

# Port 8080 needs no privileges; admin API and certificate storage are disabled.
ENV XDG_DATA_HOME=/tmp/caddy XDG_CONFIG_HOME=/tmp/caddy
USER 65534:65534
EXPOSE 8080
