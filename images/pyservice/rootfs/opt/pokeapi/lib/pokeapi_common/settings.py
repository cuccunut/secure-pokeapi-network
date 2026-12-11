"""Topology and security settings shared by the PokeAPI services.

The addresses follow the network diagram of the statement. Each value can be
overridden with an environment variable of the same name prefixed by
``POKEAPI_``.
"""
import os
import re
from pathlib import Path


def _env(name: str, default: str) -> str:
    return os.environ.get(f"POKEAPI_{name}", default)


SERVICE_NAME = _env("SERVICE", "pokeapi")

# Every service listens on this port (HTTPS).
API_PORT = 5000

BROKER_IP = _env("BROKER_IP", "10.0.1.4")
AUTH_IP = _env("AUTH_IP", "10.0.2.3")
DATA_IP = _env("DATA_IP", "10.0.2.4")

# TLS identity of the node (issued by the internal CA, see `make secrets`).
TLS_DIR = Path("/etc/pokeapi/tls")
CA_FILE = TLS_DIR / "ca.crt"
CERT_FILE = TLS_DIR / "node.crt"
KEY_FILE = TLS_DIR / "node.key"

# Persistent state (users, Pokedex documents). Owned by `pokeapi`, mode 0700.
STATE_DIR = Path(_env("STATE_DIR", "/var/lib/pokeapi"))

# Same limits and patterns as in lab 3.
MAX_BODY_BYTES = 10 * 1024
USERNAME_RE = re.compile(r"^[a-z0-9_]{3,20}$")
