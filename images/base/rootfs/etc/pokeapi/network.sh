#!/bin/sh
# Default routing for a regular node: Docker sets the host (x.x.x.1) as the
# default gateway; replace it with the router (x.x.x.2) so that every packet
# leaving the node's network crosses the router and its firewall.
# NODE_GATEWAY is set in each node's Dockerfile. The router overrides this file.
set -eu

if [ -n "${NODE_GATEWAY:-}" ]; then
    ip route replace default via "$NODE_GATEWAY"
fi
