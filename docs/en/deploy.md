# Deployment

English | [简体中文](../deploy.md)

## Build

A single host can run LiteGate in two ways: a release package under systemd (from this section on), or Docker / docker compose (see "Docker deployment and upgrades" below).

The build machine needs: Erlang/OTP ≥ 27, rebar3 (3.14+), CMake, a C++23 compiler, `libicu-dev`, Node.js ≥ 26 and git (2.25+; dependencies are fetched by sparse checkout of a subdirectory).

```sh
scripts/release.sh
# Runs npm ci && npm run build for the console, then rebar3 as prod tar
# Output: _build/prod/rel/litegate/litegate-<version>.tar.gz (version from the release in rebar.config; includes ERTS, Erlang need not be installed on the target)
```

The target machine must match the build machine's CPU architecture, glibc and libicu major version (the release contains native code for the bitcask NIF and ERTS),
and needs the runtime libraries installed: `libicu`, `libstdc++`, `openssl`, `ca-certificates` (system CA certificates are required to reach HTTPS upstreams).

## Installation

```sh
sudo useradd --system --home-dir /var/lib/litegate --shell /usr/sbin/nologin litegate
sudo mkdir -p /opt/litegate /etc/litegate
sudo tar -xzf litegate-<version>.tar.gz -C /opt/litegate

sudo cp deploy/litegate.env.example /etc/litegate/litegate.env
sudo chmod 600 /etc/litegate/litegate.env
# Edit /etc/litegate/litegate.env; setting LITEGATE_ENCRYPTION_KEY is recommended (openssl rand -base64 32)

sudo cp deploy/litegate.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now litegate
```

### Deployment modes

- **Local trial**: keep the default `LITEGATE_HTTP_BIND=127.0.0.1`, allowing access from this machine only. You can try it out without login first:
  open `http://127.0.0.1:4000/console` and finish the setup.
- **Internal service**: set `LITEGATE_HTTP_BIND` to the host's internal address, or to `0.0.0.0` with a firewall allowing only
  trusted subnets. A non-loopback bind requires console login or the gateway refuses to start: while still on loopback, create an administrator on the "Users" page and set the
  `console_auth` runtime parameter to true, then change the bind address; or set `LITEGATE_CONSOLE_AUTH=true` and `LITEGATE_ADMIN_PASSWORD` in `/etc/litegate/litegate.env`
  so that `admin` is created on first start.
- **Public service**: login must be enabled with a strong initial password; prefer terminating TLS at a reverse proxy and restricting the sources that can reach `/console` and `/api`.
  Inside a container keep `LITEGATE_HTTP_BIND=0.0.0.0`, and let host port mapping, the firewall or the reverse proxy decide what is exposed.

## Operations

| Task | Command |
|---|---|
| Status / logs | `systemctl status litegate`, `journalctl -u litegate -f` |
| Attach to the running node | `sudo -u litegate env HOME=/var/lib/litegate ERL_EPMD_ADDRESS=127.0.0.1 /opt/litegate/bin/litegate remote_console` |
| Health check | `curl http://localhost:4000/health` |
| Metrics | `curl http://localhost:4000/metrics` (Bearer required when `metrics_token` is set) |

### Shutdown and resource limits

- On SIGTERM the listener is suspended first, and in-flight requests get up to `shutdown_drain_ms` (default 20s) to finish, during which HTTP/1.1 responses carry
  `connection: close`; then the listener is closed and storage does a final flush. systemd's `TimeoutStopSec` and compose's
  `stop_grace_period` must be at least 60s (already configured in `deploy/litegate.service` and `docker-compose.yml`).
- The file descriptor limit is 65536 (systemd `LimitNOFILE`, compose `ulimits.nofile`), matching `+Q 65536` in vm.args.
- mnesia runs as permanent: if mnesia exits on its own, the whole node exits and is restarted by systemd / docker;
  while mnesia is not running, `/health` returns 503.

## Backups

All state lives in `/var/lib/litegate`: `mnesia/` (configuration), `store/` (logs, usage, search), `secret.key` (the master key when
`LITEGATE_ENCRYPTION_KEY` is not set; if lost, stored upstream keys cannot be decrypted) and `.erlang.cookie`. Stop the service and copy the whole directory.

## Upgrading

```sh
sudo systemctl stop litegate
sudo rm -rf /opt/litegate && sudo mkdir /opt/litegate
sudo tar -xzf litegate-<new-version>.tar.gz -C /opt/litegate
sudo systemctl start litegate
```

