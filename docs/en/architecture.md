# Architecture

English | [简体中文](../architecture.md)

## Overview

LiteGate is an LLM API gateway built on Erlang/OTP. It exposes OpenAI- and Anthropic-compatible APIs,
maps requests onto configurable routes and upstream credentials, and records usage, cost, logs and routing decisions.

The console is mounted at `/console`. The gateway API lives under `/v1` (`chat/completions`, `messages`, `messages/count_tokens`, `responses`,
`embeddings`, `images/generations`, `audio/speech`, `systemone`, `models`, plus Realtime at `/v1/live`) and the admin API under `/api`
(API reference at `GET /api/openapi.json`, rendered on the console's "API docs" page); health checks and metrics are `/health` and `/metrics` respectively.

## Technology choices

| Area | Choice |
|---|---|
| Runtime | Erlang/OTP 27 or later |
| Metadata | Mnesia disc tables |
| Request data | Bitcask (C++23 NIF with embedded libbitcask) |
| HTTP server | Cowboy |
| Upstream HTTP | Gun |
| Redaction core | beamai_privacy (beamai_extra) |
| Console | React, TypeScript, Tailwind CSS, shadcn/ui, ECharts, Vite (building needs Node.js 26+) |

## Applications

| Application | Responsibility |
|---|---|
| `lg_core` | Configuration layers, Mnesia table creation and migrations, encryption, metrics, shared utilities |
| `lg_catalog` | Model catalog sync, user overrides, protocol inference, pricing lookup |
| `lg_provider` | Connection pool, SSE parsing, OpenAI / Anthropic / Responses adapters and protocol conversion, repetition and runaway-reasoning guards, redaction, upstream error explanations, local small model client |
| `lg_router` | Authentication, route resolution, rules and intent classification, attempt ordering, fallback, cooldowns, adaptive outbound rate limiting, quotas and budgets, alerts, middleware, configuration import / export and backups |
| `lg_store` | Request logs, conversations, search, session summaries, hourly usage, response cache, redaction records and data retention |
| `lg_web` | Gateway routes, admin API, account authentication, console assets |

## Request flow

```text
Cowboy
  -> API key authentication
  -> route resolution and rule evaluation
  -> build the upstream attempt order
  -> protocol adaptation and any needed conversion
  -> Gun request to the upstream
  -> streaming or non-streaming response
  -> record usage, logs and traces
```

Route resolution is constrained both by the API key's route allowlist and by the route's own access control. Candidate targets are first grouped by priority,
then ordered within each group by its strategy. A retryable failure moves on to the next candidate; once the client has received response content, there is no further fallback.

## Data model

Mnesia stores configuration and metadata. User overrides are merged on top of the synced model catalog at read time. Upstream credentials store
encrypted keys. Routes reference credentials and upstream model names rather than copying model catalog data.

Bitcask stores high-volume runtime data:

The data lives under `<data_dir>/store/`, one directory per cask:

| Directory | Contents |
|---|---|
| `logs` | Request summaries and routing details |
| `msgs` | Request and response messages (when `record_messages` is on; redacted content when redaction is on) |
| `idx` | Query indexes by API key, route and user, plus the error index |
| `usage` | Hourly usage and cost rollups |
| `search` | Full-text search over request logs |
| `cache` | Response cache (route option `cache_ttl_s`) |
| `responses` | Responses API records (for `previous_response_id` continuation) |
| `alerts` | Alert history |
| `sessions` | Aggregated session state |
| `redact` | Redaction "by value" records (HMAC digests only) |

Writes are batched by a single writer, and search indexing runs in its own process. Reads flush the relevant casks first, so query results include requests that just finished.

## Console

The console is a React single-page app whose build output is served by `lg_web`, available in Chinese and English. The sidebar has four groups:

- **Overview**: dashboard, routing view (live routing decisions), Playground (test chats, images, speech and protocol conversion);
- **Gateway configuration**: model catalog, upstream credentials, routes, upstream health, middleware, alerts, API keys, integration guide;
- **Data**: request logs, sessions, usage, redaction;
- **System**: users (when login is enabled), runtime parameters, API docs.

Accounts are either administrators or regular users. Regular users can manage only their own API keys and see only their own requests and usage.
