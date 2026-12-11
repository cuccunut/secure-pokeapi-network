# -----------------------------------------------------------------------------
# pokeapi-data (internal-srv, 10.0.2.4): storage of the Pokedex documents.
# HTTPS with mutual TLS: only the broker may call it. Tokens are verified
# against pokeapi-auth through its internal REST endpoint.
# -----------------------------------------------------------------------------
ARG PREFIX=netsec-lab4
FROM ${PREFIX}/pyservice

ENV NODE_GATEWAY=10.0.2.2 \
    POKEAPI_SERVICE=pokeapi-data \
    POKEAPI_REQUIRE_CLIENT_CERT=1 \
    GUNICORN_WORKERS=1

COPY images/pokeapi-data/rootfs/ /
COPY secrets/nodes/pokeapi-data/tls/ /etc/pokeapi/tls/
COPY secrets/nodes/pokeapi-data/ssh/ /etc/ssh/

RUN python3 -m compileall -q /opt/pokeapi/app \
 && harden-permissions \
 && aide-baseline
