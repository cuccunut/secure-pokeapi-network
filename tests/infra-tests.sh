#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# Infrastructure tests: topology, firewall policy, staff SSH access, logging,
# fail2ban, AIDE and file permissions.
#
#   SSH_CONFIG           staff SSH configuration (default secrets/ssh/config)
#   DOCKER, PREFIX       docker binary and image prefix (as in the Makefile)
#   SKIP_INTERNET_TESTS  set to 1 on machines without Internet access
# -----------------------------------------------------------------------------
cd "$(dirname "$0")/.."
source tests/lib.sh

DOCKER=${DOCKER:-docker}
PREFIX=${PREFIX:-netsec-lab4}
SSH_CONFIG=${SSH_CONFIG:-secrets/ssh/config}

NODES=(router jump pokeapi-broker pokeapi-auth pokeapi-data work logs)

# Address of each node (network diagram) and its alias in secrets/ssh/config.
# (functions instead of associative arrays: macOS ships bash 3.2)
node_ip() {
    case $1 in
        router) echo 10.0.1.2 ;;        jump) echo 10.0.1.3 ;;
        pokeapi-broker) echo 10.0.1.4 ;; pokeapi-auth) echo 10.0.2.3 ;;
        pokeapi-data) echo 10.0.2.4 ;;   work) echo 10.0.3.3 ;;
        logs) echo 10.0.3.4 ;;
    esac
}
ssh_alias() {
    case $1 in
        pokeapi-*) echo "op-${1#pokeapi-}" ;;
        *) echo "op-$1" ;;
    esac
}

in_node() { local node=$1; shift; "$DOCKER" exec "$node" "$@"; }
# TCP connection attempt from a node (bash /dev/tcp, 3 s timeout).
tcp_from() { in_node "$1" timeout 3 bash -c "</dev/tcp/$2/$3"; }
ssh_staff() { ssh -F "$SSH_CONFIG" -o BatchMode=yes "$@"; }

echo "=========================================================="
echo "   Secure PokeAPI - infrastructure tests"
echo "=========================================================="

# ------------------------------------------------------------------------------
section "Topology (network diagram)"
for node in "${NODES[@]}"; do
    if [ "$("$DOCKER" inspect -f '{{.State.Running}}' "$node" 2>/dev/null)" = "true" ]; then
        pass "$node is running"
    else
        fail "$node is not running"
    fi
done
check "dmz is 10.0.1.0/24" "10.0.1.0/24" "$("$DOCKER" network inspect -f '{{(index .IPAM.Config 0).Subnet}}' dmz)"
check "internal-srv is 10.0.2.0/24" "10.0.2.0/24" "$("$DOCKER" network inspect -f '{{(index .IPAM.Config 0).Subnet}}' internal-srv)"
check "internal-dev is 10.0.3.0/24" "10.0.3.0/24" "$("$DOCKER" network inspect -f '{{(index .IPAM.Config 0).Subnet}}' internal-dev)"
ADDRS=$("$DOCKER" inspect -f '{{range $n, $c := .NetworkSettings.Networks}}{{$n}}={{$c.IPAddress}} {{end}}' router)
for expected in dmz=10.0.1.2 internal-srv=10.0.2.2 internal-dev=10.0.3.2; do
    [[ " $ADDRS " == *" $expected "* ]] && pass "router has $expected" || fail "router lacks $expected ($ADDRS)"
done
for node in jump pokeapi-broker pokeapi-auth pokeapi-data work logs; do
    ADDRS=$("$DOCKER" inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}} {{end}}' "$node")
    check "$node has address $(node_ip "$node") only" "$(node_ip "$node")" "$(echo $ADDRS)"
done
for node in jump pokeapi-broker pokeapi-auth pokeapi-data work logs; do
    GW=$(in_node "$node" ip route show default | awk '{print $3}')
    IP=$(node_ip "$node")
    check "$node routes through the router" "${IP%.*}.2" "$GW"
