.PHONY: up down build logs status tunnel definitions init-admin

COMPOSE = docker compose -f docker/docker-compose.yml
RABBITMQ_MGMT_PORT ?= 15672

up:
	$(COMPOSE) up -d

down:
	$(COMPOSE) down

build:
	$(COMPOSE) build --pull

logs:
	$(COMPOSE) logs -f rabbitmq

status:
	$(COMPOSE) ps

# Local development: create the administrator. A node that loads a definitions file never creates a default user, so a
# fresh volume has none at all. Idempotent — safe to re-run.
init-admin:
	bash scripts/init-admin.sh

# Print the SSH tunnel command for reaching the localhost-bound management UI.
# Usage: make tunnel HOST=user@server
tunnel:
	@echo "ssh -L $(RABBITMQ_MGMT_PORT):127.0.0.1:$(RABBITMQ_MGMT_PORT) $(HOST)"
	@echo "then browse: http://localhost:$(RABBITMQ_MGMT_PORT)"

# Show the topology the running broker actually has, which is not necessarily what
# definitions.json says: the import is additive and never deletes.
definitions:
	$(COMPOSE) exec rabbitmq rabbitmqctl list_queues name arguments policy
	$(COMPOSE) exec rabbitmq rabbitmqctl list_policies

