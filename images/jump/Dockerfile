# -----------------------------------------------------------------------------
# jump (dmz, 10.0.1.3): bastion host, the staff's only way in.
#
#   * `jump` account: used from the outside for the first hop only. No shell,
#     and its single permitted forwarding destination is work:22.
#   * `op` account: like on every node, reachable only from work.
#   * fail2ban bans the addresses that brute-force SSH.
# -----------------------------------------------------------------------------
ARG PREFIX=netsec-lab4
FROM ${PREFIX}/base

RUN apt-get update \
 && apt-get install -y --no-install-recommends fail2ban \
 && rm -rf /var/lib/apt/lists/* \
 # Debian enables an sshd jail backed by systemd: use only our own jails.
 && rm -f /etc/fail2ban/jail.d/defaults-debian.conf \
 && useradd --create-home --shell /usr/sbin/nologin jump \
 && usermod --password '*' jump

ENV NODE_GATEWAY=10.0.1.2

COPY images/jump/rootfs/ /
COPY secrets/nodes/jump/tls/ /etc/pokeapi/tls/
COPY secrets/nodes/jump/ssh/ /etc/ssh/

RUN harden-permissions \
 && aide-baseline