done

# ------------------------------------------------------------------------------
section "Firewall: nftables policies on every node"
for node in "${NODES[@]}"; do
    RULESET=$(in_node "$node" nft list table inet filter 2>/dev/null)
    for chain in input forward output; do
        if echo "$RULESET" | grep -A1 "chain $chain {" | grep -q "hook $chain priority filter; policy drop;"; then
            pass "$node: $chain policy is drop"
        else
            fail "$node: $chain policy is not drop"
        fi
    done
done

# ------------------------------------------------------------------------------
section "Firewall: the host can only reach the system through the router"
# A container in the host's network namespace sends exactly what the host
# would send (source 10.0.x.1).
from_host() { "$DOCKER" run --rm --network host --entrypoint /bin/bash "$PREFIX/base" -c "$1" >/dev/null 2>&1; }
expect_fail "host -> pokeapi-broker:5000 directly is blocked" from_host "timeout 3 bash -c '</dev/tcp/10.0.1.4/5000'"
expect_fail "host -> jump:22 directly is blocked" from_host "timeout 3 bash -c '</dev/tcp/10.0.1.3/22'"
expect_fail "host -> pokeapi-auth:5000 directly is blocked" from_host "timeout 3 bash -c '</dev/tcp/10.0.2.3/5000'"
expect_fail "host -> work:22 directly is blocked" from_host "timeout 3 bash -c '</dev/tcp/10.0.3.3/22'"
expect_fail "host -> logs:6514 directly is blocked" from_host "timeout 3 bash -c '</dev/tcp/10.0.3.4/6514'"
expect_ok   "host -> router's published API port reaches the broker" from_host "timeout 3 bash -c '</dev/tcp/10.0.2.2/5000'"
expect_fail "ping from the host to pokeapi-broker is blocked" from_host "ping -c 1 -W 2 10.0.1.4"
expect_fail "ping from the host to the router is blocked" from_host "ping -c 1 -W 2 10.0.1.2"

# ------------------------------------------------------------------------------
section "Firewall: traffic between nodes"
expect_ok   "pokeapi-broker -> pokeapi-auth:5000 allowed" tcp_from pokeapi-broker 10.0.2.3 5000
expect_ok   "pokeapi-broker -> pokeapi-data:5000 allowed" tcp_from pokeapi-broker 10.0.2.4 5000
expect_ok   "pokeapi-data -> pokeapi-auth:5000 allowed" tcp_from pokeapi-data 10.0.2.3 5000
expect_fail "pokeapi-auth -> pokeapi-data:5000 blocked" tcp_from pokeapi-auth 10.0.2.4 5000
expect_fail "jump -> pokeapi-auth:5000 blocked" tcp_from jump 10.0.2.3 5000
expect_fail "jump -> pokeapi-data:5000 blocked" tcp_from jump 10.0.2.4 5000
expect_fail "work -> pokeapi-auth:5000 blocked" tcp_from work 10.0.2.3 5000
expect_fail "work -> pokeapi-data:5000 blocked" tcp_from work 10.0.2.4 5000
expect_fail "pokeapi-broker -> work:22 blocked" tcp_from pokeapi-broker 10.0.3.3 22
expect_fail "pokeapi-auth -> jump:22 blocked" tcp_from pokeapi-auth 10.0.1.3 22
expect_ok   "jump -> work:22 allowed" tcp_from jump 10.0.3.3 22
expect_ok   "work -> pokeapi-auth:22 allowed" tcp_from work 10.0.2.3 22
expect_ok   "pokeapi-auth -> logs:6514 allowed" tcp_from pokeapi-auth 10.0.3.4 6514
expect_ok   "ICMP work -> pokeapi-auth" in_node work ping -c 1 -W 2 10.0.2.3
expect_ok   "ICMP pokeapi-data -> jump" in_node pokeapi-data ping -c 1 -W 2 10.0.1.3
expect_ok   "ICMP jump -> router" in_node jump ping -c 1 -W 2 10.0.1.2

