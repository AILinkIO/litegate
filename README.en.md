# LiteGate

English | [简体中文](README.md)

LiteGate is a unified LLM API gateway built on Erlang/OTP, compatible with both the OpenAI and Anthropic API formats.
It provides multi-credential routing, failover, quota control, rule and intent routing, session stickiness, adaptive outbound rate limiting,
sensitive-data redaction, upstream error explanations, streaming repetition and runaway-reasoning guards, usage billing and an admin console.

**Dashboard**: request and token trends, upstream quotas and budgets, 429 throttling status

![Dashboard](docs/screenshots/dashboard.png)

**Upstream health**: credential cooldowns, throttling and outbound rate (RPM)

![Upstream health](docs/screenshots/health.png)

**Routes**: target priorities, fallback chains and rule counts

![Routes](docs/screenshots/routes.png)

**Integrations**: client configuration for Claude Code, Codex and opencode

![Integrations](docs/screenshots/integrations.png)

## Documentation

| Document | Contents |
|---|---|
| [Architecture](docs/en/architecture.md) | Components, request flow, data model and console |
| [Configuration](docs/en/configuration.md) | Configuration layers, runtime parameters, local models, redaction, security and backups |
| [Routing](docs/en/routing.md) | Route matching, fallback, strategies, rules, cooldowns, route and credential options |
| [Integrations](docs/en/integrations.md) | OpenAI, Anthropic, Claude Code, Codex, opencode and SDK tests |
| [Observability](docs/en/observability.md) | Logs, usage, metrics, tracing, alerts and health |
| [Deployment](docs/en/deploy.md) | systemd and Docker deployment, operations, backups, upgrades and multiple instances |
| [Development](docs/en/development.md) | Local build, tests, checks and project layout |
| [Changelog](CHANGELOG.en.md) | Version changes and breaking changes |

## Requirements

- Erlang/OTP 27 or later, rebar3
- CMake, a C++23 compiler, `libicu-dev`, git
- Node.js 26 or later (to build the console)

## Quick start

```sh
rebar3 compile
cd web
npm install
npm run build
cd ..
rebar3 shell
```

Open `http://localhost:4000/console` and follow the setup guide:

1. Sync the model catalog
2. Add upstream credentials
3. Create a route
4. Create an API key

The console is available in Chinese and English; switch with the language button in the top bar (it defaults to the browser language).

Send an OpenAI-format request:

```sh
curl http://localhost:4000/v1/chat/completions \
  -H "Authorization: Bearer lgk-..." \
  -H "Content-Type: application/json" \
  -d '{"model": "<route-name>", "messages": [{"role": "user", "content": "hi"}]}'
```

For Anthropic clients, point the base URL at `http://localhost:4000` and pass the same gateway key in `x-api-key`.

## Docker

The image is built in three stages (console frontend → Erlang release → slim runtime). State lives in `/data` inside the container,
and runtime parameters are passed as `LITEGATE_*` environment variables.

```sh
docker build -t litegate .
docker run -d --name litegate -p 4000:4000 -v litegate-data:/data \
  -e LITEGATE_CONSOLE_AUTH=true -e LITEGATE_ADMIN_PASSWORD='<at least 8 characters>' litegate
```

Deploying with compose (recommended; configuration is read from `deploy/litegate.env`, see `deploy/litegate.env.example` for a template; the host data directory defaults to `./data/litegate`, change it with `LITEGATE_HOST_DATA_DIR`, e.g. in a `.env` file at the repository root):

```sh
docker compose build --build-arg GIT_SHA=$(git rev-parse --short HEAD)
docker compose up -d
docker compose logs -f
```

Upgrade with `deploy/upgrade.sh`: it stops the old container gracefully, starts the new image, waits for the health check and rolls back automatically on failure; see [Deployment · Docker deployment and upgrades](docs/en/deploy.md#docker-deployment-and-upgrades).

Optional local small model (intent classification and redaction of names / addresses, see [Configuration · Local models](docs/en/configuration.md#local-models-laya-and-the-small-model)):

```sh
decision/slm/download-model.sh ./data/slm
docker compose --profile slm up -d      # then turn on the setting slm_enabled (URL defaults to http://slm:4002)
```

Inside the container the gateway listens on `0.0.0.0`, so console login must be enabled: `LITEGATE_CONSOLE_AUTH=true`,
with `LITEGATE_ADMIN_PASSWORD` creating the admin account on first start. With a non-loopback bind and login disabled the gateway refuses to start,
unless you explicitly accept the risk with `LITEGATE_ALLOW_INSECURE_BIND=true` (trusted, isolated networks only).
