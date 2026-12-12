#!/usr/bin/env bash
# Scaffolds a RabbitMQ user descriptor (rabbitmq/users/<app>.user). No password is generated or
# stored here: after the descriptor is merged and copied to the server, infra-ansible seeds the
# password into /etc/uye-deploy/secrets/rabbitmq-users.env (RABBITMQ_USER_<UPPER_SNAKE>) and the
# executor creates the user.
#
# Usage: ./scripts/new-app-user.sh <app-name> [queue-pattern]
#
# The descriptor it writes is a starting point — edit the permission regexes before committing.
set -euo pipefail

APP_NAME="${1:-}"
QUEUE_PATTERN="${2:-^${1:-}$}"

[ -z "$APP_NAME" ] && { echo "Usage: $0 <app-name> [queue-pattern]"; exit 1; }
case "$APP_NAME" in
  -h|--help) echo "Usage: $0 <app-name> [queue-pattern]"; exit 0 ;;
  -*|*-|*[!a-z0-9-]*) echo "Error: app name must be kebab-case (a-z, 0-9, inner hyphens)." >&2; exit 1 ;;
esac

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DESCRIPTOR="$REPO_ROOT/rabbitmq/users/${APP_NAME}.user"

if [ -f "$DESCRIPTOR" ]; then
  echo "Descriptor already exists: $DESCRIPTOR — left untouched (password rotated)"
else
  cat > "$DESCRIPTOR" <<EOF
# User descriptor for ${APP_NAME}. Shape here; the password is seeded on the server by infra-ansible.
# Applied by the executor on every cycle. See rabbitmq/users/go-worker.user for a
# worked example with a dead-letter queue.
USER_TAGS=

USER_VHOST=/

USER_CONFIGURE='${QUEUE_PATTERN}'
USER_WRITE='${QUEUE_PATTERN}'
USER_READ='${QUEUE_PATTERN}'
EOF
  echo "Created descriptor: $DESCRIPTOR"
fi

echo ""
echo "RabbitMQ user descriptor: ${APP_NAME}"
echo ""
echo "Next:"
echo "  1. Review the permission regexes in $DESCRIPTOR"
echo "  2. Commit and push, then run the infra-ansible rabbitmq playbook: it copies the descriptor"
echo "     and seeds RABBITMQ_USER_<UPPER_SNAKE> in /etc/uye-deploy/secrets/rabbitmq-users.env."
echo "     Hand the app its password from that server file; it connects with"
echo "       amqp://${APP_NAME}:<password>@rabbitmq:5672/"
echo "  3. Join the network from the app's compose file:"
echo "       networks:"
echo "         rabbitmq-net:"
echo "           external: true"
