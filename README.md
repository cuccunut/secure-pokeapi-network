# Secure PokéAPI: distributed deployment (Network Security, Lab 4)

The Secure PokéAPI from lab 3 has been split into three services. They run in
Docker containers on three separate networks, with a router, a jump host for
the staff and a central log server. The API is the same as in lab 3. Clients
now reach it over HTTPS, and every request goes through `pokeapi-broker`.

```
                         Internet / host
                               │  published ports: 5000 (API) → broker, 2222 (SSH) → jump
                          ┌────┴────┐
                          │ router  │  nftables: filtering + DNAT + masquerade
                          └┬───┬───┬┘
   dmz 10.0.1.0/24     .2 │   │   │
   ├── jump            10.0.1.3   SSH bastion (first hop of the staff)
   └── pokeapi-broker  10.0.1.4   public API entry point (HTTPS)
   internal-srv 10.0.2.0/24  .2   │
   ├── pokeapi-auth    10.0.2.3   users, passwords, tokens
   └── pokeapi-data    10.0.2.4   Pokédex documents
   internal-dev 10.0.3.0/24      .2
   ├── work            10.0.3.3   staff workstation
   └── logs            10.0.3.4   central log server (rsyslog over TLS)
```

| Request                       | Served by                          |
|-------------------------------|------------------------------------|
| `GET /version`                | `pokeapi-broker` itself            |
| `POST /login`, `POST /signup` | forwarded to `pokeapi-auth`        |
| everything else               | forwarded to `pokeapi-data`        |

## 1. Requirements

- Docker Engine 24 or later (Linux) or Docker Desktop (macOS / Windows). The
  daemon must be running.
