# -----------------------------------------------------------------------------
# pokeapi-auth (internal-srv, 10.0.2.3): users, passwords and access tokens.
# HTTPS with mutual TLS: only the broker and pokeapi-data may call it.
# -----------------------------------------------------------------------------
ARG PREFIX=netsec-lab4
FROM ${PREFIX}/pyservice

ENV NODE_GATEWAY=10.0.2.2 \
    POKEAPI_SERVICE=pokeapi-auth \
    POKEAPI_REQUIRE_CLIENT_CERT=1 \
    GUNICORN_WORKERS=1

COPY images/pokeapi-auth/rootfs/ /
COPY secrets/nodes/pokeapi-auth/tls/ /etc/pokeapi/tls/
COPY secrets/nodes/pokeapi-auth/ssh/ /etc/ssh/

RUN python3 -m compileall -q /opt/pokeapi/app \
 && harden-permissions \
 && aide-baseline
