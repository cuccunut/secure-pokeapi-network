"""pokeapi-broker: the only entry point of the API for external clients.

    GET /version            answered by the broker itself
    /login, /signup         forwarded to pokeapi-auth  (10.0.2.3)
    anything else           forwarded to pokeapi-data  (10.0.2.4)

Clients talk HTTPS to the broker; the broker talks HTTPS with mutual TLS to
the back-end services. Requests are forwarded unchanged (method, raw path,
query, body and the relevant headers) and the answers are returned unchanged,
so the API is exactly the one of lab 3.

Every request gets a correlation id (X-Request-ID) that appears in the logs of
all the services involved. Failed logins are logged in a dedicated format that
fail2ban watches (/etc/fail2ban/filter.d/pokeapi-login.conf).
"""
import time
import uuid

from flask import Flask, Response, jsonify, request

from pokeapi_common import settings
from pokeapi_common.logs import get_logger, safe
from pokeapi_common.mtls import connection_pool
from pokeapi_common.web import json_error, register_error_handlers

SERVICE = "pokeapi-broker"
VERSION_DOCUMENT = {"service": "secure-pokeapi", "version": "1.0.0"}

AUTH_ROUTES = {"/login", "/signup"}

# Upper bound for request bodies accepted by the broker (anti-DoS). The real
# 10 KB limit of the API is enforced by the back-end services, after the
# authentication and authorization checks, exactly as in lab 3.
MAX_FORWARDED_BODY = 1024 * 1024

# Only these request headers are forwarded; everything else is dropped.
FORWARDED_HEADERS = ("Content-Type", "Authorization", "Accept")
ALL_METHODS = ["GET", "HEAD", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"]

log = get_logger(SERVICE)
upstreams = {
    "auth": connection_pool(settings.AUTH_IP),
    "data": connection_pool(settings.DATA_IP),
}

app = Flask(__name__)
app.config["MAX_CONTENT_LENGTH"] = MAX_FORWARDED_BODY
# Keep the path exactly as received ("//" is not merged nor redirected here):
# the back-end service interprets it, as the single server did in lab 3.
app.url_map.merge_slashes = False
register_error_handlers(app, SERVICE)


def _raw_target() -> str | None:
    """Path and query string exactly as sent by the client (still percent-
    encoded, e.g. /user/..%2F..%2Fetc/pokedex/25). Only origin-form targets
    ("/...") are accepted, so the request cannot point to another host."""
    raw = request.environ.get("RAW_URI") or request.full_path
    return raw if raw.startswith("/") else None


def _forward(service: str, request_id: str) -> Response:
    target = _raw_target()
    if target is None:
        return json_error("Bad request", 400)

    headers = {name: request.headers[name] for name in FORWARDED_HEADERS if name in request.headers}
    headers["X-Forwarded-For"] = request.remote_addr or ""   # overwritten, never appended
    headers["X-Request-ID"] = request_id
    body = request.get_data() or None   # > MAX_FORWARDED_BODY -> 413 -> 400

    try:
        upstream = upstreams[service].urlopen(
            request.method,
            target,
            body=body,
            headers=headers,
            redirect=False,
            assert_same_host=True,
        )
    except Exception as exc:  # connection refused, timeout, TLS failure...
        log.error("upstream %s unavailable rid=%s reason=%s", service, request_id, type(exc).__name__)
        return json_error("Service unavailable", 503)

    response = Response(upstream.data, status=upstream.status)
    content_type = upstream.headers.get("Content-Type")
    if content_type:
        response.headers["Content-Type"] = content_type
    return response


@app.route("/", defaults={"path": ""}, methods=ALL_METHODS)
@app.route("/<path:path>", methods=ALL_METHODS)
def entry_point(path):
    started = time.monotonic()
    request_id = uuid.uuid4().hex
    client = request.remote_addr or "-"

    if request.path == "/version":
        if request.method in ("GET", "HEAD"):
            result = (jsonify(VERSION_DOCUMENT), 200)
        else:
            result = json_error("Method not allowed", 405)
    elif request.path in AUTH_ROUTES:
        result = _forward("auth", request_id)
    else:
        result = _forward("data", request_id)
    response = app.make_response(result)

    response.headers["X-Request-ID"] = request_id
    response.headers["X-Content-Type-Options"] = "nosniff"
    response.headers["Cache-Control"] = "no-store"

    log.info("access rid=%s client=%s method=%s path=%s status=%d time_ms=%d",
             request_id, client, safe(request.method, 8), safe(request.path, 128),
             response.status_code, (time.monotonic() - started) * 1000)
    if request.path == "/login" and response.status_code == 401:
        # Line watched by fail2ban: only the client address, nothing else.
        log.info("login-failure client=%s", client)
    return response
