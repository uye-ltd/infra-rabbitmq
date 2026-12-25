# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Purpose

Single-node RabbitMQ for the UYE infrastructure, deployed by the infra-ansible executor
(`infra-ansible/roles/uye_deploy`, `playbooks/rabbitmq.yml`). This repo holds the compose stack, a
wrapper image carrying the broker config and topology, CI that builds + cosign-signs it, and
declarative user descriptors. The executor reconciles users every cycle (`rabbitmqctl` via
`docker exec`, passwords on stdin) and ensures the admin. Passwords live in root-owned files under
`/etc/uye-deploy/secrets/` (`rabbitmq.env`, `rabbitmq-users.env`), seeded by Ansible.

## Architecture

- `docker/docker-compose.yml` — one `rabbitmq` service on the `rabbitmq-net` bridge. AMQP (5672),
  management UI (15672) and prometheus metrics (15692) are bound to `127.0.0.1`.
- `docker/rabbitmq/` — the wrapper image. `Dockerfile` (`FROM docker.io/rabbitmq:4.3.2-management-alpine`),
  `rabbitmq.conf` and `definitions.json` (topology).
- `rabbitmq/users/*.user` — per-app descriptors with only `USER_TAGS`, `USER_VHOST`,
  `USER_CONFIGURE`, `USER_WRITE`, `USER_READ` (bare or single-quoted values). The password key is
  `RABBITMQ_USER_<UPPER_SNAKE of the filename>` in `rabbitmq-users.env`.
- `scripts/init-admin.sh` — local development only: creates the administrator on a fresh volume.
- `scripts/new-app-user.sh` — scaffolds a `.user` descriptor (no password handling).
- `.github/workflows/ci.yml` — `validate` (compose config, definitions JSON, script + descriptor syntax)
  on GitHub-hosted runners; `build` (docker buildx + cosign) also on GitHub-hosted runners, gated on `validate`
  and `push` only.

## Server layout

Ansible copies the compose file and user descriptors to root-owned locations on the server; there is
no server checkout. Never run `make build` or `make up` on the server.

## Common commands

```bash
make up          # docker compose up -d (builds the wrapper on first local run)
make down
make build       # rebuild the wrapper image
make init-admin  # local dev: create the administrator (idempotent; required on a fresh data volume)
make logs        # follow broker logs
make status      # compose ps
make definitions # what the RUNNING broker has: queues, their policies, and all policies
make tunnel HOST=user@server   # print the SSH tunnel command for the management UI
```

## Key design decisions

- **A node with a definitions file never creates a default user.** RabbitMQ inserts
  `RABBITMQ_DEFAULT_USER` only when the node is virgin *and* nothing is configured to load definitions.
  `rabbitmq.conf` configures `definitions.local.path`, so a fresh volume boots with **zero users** and the
  management API answers 401 to everything. `scripts/init-admin.sh` creates the administrator via
  `rabbitmqctl` locally (the executor does it on the server). Do not add `RABBITMQ_DEFAULT_USER`/`_PASS` back to the compose
  file — they are silently ignored here.
- **`hostname: rabbitmq` is load-bearing.** Mnesia stores everything under
  `/var/lib/rabbitmq/mnesia/rabbit@$HOSTNAME`. Without the pinned hostname Docker uses the container ID,
  and since the executor recreates the container on every image update, the broker would boot against an
  empty database each time. Silent data loss.
- **Wrapper image for signing.** The executor only runs images whose cosign identity matches this
  repo's CI workflow (`ci.yml@refs/heads/main`) and whose `org.opencontainers.image.revision` label
  equals the commit SHA, so upstream `rabbitmq` can't flow through it directly. We rebuild it
  (`FROM docker.io/rabbitmq`) and sign in `ci.yml`.
- **The `rabbitmq` service must have NO host bind mounts.** `rabbitmq.conf` and `definitions.json`
  are baked into the image — which is why topology changes require an image rebuild and a deploy.
  Runtime config comes via `docker/.env`/the executor; state via the `rabbitmq-data` named volume.
- **Topology is baked; users are reconciled.** `definitions.json` cannot carry users, because that means
  password hashes in a public repo — and permissions can't be declared there either, since they reference
  users. So vhosts/exchanges/queues/bindings/policies import at boot, while users + permissions are
  applied by the executor every cycle.
- **Definitions import is additive.** Deleting a queue from `definitions.json` does not delete it from a
  running broker. Use `rabbitmqctl delete_queue`. `make definitions` shows actual state, not declared.
- **Dead-lettering via policy, not queue arguments.** Queue arguments are immutable after declaration, so
  `x-dead-letter-exchange` baked into a queue definition could never be changed without deleting the
  queue. The `tasks-dlx` policy attaches the same behaviour and can be edited freely. Exception: the
  `uyeradio.schedule` and `uyecast.aired` queues use arguments, because their contract has both apps
  redeclare them (README "uyecast and uyeradio"). Their users must not get write on `amq.default`.
- **Generate passwords with `openssl rand -hex 16`.** The obvious
  `tr -dc 'A-Za-z0-9' </dev/urandom | head -c 32` aborts these scripts: `head` closes the pipe, `tr` takes
  SIGPIPE, and `set -o pipefail` turns that into exit 141. Hex also keeps passwords free of `/` and `@`,
  which would need percent-encoding inside AMQP URIs.
- **The server pulls; it never builds.** The
  `build:` key exists for local development only — using it on the server would run an unsigned local image
  under the `ghcr.io/uye-ltd/rabbitmq:latest` tag, defeating the signature check.
- **GHCR package must be public** so the server can pull it without credentials.
- **No `delayed_message_exchange`.** The community `.ez` would be downloaded at build time from a CDN that
  geo-blocks the server's IP.

## Connecting an app

```bash
./scripts/new-app-user.sh my-app '^my-app\..*$'
```

Commit the generated `rabbitmq/users/my-app.user` and push. On its next run infra-ansible copies it
and seeds the password (`RABBITMQ_USER_MY_APP`); the executor creates the user. Hand the app its
password from `/etc/uye-deploy/secrets/rabbitmq-users.env`.
The app's compose file joins the external network:

```yaml
networks:
  rabbitmq-net:
    external: true
```

and connects to `amqp://my-app:<password>@rabbitmq:5672/`.

## GitHub Actions secrets required

None. CI uses only the automatic `GITHUB_TOKEN` (GHCR login + cosign registry auth). Deployment is done by the
infra-ansible executor on the server; no SSH keys are stored in GitHub.
