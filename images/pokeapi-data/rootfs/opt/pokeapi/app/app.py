"""pokeapi-data: storage of each trainer's Pokedex (JSON documents on disk).

Endpoints (always reached through pokeapi-broker):
    GET    /user/{user}/pokedex         list of entries (summary)
    GET    /user/{user}/pokedex/{dex}   one entry
    PUT    /user/{user}/pokedex/{dex}   create (201) or replace (200) an entry
    DELETE /user/{user}/pokedex/{dex}   delete an entry (204)

Order of checks (lab 3, section 4.4):
    1. authentication -> 401   the token is verified by pokeapi-auth
    2. authorization  -> 403   the token's user must be {user}
    3. validation     -> 400 / 422
    4. existence      -> 404
"""
import json
import os
import re
import tempfile
from pathlib import Path

from flask import Flask, jsonify, request

from pokeapi_common import settings
from pokeapi_common.logs import get_logger, safe
from pokeapi_common.mtls import UpstreamError, connection_pool
from pokeapi_common.web import (client_ip, json_error, parse_json_body,
                                register_error_handlers, request_id)
from validation import (RuleViolation, SyntaxViolation, parse_dex_param,
                        validate_pokemon)

SERVICE = "pokeapi-data"
POKEDEX_DIR = settings.STATE_DIR / "pokedex"

# Tokens issued by pokeapi-auth are 64 hexadecimal characters. Anything else
# is rejected without bothering the authentication service.
TOKEN_RE = re.compile(r"^[0-9a-f]{64}$")

log = get_logger(SERVICE)
auth_service = connection_pool(settings.AUTH_IP)

POKEDEX_DIR.mkdir(mode=0o700, parents=True, exist_ok=True)


# --- Authentication and authorization ------------------------------------------
def _bearer_token() -> str | None:
    header = request.headers.get("Authorization", "")
    if not header.startswith("Bearer "):
        return None
    return header[7:].strip() or None


def _token_owner(token: str) -> str | None:
    """Ask pokeapi-auth (REST over mutual TLS) who owns the token."""
    try:
        response = auth_service.request(
            "POST",
            "/internal/verify-token",
            body=json.dumps({"token": token}).encode("utf-8"),
            headers={"Content-Type": "application/json", "X-Request-ID": request_id()},
        )
    except Exception as exc:  # network / TLS errors
        raise UpstreamError(type(exc).__name__) from exc

    if response.status == 401:
        return None
    if response.status != 200:
        raise UpstreamError(f"unexpected status {response.status}")
    username = json.loads(response.data).get("username")
    if not isinstance(username, str) or not settings.USERNAME_RE.match(username):
        raise UpstreamError("malformed answer")
    return username


def _authenticate_and_authorize(path_user: str):
    """Steps 1 and 2. Returns (username, None) or (None, error_response).

    The authenticated user comes ONLY from the verified token; {user} from the
    path is merely compared with it and is never used to build file paths.
    """
    token = _bearer_token()
    if token is None:
        return None, json_error("Missing or malformed Authorization header", 401)
    if not TOKEN_RE.match(token):
        return None, json_error("Invalid or expired access token", 401)

    try:
        username = _token_owner(token)
    except UpstreamError as exc:
        log.error("token verification failed rid=%s reason=%s", request_id(), exc)
        return None, json_error("Authentication service unavailable", 503)
    if username is None:
        log.info("invalid token rid=%s client=%s", request_id(), client_ip())
        return None, json_error("Invalid or expired access token", 401)

    if username != path_user:
        log.warning("forbidden cross-access rid=%s client=%s user=%s target=%s",
                    request_id(), client_ip(), username, safe(path_user))
        return None, json_error("Forbidden: you can only access your own Pokédex", 403)
    return username, None


# --- Storage -------------------------------------------------------------------
def _user_dir(username: str) -> Path:
    """Directory of a user's Pokedex. `username` comes from a verified token and
    matches ^[a-z0-9_]{3,20}$, so it cannot contain '/' or '..'."""
    return (POKEDEX_DIR / username).resolve()


def _entry_file(username: str, dex: int) -> Path:
    """File of one entry: the name derives from a validated integer only. The
    resolved path must stay inside the user's directory (defence in depth)."""
    user_dir = _user_dir(username)
    target = (user_dir / f"{dex}.json").resolve()
    if target.parent != user_dir:
        raise PermissionError("path traversal attempt")
    return target


def _write_json_atomic(path: Path, document: dict) -> None:
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    fd, tmp_path = tempfile.mkstemp(dir=path.parent, prefix=".entry-")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(document, f, indent=2)
        os.replace(tmp_path, path)
    except BaseException:
        os.unlink(tmp_path)
        raise


def _parse_dex(dex_str: str):
    try:
        return parse_dex_param(dex_str), None
    except SyntaxViolation as exc:
        return None, json_error(str(exc), 400)
    except RuleViolation as exc:
        return None, json_error(str(exc), 422)


# --- Application ---------------------------------------------------------------
app = Flask(__name__)
app.config["MAX_CONTENT_LENGTH"] = settings.MAX_BODY_BYTES
register_error_handlers(app, SERVICE)


@app.route("/user/<path:path_user>/pokedex", methods=["GET"])
def list_pokedex(path_user):
    username, err = _authenticate_and_authorize(path_user)
    if err:
        return err

    entries = []
    user_dir = _user_dir(username)
    if user_dir.is_dir():
        files = [p for p in user_dir.glob("*.json") if p.stem.isdigit()]
        for file_path in sorted(files, key=lambda p: int(p.stem)):
            try:
                with open(file_path, "r", encoding="utf-8") as f:
                    doc = json.load(f)
                entries.append({"dex": doc["dex"], "name": doc["name"]})
            except (OSError, ValueError, KeyError):
                continue
    return jsonify(entries), 200


@app.route("/user/<path:path_user>/pokedex/<dex_str>", methods=["GET"])
def get_entry(path_user, dex_str):
    username, err = _authenticate_and_authorize(path_user)
    if err:
        return err
    dex, err = _parse_dex(dex_str)
    if err:
        return err

    target = _entry_file(username, dex)
    if not target.is_file():
        return json_error("Entry not found", 404)
    with open(target, "r", encoding="utf-8") as f:
        return jsonify(json.load(f)), 200


@app.route("/user/<path:path_user>/pokedex/<dex_str>", methods=["PUT"])
def put_entry(path_user, dex_str):
    username, err = _authenticate_and_authorize(path_user)
    if err:
        return err
    dex, err = _parse_dex(dex_str)
    if err:
        return err

    body, err = parse_json_body()
    if err:
        return err
    try:
        validate_pokemon(body, dex)
    except SyntaxViolation as exc:
        return json_error(str(exc), 400)
    except RuleViolation as exc:
        return json_error(str(exc), 422)

    target = _entry_file(username, dex)
    existed = target.is_file()
    _write_json_atomic(target, body)
    log.info("entry %s rid=%s user=%s dex=%d", "replaced" if existed else "created",
             request_id(), username, dex)
    return jsonify(body), 200 if existed else 201


@app.route("/user/<path:path_user>/pokedex/<dex_str>", methods=["DELETE"])
def delete_entry(path_user, dex_str):
    username, err = _authenticate_and_authorize(path_user)
    if err:
        return err
    dex, err = _parse_dex(dex_str)
    if err:
        return err

    target = _entry_file(username, dex)
    if not target.is_file():
        return json_error("Entry not found", 404)
    target.unlink()
    log.info("entry deleted rid=%s user=%s dex=%d", request_id(), username, dex)
    return "", 204