mnesia schema upgrades run automatically at startup (`lg_schema`); the data directory needs no changes. Before upgrading, a backup is written automatically to
`<data_dir>/mnesia-backup-v<N>-<ts>.bup` (only once per version). Upgrade progress is recorded per table, so after a crash midway a restart picks up and finishes the job.

Derived storage data (hourly usage totals and cost breakdowns, the error log index, response cache / Responses expiry indexes) is backfilled automatically by the janitor
in the background after upgrading: it starts about 10 seconds after startup, recomputes historical usage hour by hour, decodes logs to fill the error index and scans the cache to fill the expiry index;
it can be interrupted and resumed, and may take several minutes on large datasets. Until backfill completes, the overview, `errors_only` queries and budget rebuilds use the original paths, with identical results.
Existing key and value formats are unchanged, so you can downgrade directly to the previous version (the new derived data is ignored); upgrading again after a downgrade automatically fills in data written during the downgrade.

### Upgrading to Bitcask 12

When upgrading from LiteGate `1.1.1` to a version that includes this change, the storage engine moves from Bitcask `6.6.0` to `12.0.1`. KV-only casks (logs, conversations, usage,
cache, etc.) work as is; only the full-text search derived index in `store/search` cannot be carried over past Bitcask `8.1.0`. After stopping the service,
move the search BM25 / checkpoint derived files out of the data directory as a backup; on startup they are rebuilt automatically from the retained raw search documents:

```sh
sudo systemctl stop litegate
backup=/var/lib/litegate/search-index-pre-12
sudo install -d -m 700 "$backup"
root=/var/lib/litegate/store/search
for name in bm25.ckpt bm25.ckpt.prev docmap.ckpt docmap.ckpt.prev index.manifest field.schema bm25_segments; do
    if [ -e "$root/$name" ]; then
        sudo mv "$root/$name" "$backup"/
    fi
done
sudo systemctl start litegate
```

Do not move or delete `*.bitcask.data`, `bitcask.meta`, `kv.oki.*` or the write lock file; they are the raw search documents,
the analyzer configuration and the KV index respectively. The rebuild touches only `store/search` and does not affect log or usage data; the first startup may take extra
CPU / time to rebuild BM25. If some derived files do not exist, just skip them. Delete the backup directory once search works correctly on the new version.

## Security notes

- The console requires no login by default (`console_auth = false`): anyone who can reach the HTTP port can manage upstream keys, routes and API keys.
  The service binds only `127.0.0.1` by default; when bound to a non-loopback address without login enabled it refuses to start, unless `LITEGATE_ALLOW_INSECURE_BIND=true`
  is set, in which case it starts and a security warning appears in the startup log and at the top of the console.
  If the port is exposed, enable login (first create an administrator on the "Users" page, then set the `console_auth` runtime parameter to true),
  and use a firewall / reverse proxy to restrict the sources that can reach `/console` and `/api`.
- The node name is fixed at `litegate@127.0.0.1` (mnesia data is bound to the node name, so hostname changes have no effect; `rebar3 shell` uses the same node name,
  and eunit uses `litegate_test@127.0.0.1`); the Erlang distribution port and epmd listen only on localhost, and the cookie is generated automatically at `$HOME/.erlang.cookie`.
- Opening an existing data directory under a different node name refuses to start (`node_name_mismatch`) and does not rewrite any data. If you really need to rename, stop the service and run:
  `erl -noshell -pa /opt/litegate/lib/*/ebin -name <new-name> -mnesia dir '"<data-dir>/mnesia"' -eval "ok = lg_schema:rename_node('<old-name>'), halt()."`;
  the original directory is kept as `mnesia.pre-rename-<timestamp>` and can be deleted once everything checks out.

## Docker deployment and upgrades

