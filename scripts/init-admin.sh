#!/usr/bin/env bash
# Local development: creates the RabbitMQ administrator in the running container. Idempotent: if
# the user already exists, it does nothing and exits 0.
#
# Why this exists at all: RabbitMQ inserts RABBITMQ_DEFAULT_USER only when the node is virgin AND no
# definitions file is configured to load. rabbitmq.conf configures one, so a fresh node comes up with
# no users and the management API answers 401 to everything.
#
# On the server this is not used: the infra-ansible executor ensures the admin from
# /etc/uye-deploy/secrets/rabbitmq.env (RABBITMQ_ADMIN_USER, RABBITMQ_ADMIN_PASSWORD).
#
# Usage: ./scripts/init-admin.sh
#   RABBITMQ_ADMIN_USER      administrator name (default: admin)
#   RABBITMQ_ADMIN_PASSWORD  password; otherwise read from docker/.env, otherwise generated and printed
set -euo pipefail

ADMIN_USER="${RABBITMQ_ADMIN_USER:-admin}"
CONTAINER="${RABBITMQ_CONTAINER:-rabbitmq}"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_FILE="${REPO_ROOT}/docker/.env"

rmqctl() { docker exec -i "$CONTAINER" rabbitmqctl "$@"; }

if ! docker inspect "$CONTAINER" >/dev/null 2>&1; then
  echo "Error: container '$CONTAINER' is not running. Start it with 'make up' first." >&2
  exit 1
fi

if rmqctl -q list_users --formatter=json 2>/dev/null | grep -q "\"user\":\"${ADMIN_USER}\""; then
  echo "Administrator '${ADMIN_USER}' already exists — nothing to do."
  exit 0
fi

PASSWORD="${RABBITMQ_ADMIN_PASSWORD:-}"
if [ -z "$PASSWORD" ] && [ -f "$ENV_FILE" ]; then
  PASSWORD="$(sed -n 's/^RABBITMQ_ADMIN_PASSWORD=//p' "$ENV_FILE" | head -n 1)"
fi
printed=false
if [ -z "$PASSWORD" ]; then
  # Hex, so the password stays alphanumeric: it ends up in AMQP URIs and Basic auth headers, where
  # '/' and '@' would need percent-encoding. 16 bytes = 128 bits of entropy.
  # (`tr -dc ... </dev/urandom | head -c 32` looks equivalent but dies with SIGPIPE under pipefail.)
  PASSWORD="$(openssl rand -hex 16)"
  printed=true
fi

rmqctl add_user "$ADMIN_USER" "$PASSWORD"
rmqctl set_user_tags "$ADMIN_USER" administrator
rmqctl set_permissions -p / "$ADMIN_USER" '.*' '.*' '.*'
echo "Created administrator '${ADMIN_USER}'."

if [ "$printed" = true ]; then
  echo "Generated password (shown once): ${PASSWORD}"
fi
