# -----------------------------------------------------------------------------
# base: common image for every node of the system.
#
#   * nftables ............ host firewall (each node ships its own rule set)
#   * rsyslog (+gnutls) ... local logging, forwarded over TLS to the `logs` node
#   * openssh-server ...... staff access (public-key authentication only)
#   * sudo ................ passwordless sudo for the `op` operator only
#   * aide ................ file-integrity intrusion detection
#
# Build context: repository root (see Makefile).
# -----------------------------------------------------------------------------
FROM debian:trixie-slim

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
        aide \
        ca-certificates \
        iproute2 \
        iputils-ping \
        netbase \
        nftables \
        openssh-server \
        openssl \
        procps \
        rsyslog \
        rsyslog-gnutls \
        sudo \
 && rm -rf /var/lib/apt/lists/* \
 # Every node receives its own SSH host key later (secrets/nodes/<node>/ssh).
 && rm -f /etc/ssh/ssh_host_* \
 # Debian's sample rule set starts with "flush ruleset"; every node ships its own.
 && rm -f /etc/nftables.conf

# Operator account: present on every node, public-key login only and
# passwordless sudo (/etc/sudoers.d/op). The password field is set to '*':
# no password can ever match, yet sshd does not consider the account locked.
RUN useradd --create-home --shell /bin/bash --uid 2000 op \
 && usermod --password '*' op

COPY images/base/rootfs/ /
RUN chmod 0755 /usr/local/sbin/* /etc/pokeapi/network.sh /etc/pokeapi/services.d/*

ENTRYPOINT ["/usr/local/sbin/node-init"]
CMD ["sleep", "infinity"]
