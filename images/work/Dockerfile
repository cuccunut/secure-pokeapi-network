# -----------------------------------------------------------------------------
# work (internal-dev, 10.0.3.3): staff workstation.
#
#   * `dev` account: the only node where the developer can log in. No sudo,
#     no forwarding (cannot be used to reach any other node).
#   * `op` account: the operator's base; from here (and only from here) the
#     operator can open SSH sessions on every other node.
# -----------------------------------------------------------------------------
ARG PREFIX=netsec-lab4
FROM ${PREFIX}/base

RUN useradd --create-home --shell /bin/bash dev \
 && usermod --password '*' dev

ENV NODE_GATEWAY=10.0.3.2

COPY images/work/rootfs/ /
COPY secrets/nodes/work/tls/ /etc/pokeapi/tls/
COPY secrets/nodes/work/ssh/ /etc/ssh/

RUN harden-permissions \
 && aide-baseline
