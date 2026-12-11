"""gunicorn settings shared by the three PokeAPI services.

Every service speaks HTTPS only, with the node certificate issued by the
internal CA. pokeapi-auth and pokeapi-data also require a client certificate
signed by that CA (mutual TLS): only other nodes of the system can call them.
"""
import os
import ssl

proc_name = os.environ.get("POKEAPI_SERVICE", "pokeapi")
bind = "0.0.0.0:5000"

# pokeapi-auth keeps its state (tokens, rate limits) in memory, so it must run
# in a single process; threads give concurrency.
workers = int(os.environ.get("GUNICORN_WORKERS", "1"))
worker_class = "gthread"
threads = int(os.environ.get("GUNICORN_THREADS", "8"))
timeout = 30

# Files created by the service are private to it (0600 / 0700).
umask = 0o077

# --- TLS ---------------------------------------------------------------------
certfile = "/etc/pokeapi/tls/node.crt"
keyfile = "/etc/pokeapi/tls/node.key"
ca_certs = "/etc/pokeapi/tls/ca.crt"
cert_reqs = (
    ssl.CERT_REQUIRED
    if os.environ.get("POKEAPI_REQUIRE_CLIENT_CERT") == "1"
    else ssl.CERT_NONE
)


def ssl_context(conf, default_ssl_context_factory):
    """Refuse obsolete protocol versions (TLS 1.0 / 1.1)."""
    context = default_ssl_context_factory()
    context.minimum_version = ssl.TLSVersion.TLSv1_2
    return context


# --- Logging -----------------------------------------------------------------
# Requests are logged by the applications themselves (syslog, local0).
accesslog = None
errorlog = "-"
loglevel = "info"