# ------------------------------------------------------------------------------
section "Firewall: access to the outside (Debian updates, HTTPS)"
if [ "${SKIP_INTERNET_TESTS:-0}" = "1" ]; then
    skip "Internet tests disabled (SKIP_INTERNET_TESTS=1)"
else
    for node in "${NODES[@]}"; do
        expect_ok "$node: apt-get update from the Debian repositories" \
            in_node "$node" timeout 120 apt-get update -qq -o Acquire::Retries=1
        expect_ok "$node: HTTPS towards the outside (deb.debian.org:443)" \
            in_node "$node" timeout 5 bash -c '</dev/tcp/deb.debian.org/443'
    done
    expect_fail "pokeapi-auth: other protocols towards the outside are blocked (SSH to github.com)" \
        in_node pokeapi-auth timeout 5 bash -c '</dev/tcp/github.com/22'
fi

# ------------------------------------------------------------------------------
section "SSH: server configuration on every node"
for node in "${NODES[@]}"; do
    CONF=$(in_node "$node" sshd -T 2>/dev/null)
    ok=1
    for setting in "permitrootlogin no" "passwordauthentication no" "kbdinteractiveauthentication no" \
                   "pubkeyauthentication yes" "authenticationmethods publickey"; do
        echo "$CONF" | grep -qx "$setting" || { ok=0; fail "$node: sshd '$setting' not set"; }
    done
    [ $ok = 1 ] && pass "$node: root login disabled, public-key authentication only"
done

section "SSH: accounts"
expect_ok   "dev exists on work" in_node work id dev
for node in router jump pokeapi-broker pokeapi-auth pokeapi-data logs; do
    expect_fail "dev does not exist on $node" in_node "$node" id dev
done
expect_ok   "jump account exists on jump" in_node jump id jump
expect_fail "jump account does not exist on work" in_node work id jump
for node in "${NODES[@]}"; do
    expect_ok "op exists on $node" in_node "$node" id op
done
expect_fail "dev has no sudo rights" in_node work sudo -l -U dev -n true

section "SSH: developer (dev)"
expect_ok   "dev -> jump -> work" ssh_staff dev-work true
check "dev lands on work" "work" "$(ssh_staff dev-work hostname 2>/dev/null)"
expect_fail "dev cannot use sudo on work" ssh_staff dev-work sudo -n true
expect_fail "dev cannot continue from work to another node" ssh_staff -J dev-work -i secrets/ssh/dev dev@10.0.2.3 true
expect_fail "the jump account cannot reach any node but work" ssh_staff -J dev-gateway -i secrets/ssh/dev dev@10.0.2.3 true
expect_fail "the jump account has no shell" ssh_staff dev-gateway true

section "SSH: operator (op)"
for node in "${NODES[@]}"; do
    alias=$(ssh_alias "$node")
    check "op -> ... -> $node, with passwordless sudo" "$node:root" \
        "$(ssh_staff "$alias" 'echo "$(hostname):$(sudo -n whoami)"' 2>/dev/null)"
done
expect_fail "op cannot log in to jump directly from the outside" ssh_staff -l op op-gateway true
expect_fail "op cannot skip work (jump -> pokeapi-auth)" ssh_staff -J op-gateway -i secrets/ssh/op op@10.0.2.3 true
expect_fail "root cannot log in (op's key, from work, to pokeapi-auth)" ssh_staff -l root op-auth true

# ------------------------------------------------------------------------------
section "Logging: rsyslog everywhere, centralised on logs"
MARK="pokeapi-test-$$-$(date +%s)"
for node in "${NODES[@]}"; do
    expect_ok "$node: rsyslogd is running" in_node "$node" pgrep -x rsyslogd
    in_node "$node" logger -t pokeapi-test "$MARK from $node"
