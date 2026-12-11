#!/bin/bash
# -----------------------------------------------------------------------------
# Generates all the cryptographic material of the system (`make secrets`):
#
#   pki/ca.crt, pki/ca.key ............ internal certificate authority
#   nodes/<node>/tls/ ................. TLS identity of each node (CA-signed)
#   nodes/<node>/ssh/ ................. SSH host key, known_hosts and the
#                                       authorized_keys of the node's accounts
#   ssh/dev, ssh/op (+ .pub) .......... staff key pairs
#
# It runs inside a throw-away container without network (always the same
# OpenSSL/OpenSSH versions, whatever the host has) and gives the files to the
# host user: gen-secrets.sh <output dir> <uid> <gid>
# -----------------------------------------------------------------------------
set -euo pipefail

OUT=$1
OWNER_UID=$2
OWNER_GID=$3

umask 077

NODES=(router jump pokeapi-broker pokeapi-auth pokeapi-data work logs)
declare -A NODE_IPS=(
    [router]="10.0.1.2 10.0.2.2 10.0.3.2"
    [jump]="10.0.1.3"
    [pokeapi-broker]="10.0.1.4"
    [pokeapi-auth]="10.0.2.3"
    [pokeapi-data]="10.0.2.4"
    [work]="10.0.3.3"
    [logs]="10.0.3.4"
)
# Clients reach the broker through the host's published port.
BROKER_EXTRA_SANS="DNS:localhost,IP:127.0.0.1${BROKER_EXTRA_SANS:+,$BROKER_EXTRA_SANS}"

WORK_IP=10.0.3.3
JUMP_IP=10.0.1.3

mkdir -p "$OUT/pki" "$OUT/ssh"

# --- Certificate authority -----------------------------------------------------
echo "  - internal CA"
openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-384 -out "$OUT/pki/ca.key" 2>/dev/null
openssl req -x509 -new -key "$OUT/pki/ca.key" -sha384 -days 3650 \
    -subj "/O=Network Security Lab 4/CN=Secure PokeAPI Internal CA" \
    -addext "basicConstraints=critical,CA:TRUE,pathlen:0" \
    -addext "keyUsage=critical,keyCertSign,cRLSign" \
    -addext "subjectKeyIdentifier=hash" \
    -out "$OUT/pki/ca.crt"

issue_certificate() {  # <node> <dir>
    local node=$1 dir=$2 sans ip
    sans="DNS:$node"
    for ip in ${NODE_IPS[$node]}; do sans+=",IP:$ip"; done
    [ "$node" = pokeapi-broker ] && sans+=",$BROKER_EXTRA_SANS"

    openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out "$dir/node.key" 2>/dev/null
    openssl req -new -key "$dir/node.key" -subj "/O=Network Security Lab 4/CN=$node" -out "$dir/node.csr"
    cat > "$dir/ext.cnf" <<EOF
basicConstraints       = critical, CA:FALSE
keyUsage               = critical, digitalSignature
extendedKeyUsage       = serverAuth, clientAuth
subjectAltName         = $sans
subjectKeyIdentifier   = hash
authorityKeyIdentifier = keyid, issuer
EOF
    openssl x509 -req -in "$dir/node.csr" -CA "$OUT/pki/ca.crt" -CAkey "$OUT/pki/ca.key" \
        -set_serial "0x$(openssl rand -hex 16)" -days 397 -sha256 \
        -extfile "$dir/ext.cnf" -out "$dir/node.crt" 2>/dev/null
    openssl verify -CAfile "$OUT/pki/ca.crt" "$dir/node.crt" >/dev/null
    cp "$OUT/pki/ca.crt" "$dir/ca.crt"
    rm -f "$dir/node.csr" "$dir/ext.cnf"
}

# --- Staff key pairs -----------------------------------------------------------
echo "  - staff SSH keys (dev, op)"
for user in dev op; do
    ssh-keygen -q -t ed25519 -N "" -C "$user@secure-pokeapi" -f "$OUT/ssh/$user"
done
DEV_KEY=$(cat "$OUT/ssh/dev.pub")
OP_KEY=$(cat "$OUT/ssh/op.pub")

# --- Per-node material ---------------------------------------------------------
: > "$OUT/known_hosts"
for node in "${NODES[@]}"; do
    echo "  - $node: TLS certificate and SSH host key"
    dir="$OUT/nodes/$node"
    mkdir -p "$dir/tls" "$dir/ssh/authorized_keys"
    issue_certificate "$node" "$dir/tls"

    ssh-keygen -q -t ed25519 -N "" -C "root@$node" -f "$dir/ssh/ssh_host_ed25519_key"
    echo "$node,${NODE_IPS[$node]// /,} $(cut -d' ' -f1,2 "$dir/ssh/ssh_host_ed25519_key.pub")" >> "$OUT/known_hosts"

    # The operator exists on every node; the key also carries the source
    # restriction (from=...) enforced by sshd's AllowUsers.
    if [ "$node" = work ]; then
        echo "from=\"$JUMP_IP\" $OP_KEY" > "$dir/ssh/authorized_keys/op"
    else
        echo "from=\"$WORK_IP\" $OP_KEY" > "$dir/ssh/authorized_keys/op"
    fi
done

# dev: only on work, only through jump.
echo "from=\"$JUMP_IP\" $DEV_KEY" > "$OUT/nodes/work/ssh/authorized_keys/dev"

# jump: shared relay account for the first hop of dev and op. Each person uses
# their own key; the key options allow nothing but a tunnel to work:22.
JUMP_OPTS="restrict,port-forwarding,permitopen=\"$WORK_IP:22\",command=\"/usr/sbin/nologin\""
{
    echo "$JUMP_OPTS $DEV_KEY"
    echo "$JUMP_OPTS $OP_KEY"
} > "$OUT/nodes/jump/ssh/authorized_keys/jump"

# Every node knows the host keys of the others (used by the operator on work).
for node in "${NODES[@]}"; do
    cp "$OUT/known_hosts" "$OUT/nodes/$node/ssh/ssh_known_hosts"
done
mv "$OUT/known_hosts" "$OUT/ssh/known_hosts.nodes"

# --- Hand the files over to the host user --------------------------------------
chown -R "$OWNER_UID:$OWNER_GID" "$OUT"
find "$OUT" -type d -exec chmod 0700 {} +
find "$OUT" -type f -exec chmod 0600 {} +
find "$OUT" -type f \( -name '*.crt' -o -name '*.pub' -o -name 'known_hosts*' \) -exec chmod 0644 {} +
touch "$OUT/.generated"
