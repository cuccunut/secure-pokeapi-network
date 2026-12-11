"""Logging for the PokeAPI services.

Messages go to the local rsyslog daemon (facility local0, written to
/var/log/pokeapi.log and forwarded to the central log server) and to stderr
(``docker logs``). Passwords and tokens are never logged.
"""
import logging
import logging.handlers
import re
import sys

_UNSAFE_CHARS = re.compile(r"[^A-Za-z0-9_.:/%@+=,-]")


def safe(value, limit: int = 64) -> str:
    """Neutralise a client-controlled value before writing it to a log.

    Only a conservative set of characters is kept and the length is bounded:
    a client cannot inject new log lines or forge entries (for example, fake
    lines that would make fail2ban ban someone else).
    """
    text = _UNSAFE_CHARS.sub("?", str(value)[:limit])
    return text or "-"


def get_logger(service: str) -> logging.Logger:
    logger = logging.getLogger(service)
    if logger.handlers:
        return logger

    logger.setLevel(logging.INFO)
    logger.propagate = False

    try:
        syslog = logging.handlers.SysLogHandler(
            address="/dev/log", facility=logging.handlers.SysLogHandler.LOG_LOCAL0
        )
        syslog.setFormatter(logging.Formatter(f"{service}[%(process)d]: %(message)s"))
        logger.addHandler(syslog)
    except OSError:
        print(f"{service}: syslog is not available, logging to stderr only", file=sys.stderr)

    stderr = logging.StreamHandler(sys.stderr)
    stderr.setFormatter(logging.Formatter(f"%(asctime)s {service} %(levelname)s %(message)s"))
    logger.addHandler(stderr)
    return logger
