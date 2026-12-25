# infra-rabbitmq

Single-node RabbitMQ for the UYE infrastructure. Deployed by the infra-ansible
executor (`infra-ansible/roles/uye_deploy`, `playbooks/rabbitmq.yml`) — every push to `main` rebuilds the
image and signs it with cosign, and the executor verifies and rolls it out. No SSH, no deploy job, no
secrets in GitHub.

- **AMQP** `amqp://rabbitmq:5672` from any container on the `rabbitmq-net` network
- **Management UI** `127.0.0.1:15672` (SSH tunnel only)
- **Prometheus metrics** `127.0.0.1:15692/metrics`
- Topology (`tasks`, `tasks.dlq`, dead-letter policy, the [uyecast/uyeradio topology](#uyecast-and-uyeradio)) is versioned in `docker/rabbitmq/definitions.json`
- Users and permissions are reconciled by the executor every cycle from `rabbitmq/users/*.user`; passwords live in root-owned files under `/etc/uye-deploy/secrets/`

## How it fits together

```
push to main
   │
   ├─► CI: validate  ──►  build wrapper image (buildx)  ──►  push to GHCR  ──►  cosign sign
   │
   └─► server: infra-ansible executor
          │
          ├─ verify cosign signature (this repo's ci.yml identity) and the revision label
          ├─ docker compose up -d --no-deps rabbitmq
          └─ every cycle: reconcile users from the descriptor snapshots and secret files
```

The wrapper image is not cosmetic. The executor refuses to run anything not signed by *this repo's* CI, so
upstream `rabbitmq` cannot be deployed directly. Baking `rabbitmq.conf` and `definitions.json` into that
image also keeps the broker service free of host bind mounts.

## Server setup

Run `infra-ansible/playbooks/rabbitmq.yml`: it seeds the secret files, copies the compose file and user
descriptors, and the executor starts the broker, ensures the administrator and reconciles users. Never
build images on the server.

The GHCR package must be public: https://github.com/orgs/uye-ltd/packages/container/rabbitmq/settings

## Connecting an application

```bash
./scripts/new-app-user.sh my-app '^my-app\..*$'
```

That scaffolds `rabbitmq/users/my-app.user` (no password is generated). Review the permission regexes,
commit, and push. On its next run infra-ansible copies the descriptor and seeds
`RABBITMQ_USER_MY_APP` in `/etc/uye-deploy/secrets/rabbitmq-users.env`; the executor creates the user.
Hand the app its password from that file.

The app reaches the broker over the shared network, with no host port involved:

```yaml
services:
  my-app:
    environment:
      AMQP_URL: amqp://my-app:${MY_APP_AMQP_PASSWORD}@rabbitmq:5672/
    networks: [rabbitmq-net]

networks:
  rabbitmq-net:
    external: true
```

### What a `.user` descriptor looks like

```bash
USER_TAGS=                                  # empty = no management UI/API access
USER_VHOST=/
USER_CONFIGURE='^(tasks|tasks\.dlq)$'       # what the app may declare
USER_WRITE='^(tasks|tasks\.dlx|tasks\.dlq)$'
USER_READ='^(tasks|tasks\.dlq)$'
```

Shape in git, secret in the server file. Both are re-applied every cycle, so the broker converges on
what is declared — including password rotations made through infra-ansible.

## uyecast and uyeradio

The message contract is `docs/contracts/` in the uyebroadcast (uyecast) repository; uyeradio keeps a
copy. Each queue has a `<queue>.dlq`.

| Exchange (topic) | Routing keys | Queue | Published by | Consumed by |
|---|---|---|---|---|
| `uyecast` | `day.*`, `channels` | `uyeradio.schedule` | `uyecast` | `uyeradio` |
| `uyeradio` | `aired.*` | `uyecast.aired` | `uyeradio` | `uyecast` |

- The queues carry their dead-letter **arguments**, not a policy: the contract has both applications
  redeclare them identically, so a change of arguments means deleting the queues.
- Neither user may write to the default exchange (`amq.default`), which would let it publish into
  any queue. So an application can redeclare an existing queue but cannot create a missing one with
  dead-lettering. A restart does not bring a deleted queue back either, because the unchanged
  definitions file is skipped. Re-import it:
  `docker exec rabbitmq rabbitmqctl import_definitions /etc/rabbitmq/definitions.json`
- To declare the whole topology, each user may configure all of it, which includes deleting the
  other side's queues.

## Changing the topology

Edit `docker/rabbitmq/definitions.json`, push. CI rebuilds and signs; the executor restarts the broker,
which re-imports on boot.

Two things to know:

- **Import is additive.** Removing a queue from the file does not remove it from the broker. Delete it
  explicitly: `docker exec rabbitmq rabbitmqctl delete_queue <name>`.
- **Prefer policies over queue arguments** for anything you might want to change later. Queue arguments
  are immutable once declared; the `tasks-dlx` policy attaches dead-lettering to `^tasks$` without baking
  it into the queue.

Check what the broker actually has, as opposed to what the file declares:

```bash
make definitions
```

## Accessing the management UI

Ports are bound to `127.0.0.1`, so nothing is reachable from outside the host.

```bash
make tunnel HOST=ghrunner@server
# ssh -L 15672:127.0.0.1:15672 ghrunner@server
# then browse http://localhost:15672
```

Log in with the admin credentials from `/etc/uye-deploy/secrets/rabbitmq.env`.

## Local development

```bash
cp docker/.env.example docker/.env
make build          # builds the wrapper from docker/rabbitmq/Dockerfile
make up
make init-admin     # a fresh volume has NO users; this creates the administrator
make logs
```

`make init-admin` prints the generated password (or uses `RABBITMQ_ADMIN_PASSWORD` from `docker/.env`).

## Troubleshooting

**Management API returns 401 for everything, `rabbitmqctl list_users` is empty.**
Expected on a fresh data volume. RabbitMQ skips default-user creation whenever a definitions file is
configured to load, which `rabbitmq.conf` does. Run `make init-admin`.

**Queues and users disappeared after a deploy.**
Check `docker exec rabbitmq hostname` — it must print `rabbitmq`. Mnesia stores data under
`/var/lib/rabbitmq/mnesia/rabbit@$HOSTNAME`; if the `hostname:` key is missing from the compose file,
Docker assigns the container ID and every recreate starts from an empty database.

**Messages vanish on restart.**
Durable queues only persist *persistent* messages. Publishers must set `delivery_mode=2`.

**The executor refuses the image.**
Signature or revision-label verification failed. Check `/run/uye-deploy/status.json`, that the image
was built by `ci.yml@refs/heads/main`, and that the GHCR package is public.

## Repository layout

```
docker/docker-compose.yml            the rabbitmq service, rabbitmq-net, rabbitmq-data
docker/.env.example                  host ports, memory limit (no credentials — see CLAUDE.md)
docker/rabbitmq/Dockerfile           wrapper image: plugins, config, topology
docker/rabbitmq/rabbitmq.conf        definitions import, listeners, watermarks
docker/rabbitmq/definitions.json     vhost, exchanges, queues, bindings, policies
rabbitmq/users/*.user                per-app descriptors (shape in git, password in the server secret file)
scripts/init-admin.sh                local dev: create the administrator (idempotent)
scripts/new-app-user.sh              scaffold an app user descriptor
```

## Related

- [infra-ansible](https://github.com/uye-ltd/infra-ansible) — the executor and playbooks that deploy this repo
- [infra-portainer](https://github.com/uye-ltd/infra-portainer) — sibling service repo