done
sleep 3
for node in router jump pokeapi-broker pokeapi-auth pokeapi-data work; do
    expect_ok "$node's messages reach the central log server" \
        in_node logs grep -q "$MARK from $node" "/var/log/remote/$node/pokeapi-test.log"
done
expect_ok "API security events are logged (failed logins of the API tests)" \
    in_node logs grep -q "login failed" /var/log/remote/pokeapi-auth/pokeapi-auth.log
expect_ok "SSH logins are logged centrally (jump)" \
    in_node logs grep -q "Accepted publickey for jump" /var/log/remote/jump/sshd-session.log /var/log/remote/jump/sshd.log

# ------------------------------------------------------------------------------
section "fail2ban"
expect_ok "pokeapi-broker: jail pokeapi-login is active" in_node pokeapi-broker fail2ban-client status pokeapi-login
expect_ok "jump: jail sshd is active" in_node jump fail2ban-client status sshd
MATCHES=$(in_node pokeapi-broker fail2ban-regex /var/log/pokeapi.log /etc/fail2ban/filter.d/pokeapi-login.conf 2>/dev/null \
          | awk '/^Failregex:/ {print $2; exit}')
if [ "${MATCHES:-0}" -gt 0 ] 2>/dev/null; then
    pass "the pokeapi-login filter detects the failed logins ($MATCHES so far)"
else
    fail "the pokeapi-login filter does not detect failed logins"
fi

# ------------------------------------------------------------------------------
section "AIDE file-integrity monitoring"
for node in "${NODES[@]}"; do
    expect_ok "$node: no changes with respect to the baseline" in_node "$node" aide --config=/etc/pokeapi/aide.conf --check
done
in_node work sh -c 'echo "#!/bin/sh" > /usr/local/bin/backdoor && chmod 755 /usr/local/bin/backdoor'
expect_fail "work: a new binary in /usr/local/bin is detected" in_node work aide --config=/etc/pokeapi/aide.conf --check
in_node work rm -f /usr/local/bin/backdoor
expect_ok "work: clean again after removing it" in_node work aide --config=/etc/pokeapi/aide.conf --check

# ------------------------------------------------------------------------------
section "Permissions and privileges"
perm() { in_node "$1" stat -c '%a %U:%G' "$2" 2>/dev/null; }
check "pokeapi-auth: users.json is private to the service" "600 pokeapi:pokeapi" "$(perm pokeapi-auth /var/lib/pokeapi/users.json)"
check "pokeapi-data: state directory is private to the service" "700 pokeapi:pokeapi" "$(perm pokeapi-data /var/lib/pokeapi)"
check "pokeapi-auth: TLS key readable by root and the service only" "640 root:pokeapi" "$(perm pokeapi-auth /etc/pokeapi/tls/node.key)"
check "jump: TLS key readable by root only" "600 root:root" "$(perm jump /etc/pokeapi/tls/node.key)"
check "jump: SSH host key readable by root only" "600 root:root" "$(perm jump /etc/ssh/ssh_host_ed25519_key)"
check "work: dev's authorized_keys owned by root, read-only" "644 root:root" "$(perm work /etc/ssh/authorized_keys/dev)"
check "sudoers rule for op is 0440" "440 root:root" "$(perm work /etc/sudoers.d/op)"
for node in pokeapi-broker pokeapi-auth pokeapi-data; do
    check "$node: the service runs as the unprivileged user pokeapi" "pokeapi" \
        "$(in_node "$node" ps -o user= -C gunicorn | sort -u | tr -d ' ')"
done
for node in "${NODES[@]}"; do
    check "$node: sudo is the only setuid/setgid binary" "/usr/bin/sudo" \
        "$(in_node "$node" find / -xdev -type f \( -perm -4000 -o -perm -2000 \) 2>/dev/null | tr '\n' ' ' | sed 's/ $//')"
done

summary "Infrastructure tests"
