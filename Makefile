# =============================================================================
#  Network Security - Lab 4: distributed Secure PokeAPI
#
#    make build       build every image (creates the PKI and SSH keys first)
#    make run         create the networks and start every node, in order
#    make stop        stop and remove the containers and the networks
#    make run-tests   run the automated test-suite against the running system
#
#  Settings (override on the command line, e.g. `make run API_PORT=8443`):
# =============================================================================
DOCKER    ?= docker
PREFIX    ?= netsec-lab4
BIND_ADDR ?= 0.0.0.0
API_PORT  ?= 5000
SSH_PORT  ?= 2222

SHELL := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c
.DEFAULT_GOAL := help

SECRETS := secrets
CA_CERT := $(SECRETS)/pki/ca.crt

# Start order: the router first (connectivity), then the central log server,
# the back-end services, the broker that depends on them and the staff nodes.
NODES := router logs pokeapi-auth pokeapi-data pokeapi-broker work jump
NETWORKS := dmz internal-srv internal-dev

# Options shared by every node: an init process (signals, zombie reaping) and
# NET_ADMIN, needed to set the routes and load the nftables rule set.
RUN_OPTS := --detach --init --cap-add NET_ADMIN --pids-limit 512

# Docker >= 28 chooses the default gateway of a multi-homed container by
# priority: make sure the router's uplink (default bridge) wins.
GW_LOW = $(shell $(DOCKER) network connect --help 2>/dev/null | grep -q -- '--gw-priority' && echo '--gw-priority -1')

# $(call start_node,<name>,<network>,<ip>)
define start_node
$(DOCKER) run $(RUN_OPTS) --name $(1) --hostname $(1) --network $(2) --ip $(3) $(PREFIX)/$(1) >/dev/null
@echo "   $(1) started ($(3) on $(2))"
endef

.PHONY: help build secrets run stop run-tests clean

help: ## Show this help
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F ':.*## ' '{ printf "  make %-10s %s\n", $$1, $$2 }'

# -----------------------------------------------------------------------------
build: ## Build all the images (generates the PKI and SSH keys if missing)
	@echo ">> Building the base image"
	$(DOCKER) build -t $(PREFIX)/base -f images/base/Dockerfile .
	@$(MAKE) --no-print-directory secrets
	@echo ">> Building the Python service image"
	$(DOCKER) build -t $(PREFIX)/pyservice --build-arg PREFIX=$(PREFIX) -f images/pyservice/Dockerfile .
	@for node in $(NODES); do \
	    echo ">> Building $$node"; \
	    $(DOCKER) build -t $(PREFIX)/$$node --build-arg PREFIX=$(PREFIX) -f images/$$node/Dockerfile . ; \
	done
	@echo ">> Build complete"

secrets: ## Generate the CA, node certificates and SSH keys (only if missing)
	@if [ ! -f $(SECRETS)/.generated ]; then \
	    echo ">> Generating the PKI and SSH keys in $(SECRETS)/"; \
	    rm -rf $(SECRETS) && mkdir -m 0700 $(SECRETS); \
	    $(DOCKER) run --rm --network none --entrypoint /bin/bash \
	        -e BROKER_EXTRA_SANS="$(BROKER_EXTRA_SANS)" \
	        -v "$(CURDIR)/$(SECRETS):/out" -v "$(CURDIR)/scripts:/scripts:ro" \
	        $(PREFIX)/base /scripts/gen-secrets.sh /out $$(id -u) $$(id -g); \
	fi
	@scripts/render-ssh-config.sh $(SSH_PORT)

# -----------------------------------------------------------------------------
run: ## Create the networks and start all the nodes
	@for node in $(NODES); do \
	    $(DOCKER) image inspect $(PREFIX)/$$node >/dev/null 2>&1 \
	        || { echo "Image $(PREFIX)/$$node not found: run 'make build' first"; exit 1; }; \
	done
	@echo ">> Creating the networks"
	$(DOCKER) network create --driver bridge --subnet 10.0.1.0/24 --gateway 10.0.1.1 dmz >/dev/null
	$(DOCKER) network create --driver bridge --subnet 10.0.2.0/24 --gateway 10.0.2.1 internal-srv >/dev/null
	$(DOCKER) network create --driver bridge --subnet 10.0.3.0/24 --gateway 10.0.3.1 internal-dev >/dev/null
	@echo ">> Starting the nodes"
	@# The router is created on Docker's default bridge (its uplink, where the
	@# ports are published) and attached to the three networks before it starts.
	$(DOCKER) create --init --cap-add NET_ADMIN --pids-limit 512 --name router --hostname router \
	    --sysctl net.ipv4.ip_forward=1 --sysctl net.ipv4.conf.all.send_redirects=0 \
	    --publish $(BIND_ADDR):$(API_PORT):5000 --publish $(BIND_ADDR):$(SSH_PORT):22 \
	    $(PREFIX)/router >/dev/null
	$(DOCKER) network connect $(GW_LOW) --ip 10.0.1.2 dmz router
	$(DOCKER) network connect $(GW_LOW) --ip 10.0.2.2 internal-srv router
	$(DOCKER) network connect $(GW_LOW) --ip 10.0.3.2 internal-dev router
	$(DOCKER) start router >/dev/null
	@echo "   router started (10.0.1.2, 10.0.2.2, 10.0.3.2 + uplink)"
	$(call start_node,logs,internal-dev,10.0.3.4)
	$(call start_node,pokeapi-auth,internal-srv,10.0.2.3)
	$(call start_node,pokeapi-data,internal-srv,10.0.2.4)
	$(call start_node,pokeapi-broker,dmz,10.0.1.4)
	$(call start_node,work,internal-dev,10.0.3.3)
	$(call start_node,jump,dmz,10.0.1.3)
	@echo ">> Waiting for the API on https://localhost:$(API_PORT)"
	@for i in $$(seq 1 60); do \
	    if curl -fsS --max-time 2 --cacert $(CA_CERT) https://localhost:$(API_PORT)/version >/dev/null 2>&1; then \
	        echo ">> System ready: API https://localhost:$(API_PORT)  |  SSH localhost:$(SSH_PORT) (see README)"; \
	        exit 0; \
	    fi; \
	    sleep 1; \
	done; \
	echo "The API did not answer in 60 s: check 'docker logs pokeapi-broker'"; exit 1

stop: ## Stop and remove the containers and the networks
	@echo ">> Removing the containers"
	-@$(DOCKER) rm -f $(NODES) >/dev/null 2>&1 || true
	@echo ">> Removing the networks"
	-@$(DOCKER) network rm $(NETWORKS) >/dev/null 2>&1 || true

run-tests: ## Run the test-suite (API end-to-end + infrastructure)
	@API_URL=https://localhost:$(API_PORT) CA_CERT=$(CA_CERT) SSH_CONFIG=$(SECRETS)/ssh/config \
	    DOCKER=$(DOCKER) PREFIX=$(PREFIX) tests/run-tests.sh

# -----------------------------------------------------------------------------
clean: stop ## Remove the containers, networks, images and generated secrets
	-@$(DOCKER) rmi $(addprefix $(PREFIX)/,$(NODES) pyservice base) >/dev/null 2>&1 || true
	rm -rf $(SECRETS)
