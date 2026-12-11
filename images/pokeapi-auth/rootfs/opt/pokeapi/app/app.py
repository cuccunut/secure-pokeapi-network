"""pokeapi-auth: user registration, authentication and access tokens.

Public endpoints (always reached through pokeapi-broker):
    POST /signup                  creates a user (no token is returned)
    POST /login                   checks the credentials and issues a token

Internal endpoint (only pokeapi-data may call it, see verify_token()):
    POST /internal/verify-token   returns the user that owns a valid token

The security logic is the one of lab 3: bcrypt (cost 12) password hashes,
opaque 256-bit tokens with a 15-minute lifetime, login lockout and sign-up
rate limiting.
"""
import json
import os
import secrets
import tempfile
import threading
import time
from collections import defaultdict
from pathlib import Path

import bcrypt
from flask import Flask, jsonify, request

from pokeapi_common import settings
from pokeapi_common.logs import get_logger, safe
from pokeapi_common.web import (client_ip, json_error, parse_json_body,
                                register_error_handlers, request_id)

SERVICE = "pokeapi-auth"
USERS_FILE = settings.STATE_DIR / "users.json"

BCRYPT_COST = 12
TOKEN_TTL_SECONDS = 15 * 60       # 15-minute token lifetime
TOKEN_ENTROPY_BYTES = 32          # 256 bits from the OS CSPRNG

LOGIN_MAX_FAILURES = 5            # consecutive failures before the lockout
LOGIN_LOCKOUT_SECONDS = 5 * 60    # lockout duration
SIGNUP_WINDOW_SECONDS = 60        # sliding window ...
SIGNUP_MAX_PER_WINDOW = 30        # ... and maximum validated sign-ups per client IP

GENERIC_AUTH_ERROR = "Invalid username or password"
INVALID_TOKEN_ERROR = "Invalid or expired access token"

# Hash checked when the user does not exist, so that /login takes the same time
# whether the user exists or not (no user enumeration through timing).
_DUMMY_HASH = bcrypt.hashpw(b"timing-attack-mitigation", bcrypt.gensalt(BCRYPT_COST))

log = get_logger(SERVICE)


# --- State -------------------------------------------------------------------
class UserStore:
    """Users and their bcrypt hashes, persisted in users.json (mode 0600)."""

    def __init__(self, path: Path):
        self._path = path
        self._lock = threading.Lock()

    def _load(self) -> dict:
        try:
            with open(self._path, "r", encoding="utf-8") as f:
                return json.load(f)
        except FileNotFoundError:
            return {}

    def _save(self, users: dict) -> None:
        """Atomic write: a crash never leaves a truncated users file."""
        fd, tmp_path = tempfile.mkstemp(dir=self._path.parent, prefix=".users-")
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                json.dump(users, f, indent=2)
                f.flush()
                os.fsync(f.fileno())
            os.chmod(tmp_path, 0o600)
            os.replace(tmp_path, self._path)
        except BaseException:
            os.unlink(tmp_path)
            raise

    def password_hash(self, username: str) -> bytes | None:
        with self._lock:
            record = self._load().get(username)
        return record["password_hash"].encode("utf-8") if record else None

    def exists(self, username: str) -> bool:
        with self._lock:
            return username in self._load()

    def create(self, username: str, password: str) -> bool:
        """Store a new user. Returns False if the user already exists."""
        pw_hash = bcrypt.hashpw(password.encode("utf-8"), bcrypt.gensalt(BCRYPT_COST))
        with self._lock:
            users = self._load()
            if username in users:
                return False
            users[username] = {"password_hash": pw_hash.decode("utf-8")}
            self._save(users)
        return True


class TokenStore:
    """Opaque bearer tokens kept in memory: {token: (username, expires_at)}."""

    def __init__(self):
        self._tokens: dict[str, tuple[str, float]] = {}
        self._lock = threading.Lock()

    def issue(self, username: str) -> str:
        token = secrets.token_hex(TOKEN_ENTROPY_BYTES)
        now = time.time()
        with self._lock:
            # Housekeeping: drop expired tokens.
            for expired in [t for t, (_, exp) in self._tokens.items() if exp < now]:
                del self._tokens[expired]
            self._tokens[token] = (username, now + TOKEN_TTL_SECONDS)
        return token

    def verify(self, token: str) -> str | None:
        """Username that owns the token, or None if it is unknown or expired."""
        with self._lock:
            entry = self._tokens.get(token)
            if entry is None:
                return None
            username, expires_at = entry
            if time.time() > expires_at:
                del self._tokens[token]
                return None
            return username


class LoginThrottle:
    """Lockout after LOGIN_MAX_FAILURES consecutive failures for a username."""

    def __init__(self):
        self._records = defaultdict(lambda: {"count": 0, "locked_until": 0.0})
        self._lock = threading.Lock()

    def is_locked(self, username: str) -> bool:
        with self._lock:
            return self._records[username]["locked_until"] > time.time()

    def failure(self, username: str) -> bool:
        """Record a failure. Returns True if the account has just been locked."""
        with self._lock:
            record = self._records[username]
            record["count"] += 1
            if record["count"] >= LOGIN_MAX_FAILURES:
                record["count"] = 0
                record["locked_until"] = time.time() + LOGIN_LOCKOUT_SECONDS
                return True
            return False

    def success(self, username: str) -> None:
        with self._lock:
            self._records.pop(username, None)


