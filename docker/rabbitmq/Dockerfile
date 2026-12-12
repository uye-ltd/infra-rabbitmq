# Wrapper around the upstream RabbitMQ image.
#
# Why wrap it: the infra-ansible executor only runs images carrying a cosign signature whose OIDC
# identity matches THIS repo's ci.yml. Upstream rabbitmq is not signed that way, so we rebuild it
# here, push to GHCR, and sign it in CI.
#
# Wrapping also keeps the service free of host bind mounts: rabbitmq.conf and definitions.json are
# baked in, which makes the broker's topology signed, versioned config.
#
# The registry is spelled out so the base image resolves identically on every builder.
FROM docker.io/rabbitmq:4.3.2-management-alpine

# rabbitmq_management already ships in the -management- variant. The rest are enabled offline so the
# node needs no plugin activation at boot:
#   prometheus        metrics on 15692
#   shovel + _management  move messages between vhosts/brokers (migrations, DLQ replay)
RUN rabbitmq-plugins enable --offline \
      rabbitmq_prometheus \
      rabbitmq_shovel \
      rabbitmq_shovel_management

COPY rabbitmq.conf /etc/rabbitmq/rabbitmq.conf
COPY definitions.json /etc/rabbitmq/definitions.json

LABEL org.opencontainers.image.source="https://github.com/uye-ltd/infra-rabbitmq" \
      org.opencontainers.image.title="uye-rabbitmq" \
      org.opencontainers.image.description="RabbitMQ for UYE infra, deployed by the infra-ansible executor"
