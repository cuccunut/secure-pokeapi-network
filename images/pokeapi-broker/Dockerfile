# -----------------------------------------------------------------------------
# pokeapi-broker (dmz, 10.0.1.4): public HTTPS entry point of the API.
# Reachable from the outside through the router (DNAT of port 5000).
# fail2ban bans the clients that accumulate failed logins.
# -----------------------------------------------------------------------------
ARG PREFIX=netsec-lab4
FROM ${PREFIX}/pyservice

RUN apt-get update \
 && apt-get install -y --no-install-recommends fail2ban \
 && rm -rf /var/lib/apt/lists/* \
 # Debian enables an sshd jail backed by systemd: use only our own jails.
 && rm -f /etc/fail2ban/jail.d/defaults-debian.conf

ENV NODE_GATEWAY=10.0.1.2 \
    POKEAPI_SERVICE=pokeapi-broker \
    POKEAPI_REQUIRE_CLIENT_CERT=0 \
    GUNICORN_WORKERS=2

COPY images/pokeapi-broker/rootfs/ /
COPY secrets/nodes/pokeapi-broker/tls/ /etc/pokeapi/tls/
COPY secrets/nodes/pokeapi-broker/ssh/ /etc/ssh/

RUN python3 -m compileall -q /opt/pokeapi/app \
 && harden-permissions \
 && aide-baseline