- GNU `make`, `bash`, `curl` and the OpenSSH client (`ssh`).
- `python3`, only for the test-suite (the `requests` module is optional).
- Internet access while building the images (Debian packages).
- Free TCP ports on the host: **5000** (API) and **2222** (SSH).
  Both can be changed, see [Configuration](#5-configuration).

> **macOS:** the AirPlay Receiver uses port 5000. Turn it off (System Settings →
> General → AirDrop & Handoff) or pick another port: `make run API_PORT=5443`.

## 2. Quick start

```bash
make build       # build all the images (creates the CA, certificates and SSH keys)
make run         # create the networks, start the nodes, wait until the API answers
make run-tests   # run the automated test-suite
make stop        # stop and remove the containers and the networks
```

`make help` lists all the targets. `make clean` also removes the images and the
generated keys. The next `make build` then creates a new CA and new keys.

`make build` writes every key and certificate to `secrets/`. This folder is
excluded from git and from the Docker build context, except for the per-node
material. The CA private key and the staff private keys never go into any
image.

## 3. Using the API

The broker presents a certificate signed by the internal CA, which is created
by `make build` in `secrets/pki/ca.crt`. Clients must trust that CA:

```bash
curl --cacert secrets/pki/ca.crt https://localhost:5000/version

curl --cacert secrets/pki/ca.crt -X POST https://localhost:5000/signup \
     -H 'Content-Type: application/json' -d '{"username":"ash","password":"pikachu"}'

TOKEN=$(curl -s --cacert secrets/pki/ca.crt -X POST https://localhost:5000/login \
        -H 'Content-Type: application/json' -d '{"username":"ash","password":"pikachu"}' \
        | python3 -c 'import sys, json; print(json.load(sys.stdin)["token"])')

curl --cacert secrets/pki/ca.crt -H "Authorization: Bearer $TOKEN" \
     https://localhost:5000/user/ash/pokedex
```

Python (`requests`):

```python
import requests
r = requests.get("https://localhost:5000/version", verify="secrets/pki/ca.crt")
```

Lab 3 clients only need the new base URL and the CA. You can also export
`CURL_CA_BUNDLE` or `REQUESTS_CA_BUNDLE` with the path of `secrets/pki/ca.crt`;
then no code changes at all. For a quick manual check you can use `curl -k`,
which skips certificate verification.

The endpoints, request bodies, status codes and error messages are those of
lab 3. Two details:

- **Rate limits are per client address.** The router keeps the client's
  address, so the limits apply to each real client.
- **Tokens are lost on restart.** `pokeapi-auth` keeps tokens in memory, so
  restarting it logs every user out.

## 4. Staff SSH access

`make build` also creates the staff keys (`secrets/ssh/dev`, `secrets/ssh/op`)
and an SSH client configuration (`secrets/ssh/config`). That configuration pins
the host key of every node, so there are no trust-on-first-use prompts.

| Command                                        | Result                                    |
|------------------------------------------------|-------------------------------------------|
| `ssh -F secrets/ssh/config dev-work`           | `dev` on **work** (via jump)              |
| `ssh -F secrets/ssh/config op-work`            | `op` on **work** (via jump)               |
| `ssh -F secrets/ssh/config op-<node>`          | `op` on another node (via jump and work)  |

`<node>` is one of `router`, `jump`, `broker`, `auth`, `data` or `logs`. The
operator has passwordless `sudo` on every node, for example
`ssh -F secrets/ssh/config op-auth sudo nft list ruleset`.

Without the generated configuration, the same hops are:

```bash
ssh -i secrets/ssh/dev -J jump@localhost:2222 dev@10.0.3.3                    # dev → work
ssh -i secrets/ssh/op  -J jump@localhost:2222,op@10.0.3.3 op@10.0.2.3         # op → pokeapi-auth
```

Access rules, enforced by sshd (`AllowUsers`, `Match`), by the key options in
`authorized_keys` and by the firewalls:

- `root` can never log in. Only public keys are accepted: no passwords and no
  keyboard-interactive authentication.
- `jump@jump` is the only account reachable from outside. It has no shell, and
  its only allowed tunnel is `work:22`.
- `dev` exists only on **work** and can only log in from jump. It has no sudo
  and no forwarding, so it cannot go any further.
- `op` exists on every node:
  - **work**: reachable only from jump.
  - every other node, jump included: reachable only from work.

## 5. Configuration

Variables accepted by `make`, for example `make run API_PORT=5443 SSH_PORT=2200`:

| Variable            | Default       | Meaning                                                   |
|---------------------|---------------|-----------------------------------------------------------|
| `API_PORT`          | `5000`        | host port of the API                                      |
| `SSH_PORT`          | `2222`        | host port of the jump host's SSH server                   |
| `BIND_ADDR`         | `0.0.0.0`     | host address the ports are published on (`127.0.0.1` = local only) |
| `PREFIX`            | `netsec-lab4` | prefix of the image names                                 |
| `DOCKER`            | `docker`      | container CLI                                             |
| `BROKER_EXTRA_SANS` | (empty)       | extra names for the broker certificate, e.g. `DNS:api.example.com` (set before the first `make build`) |

If you change `SSH_PORT` after the build, run `make secrets SSH_PORT=<port>`
to regenerate the SSH configuration.

## 6. Tests

`make run-tests` runs two suites against the running system.

`tests/api-tests.sh` (through the router and the broker):
- The lab 3 acceptance tests, with the same requests and the same expected
  answers.
- HTTPS-only access and certificate validation.
- Internal endpoints are not exposed.
- Sign-up bursts are rate limited.
- A small `requests` client.

`tests/infra-tests.sh`:
- The topology and the addresses.
- The nftables policies, including that the host cannot reach any node
  directly.
- The allowed and blocked flows between nodes, and Debian updates from every
  node.
- The SSH access model and sudo.
- Central logging, fail2ban, AIDE, and file permissions and privileges.

The test users get a random suffix, so the suite can be run several times
without restarting the system. On a machine without Internet access, set
`SKIP_INTERNET_TESTS=1`. The run ends with a short pause: it waits until the
sign-up rate-limit window from the burst test has expired.

## 7. Security design

**Network policy (nftables, one rule set per node).**
- The default policies of `inet filter` are `input drop`, `forward drop` and
  `output drop`. Every allowed flow is listed explicitly in the node's
  `/etc/nftables.conf`. Common rules are in `/etc/nftables.d/`.
- Traffic coming directly from the host (`10.0.x.1`) is dropped on every node,
  ICMP included. The host can reach only the two ports that the router
  publishes.
- ICMP is allowed in all other directions.
- DNS, HTTP and HTTPS towards the outside are allowed, for Debian updates and
  HTTPS.
- Every node routes through the router (`10.0.x.2`), never through the host.
  The router:
  - DNATs the published API and SSH ports to the broker and to jump, keeping
    the real client address (no masquerading of inbound traffic). Docker may
    deliver the published ports to any of the router's addresses, so the rule
    matches any connection addressed to the router itself. If such a
    connection comes from a host address (10.0.x.1), the router masquerades
    it, because the nodes always drop the host's addresses.
  - Masquerades the nodes' traffic towards the outside.
  - Allows only these flows between networks:
    - broker → auth/data:5000
    - jump → work:22
    - work → any node:22
    - any node → logs:6514

**TLS everywhere.**
- `make build` creates an internal CA (ECDSA P-384) and one certificate per
  node (ECDSA P-256) whose names and IP addresses match the node.
- All the HTTP traffic is HTTPS (TLS 1.2 or later).
- `pokeapi-auth` and `pokeapi-data` require a client certificate from the CA
  (mutual TLS). The firewall only lets the broker reach them, plus `pokeapi-data`
  in the case of `pokeapi-auth`.
- The new internal endpoint is `POST /internal/verify-token` on `pokeapi-auth`.
  `pokeapi-data` uses it to verify tokens. It is never routed by the broker,
  and it rejects every caller except `pokeapi-data`.

**Services.**
- The Python services run under gunicorn as the unprivileged `pokeapi` user,
  with no capabilities and `no_new_privs`.
- Their state lives in `/var/lib/pokeapi` (mode `0700`), and files are created
  with `umask 077`.
- Password hashing, tokens, the ownership checks, input validation and rate
  limiting work as in lab 3.

**Logging.**
- `rsyslog` runs on every node.
- Each node forwards all its messages to `logs`
  (`/var/log/remote/<host>/<program>.log`) over TLS with mutual certificate
  authentication. Messages are queued while the log server is unreachable.

**Extras.**
- `output` policy `drop` on every node.
- `fail2ban`:
  - on `pokeapi-broker`, it bans an address after 30 failed logins in 5 minutes.
  - on `jump`, it bans an address after 5 SSH failures in 10 minutes.
- AIDE file-integrity checks on every node. The baseline is taken when the
  image is built. A check runs every 10 minutes, and alerts go to syslog and
  from there to `logs`.
- Centralised logs, as described above.

**Hardening.**
- The setuid/setgid bit is removed from every binary except `sudo`.
- Private keys have mode `0600` (`0640` for the service group where the service
  needs to read them).
- `authorized_keys` files are owned by root, so users cannot add keys.
- Every node has its own SSH host key, and all of them are pinned in
  `known_hosts`.

auditd is not included: the kernel audit subsystem is not namespaced and does
not work inside containers.

## 8. Repository layout

```
Makefile                 build / run / stop / run-tests (+ secrets, clean, help)
images/
  base/                  common image: nftables, rsyslog, sshd, sudo, AIDE, start-up logic
  pyservice/             base + Python runtime and code shared by the 3 services
  router/ jump/ work/ logs/
  pokeapi-broker/ pokeapi-auth/ pokeapi-data/
      Dockerfile         (build context: repository root)
      rootfs/            files copied as-is into the image (same paths)
scripts/
  gen-secrets.sh         CA, certificates, SSH host and staff keys (runs in a container)
  render-ssh-config.sh   staff SSH client configuration
tests/
  run-tests.sh           entry point of `make run-tests`
  api-tests.sh           API end-to-end tests
  infra-tests.sh         infrastructure tests
  requests-client.py     example client with Python requests
secrets/                 generated by `make build`, not versioned
```

Start-up sequence of every node (`images/base/rootfs/usr/local/sbin/node-init`):
1. Set the routes.
2. Load the firewall. The node stops if the rule set cannot be loaded.
3. Start rsyslog.
4. Start sshd.
5. Start the extra services (fail2ban, AIDE).
6. Start the node's main service.

## 9. Troubleshooting

| Problem | Fix |
|---------|-----|
| `port is already allocated` / `address already in use` | Use other ports: `make stop && make run API_PORT=5443 SSH_PORT=2200` |
| `network with name dmz already exists` | A previous deployment is still there: `make stop` |
| `Pool overlaps with other one on this address space` | Another Docker network uses 10.0.1-3.0/24: remove it |
| `REMOTE HOST IDENTIFICATION HAS CHANGED` / host key mismatch | Use `-F secrets/ssh/config` (it carries the right `known_hosts`) |
| SSH or API connections time out after many failed attempts | fail2ban banned your address: wait 10 minutes, or `make stop && make run` |
| A node exits right after starting | `docker logs <node>` shows which start-up step failed |
| Logs of a node | `docker logs <node>`, or on `logs`: `ssh -F secrets/ssh/config op-logs sudo ls /var/log/remote` |