The repository's `Dockerfile` builds in three stages (`node:26-trixie-slim` builds the console → `erlang:28` builds the release → `debian:trixie-slim` runtime).
The image starts `/opt/litegate/bin/litegate foreground`, keeps state in `/data` inside the container, and its `HEALTHCHECK` probes `/health`.
Inside the container the gateway listens on `0.0.0.0`, so console login must be enabled (or explicitly waived; see [Configuration › Secure binding](configuration.md#secure-binding-110-breaking-change)).

docker compose is recommended:

```sh
cp deploy/litegate.env.example deploy/litegate.env   # set LITEGATE_CONSOLE_AUTH=true, LITEGATE_ADMIN_PASSWORD, LITEGATE_ENCRYPTION_KEY, ...
docker compose build --build-arg GIT_SHA=$(git rev-parse --short HEAD)
docker compose up -d
```

- The image tag is `litegate:${LITEGATE_IMAGE_TAG}`, defaulting to the release version in `rebar.config`;
- the host data directory is `LITEGATE_HOST_DATA_DIR` (default `./data/litegate`), the port `LITEGATE_HTTP_PORT` (default 4000),
  and the container uid / gid `LITEGATE_UID` / `LITEGATE_GID` (default 1000; must be able to read and write the data directory); these can go into a `.env` file at the repository root;
- `stop_grace_period: 60s` and `ulimits.nofile: 65536` are already set (see "Shutdown and resource limits" above);
- optional services: `--profile slm` (local small model) and `--profile laya` (local Laya); see [Configuration › Local models](configuration.md#local-models-laya-and-the-small-model).

### Upgrading with `deploy/upgrade.sh`

Build the new image with `docker compose build` first, then run:

```sh
./deploy/upgrade.sh [NEW_TAG]          # defaults to the release version in rebar.config
./deploy/upgrade.sh --rollback OLD_TAG  # switch back to an old image by hand
```

The script reads the `.env` file at the repository root to find the port to probe: matching the port mapping `${LITEGATE_HTTP_PORT:-4000}:4000` in `docker-compose.yml`,
it uses the host port `LITEGATE_HTTP_PORT` (a shell environment variable takes precedence over `.env`, as in compose; 4000 when neither is set; in the `address:port` form it probes that address, with `0.0.0.0` probed as `127.0.0.1`).
`deploy/litegate.env` is the container's environment, does not affect the host port mapping, and is not read by the script (the container always listens on 4000, so do not set `LITEGATE_HTTP_PORT` there). It then:

1. checks that the image `litegate:<NEW_TAG>` exists (and exits if that tag is already running);
2. stops the old container gracefully with `docker compose stop litegate` (in-flight requests drain within `stop_grace_period`) and waits 5 more seconds (`DRAIN_WAIT`) for the port to be released;
3. starts the new container with `LITEGATE_IMAGE_TAG=<NEW_TAG>` and probes `http://127.0.0.1:<host port>/api/version` once a second for up to 180 seconds (`READY_WAIT`;
   a new container takes about 90–100 seconds before it listens);
4. once healthy, prints the version the API reports; on timeout it rolls back to the old tag automatically (again waiting up to 180 seconds), and exits with an error if the rollback fails too, needing manual intervention.

The old image is kept, so `--rollback` can switch back at any time (the rollback probes the same host port).

## Multi-instance deployment

All limits and state are currently **node-local** (in a single node's memory); when scaling out horizontally, the global quota ≈ N × the configured value.

### Per-node state

| State | Module | Storage | Scaling behavior |
|---|---|---|---|
| Inbound RPM/TPM/concurrency | `lg_limiter` | ETS | Counted independently per node; global ≈ N × configured value |
| Upstream concurrency gate | `lg_conc` | ETS | Queued independently per node; actual upstream concurrency ≈ N × max_concurrency |
| Budget counters | `lg_budget` | ETS (in-memory accumulation) | Accumulated independently per node; rebuilt for the current week and month from this node's hourly usage rollups at startup |
| Cooldown table | `lg_cooldown` | ETS | Independent per node (an upstream cooling down on one node does not affect others) |
| Session stickiness | `lg_affinity` | ETS | Independent per node (stickiness breaks if the load balancer has no affinity) |
| Outbound throttle Cap | `lg_out_rate` | ETS | Learned independently per node; the upstream actually sees ≈ N × Cap |
| Response cache | `lg_store` (`cache` cask) | bitcask | Separate directory per node, not shared |
| Login rate limiting | `lg_login_guard` | ETS | Independent per node |
| Console sessions | `lg_users` | mnesia (`lg_session` table) | Can be cluster-synced (mnesia config table); tokens are per node |

### Scaling configuration

For an N-instance deployment, configure each node's inbound rate limits at 1/N (otherwise the upstream actually sees N × the original value);
divide the upstream `max_concurrency` by N likewise. The outbound throttle Cap is learned independently per node and needs no manual scaling.

### Data directory

The bitcask `data_dir` **cannot be shared between nodes** (each instance needs its own directory on local disk).
mnesia config tables (routes, credentials, API keys, etc.) can be cluster-synced via `mnesia:change_config(+extra_db_nodes)`.

### Load balancer considerations

- Upstream session stickiness relies on the session ID between the client and the gateway (`X-LiteGate-Session`, etc.),
  so the front load balancer must apply session affinity on this header, otherwise stickiness breaks across nodes.
- WebSocket / SSE long-lived connections require the load balancer to support long connection timeouts (greater than `upstream_timeout_ms`).

### Global rate limiting (roadmap)

Cross-node global counting is on the roadmap (it needs an external counter backend such as Redis) and is not promised in the current version.