class SignupLimiter:
    """Sliding window of validated sign-up attempts per client IP."""

    def __init__(self):
        self._attempts: dict[str, list[float]] = defaultdict(list)
        self._lock = threading.Lock()

    def _recent(self, ip: str, now: float) -> list[float]:
        self._attempts[ip] = [t for t in self._attempts[ip] if now - t < SIGNUP_WINDOW_SECONDS]
        return self._attempts[ip]

    def exceeded(self, ip: str) -> bool:
        with self._lock:
            return len(self._recent(ip, time.time())) >= SIGNUP_MAX_PER_WINDOW

    def record(self, ip: str) -> None:
        with self._lock:
            now = time.time()
            self._recent(ip, now).append(now)


users = UserStore(USERS_FILE)
tokens = TokenStore()
login_throttle = LoginThrottle()
signup_limiter = SignupLimiter()


def _credentials(body: dict):
    """Extract username/password from a /signup or /login body."""
    if "username" not in body or "password" not in body:
        return None, json_error("Missing fields: 'username' and 'password' are required", 400)
    username, password = body["username"], body["password"]
    if not isinstance(username, str) or not isinstance(password, str):
        return None, json_error("'username' and 'password' must be strings", 400)
    return (username, password), None


# --- Application ---------------------------------------------------------------
app = Flask(__name__)
app.config["MAX_CONTENT_LENGTH"] = settings.MAX_BODY_BYTES
register_error_handlers(app, SERVICE)


@app.route("/signup", methods=["POST"])
def signup():
    ip = client_ip()

    # 1. Rate limit (the 409 answer reveals whether a user exists).
    if signup_limiter.exceeded(ip):
        log.warning("signup rate-limited rid=%s client=%s", request_id(), ip)
        return json_error("Too many sign-up attempts. Try again later.", 429)

    # 2. Validation (400 / 422) before the existence check.
    body, err = parse_json_body()
    if err:
        return err
    creds, err = _credentials(body)
    if err:
        return err
    username, password = creds
    if not settings.USERNAME_RE.match(username):
        return json_error(
            "Username must match ^[a-z0-9_]{3,20}$ (3 to 20 lowercase letters, digits, underscore)",
            422,
        )
    signup_limiter.record(ip)

    # 3. Existence check (409), then storage of the salted hash.
    if users.exists(username) or not users.create(username, password):
        log.info("signup rejected (user exists) rid=%s client=%s user=%s",
                 request_id(), ip, safe(username))
        return json_error("User already exists", 409)

    log.info("signup ok rid=%s client=%s user=%s", request_id(), ip, username)
    return jsonify({"username": username}), 201


@app.route("/login", methods=["POST"])
def login():
    ip = client_ip()
    body, err = parse_json_body()
    if err:
        return err
    creds, err = _credentials(body)
    if err:
        return err
    username, password = creds

    if login_throttle.is_locked(username):
        log.warning("login blocked (account locked) rid=%s client=%s user=%s",
                    request_id(), ip, safe(username))
        return json_error("Too many failed login attempts. Try again later.", 429)

    # Constant-time comparison; same cost whether the user exists or not.
    stored_hash = users.password_hash(username)
    try:
        valid = bcrypt.checkpw(password.encode("utf-8"), stored_hash or _DUMMY_HASH)
    except ValueError:
        valid = False

    if not valid or stored_hash is None:
        locked = login_throttle.failure(username)
        log.warning("login failed rid=%s client=%s user=%s%s", request_id(), ip,
                    safe(username), " (account locked)" if locked else "")
        return json_error(GENERIC_AUTH_ERROR, 401)

    login_throttle.success(username)
    log.info("login ok rid=%s client=%s user=%s", request_id(), ip, username)
    return jsonify({"token": tokens.issue(username)}), 200


@app.route("/internal/verify-token", methods=["POST"])
def verify_token():
    """Token introspection for pokeapi-data.

    Not reachable from outside: the broker never routes /internal/* to this
    service, the firewall only accepts the broker and pokeapi-data, mutual TLS
    is required, and this check rejects any caller other than pokeapi-data
    (answering 404, so the endpoint does not even appear to exist).
    """
    if request.remote_addr != settings.DATA_IP:
        log.warning("internal endpoint called by %s: rejected", request.remote_addr)
        return json_error("Not found", 404)

    body, err = parse_json_body()
    if err:
        return err
    token = body.get("token")
    username = tokens.verify(token) if isinstance(token, str) else None
    if username is None:
        return json_error(INVALID_TOKEN_ERROR, 401)
    return jsonify({"username": username}), 200
