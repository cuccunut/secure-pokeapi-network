"""HTTPS client for the REST calls between services (mutual TLS).

* The server certificate must be signed by the internal CA and must match the
  IP address being called (hostname verification).
* The node presents its own certificate, so the server can authenticate it.
* A pool is bound to ONE host: a request can never be redirected to another
  server, whatever path it carries.
"""
import ssl

import urllib3

from . import settings


class UpstreamError(Exception):
    """An internal service could not be reached or gave an unexpected answer."""


def connection_pool(host: str, port: int = settings.API_PORT) -> urllib3.HTTPSConnectionPool:
    """Thread-safe pool of HTTPS connections to one internal service."""
    return urllib3.HTTPSConnectionPool(
        host,
        port,
        cert_reqs="CERT_REQUIRED",
        ca_certs=str(settings.CA_FILE),
        cert_file=str(settings.CERT_FILE),
        key_file=str(settings.KEY_FILE),
        ssl_minimum_version=ssl.TLSVersion.TLSv1_2,
        timeout=urllib3.Timeout(connect=3.0, read=15.0),
        retries=False,
        maxsize=8,
    )
