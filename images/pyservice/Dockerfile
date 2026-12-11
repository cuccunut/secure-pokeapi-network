# -----------------------------------------------------------------------------
# pyservice: base image + Python runtime for the three PokeAPI services
# (pokeapi-broker, pokeapi-auth, pokeapi-data).
#
# Dependencies come from the Debian repositories (no pip), so they are updated
# together with the rest of the system.
# -----------------------------------------------------------------------------
ARG PREFIX=netsec-lab4
FROM ${PREFIX}/base

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
        gunicorn \
        python3 \
        python3-bcrypt \
        python3-flask \
        python3-urllib3 \
 && rm -rf /var/lib/apt/lists/*

# Unprivileged account that runs the service. Its home is the state directory,
# the only place where it can write.
RUN useradd --system --user-group --home-dir /var/lib/pokeapi \
        --shell /usr/sbin/nologin pokeapi \
 && install -d -o pokeapi -g pokeapi -m 0700 /var/lib/pokeapi

COPY images/pyservice/rootfs/ /
RUN chmod 0755 /usr/local/sbin/run-service \
 && python3 -m compileall -q /opt/pokeapi/lib

ENV PYTHONPATH=/opt/pokeapi/lib \
    PYTHONDONTWRITEBYTECODE=1

CMD ["run-service"]
