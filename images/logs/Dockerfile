# -----------------------------------------------------------------------------
# logs (internal-dev, 10.0.3.4): central log server.
# Receives the rsyslog messages of every node over TLS (port 6514, mutual
# authentication with the internal CA) and stores them per host and program
# under /var/log/remote/<host>/<program>.log.
# -----------------------------------------------------------------------------
ARG PREFIX=netsec-lab4
FROM ${PREFIX}/base

# The server keeps its own messages locally: no forwarding to itself.
RUN rm -f /etc/rsyslog.d/90-central.conf \
 && install -d -o root -g adm -m 0750 /var/log/remote

ENV NODE_GATEWAY=10.0.3.2

COPY images/logs/rootfs/ /
COPY secrets/nodes/logs/tls/ /etc/pokeapi/tls/
COPY secrets/nodes/logs/ssh/ /etc/ssh/

RUN harden-permissions \
 && aide-baseline
