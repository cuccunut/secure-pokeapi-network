# -----------------------------------------------------------------------------
# router (dmz 10.0.1.2, internal-srv 10.0.2.2, internal-dev 10.0.3.2, plus an
# uplink on Docker's default bridge towards the host and the Internet).
#
#   * the only node reachable from the host: it publishes port 5000 (API,
#     DNAT to pokeapi-broker) and port 22 (SSH, DNAT to jump);
#   * routes and filters the traffic between the three networks;
#   * masquerades the traffic of the nodes towards the outside.
# -----------------------------------------------------------------------------
ARG PREFIX=netsec-lab4
FROM ${PREFIX}/base

COPY images/router/rootfs/ /
COPY secrets/nodes/router/tls/ /etc/pokeapi/tls/
COPY secrets/nodes/router/ssh/ /etc/ssh/

RUN harden-permissions \
 && aide-baseline
