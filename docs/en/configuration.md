# Configuration

English | [简体中文](../configuration.md)

## Configuration layers

Effective values are read in the following order of precedence:

1. Runtime parameters in Mnesia, editable from the console.
2. `LITEGATE_<parameter name>` environment variables.
3. `sys.config` application environment.
4. Defaults in code.

Only parameters declared in `lg_config` can be read or written, so a misspelled parameter never silently does nothing.

Resolved values from the runtime-parameter and environment-variable layers are cached in memory: console edits and configuration imports invalidate the corresponding
cache entries immediately, while environment variables are read only on first access and require a restart after changing.

Environment variable values are converted by the type of the parameter's default (surrounding whitespace is ignored): integers; decimals (such as `0.5`; the integer form `1` works too);
booleans (`1` / `true` / `yes` / `on` are true, `0` / `false` / `no` / `off` are false, case-insensitive);
parameters with a fixed set of values accept only those values (`out_rate_wait`: `queue` / `fail`; `alert_language`: `zh` / `en`; `redact_ner_on_fail`: `rules` / `block`); everything else is a string.
A value that cannot be converted has no effect: a warning is written to the startup log (`ignoring invalid environment variable LITEGATE_…`, naming the expected type or allowed values)
and the parameter falls back to `sys.config` or its default. Console edits and configuration imports apply the same type checks (decimal parameters also accept integers; values of the wrong type are rejected / skipped).

## Core parameters

| Parameter | Environment variable | Default | Description |
|---|---|---|---|
| HTTP port | `LITEGATE_HTTP_PORT` | `4000` | Listening port for the gateway and console (restart required) |
| HTTP bind address | `LITEGATE_HTTP_BIND` | `127.0.0.1` | Can be set to `0.0.0.0` in containers or behind a reverse proxy (restart required) |
| Data directory | `LITEGATE_DATA_DIR` | `data` | Storage root for Mnesia and Bitcask (restart required) |
| Request body limit | `LITEGATE_MAX_BODY_BYTES` | `33554432` | Client request body limit (32MB); larger bodies get 413 |
| Console login | `LITEGATE_CONSOLE_AUTH` | `false` | Whether the console requires an account login |
| Allow insecure bind | `LITEGATE_ALLOW_INSECURE_BIND` | `false` | Start even with a non-loopback bind and login disabled; see "Secure binding" below |
| Initial admin password | `LITEGATE_ADMIN_PASSWORD` | Randomly generated | When login is enabled and no account exists yet, `admin` is created with it at startup; if unset or shorter than 8 characters a random password is generated and written to the startup log |
| Encryption master key | `LITEGATE_ENCRYPTION_KEY` | `<data_dir>/secret.key` | Base64-encoded 32-byte AES-GCM master key; when unset, `secret.key` in the data directory is read or generated |
| Backup passphrase | `LITEGATE_BACKUP_PASSPHRASE` | empty | Encryption passphrase for automatic configuration backups (≥ 8 bytes) |

The console's "Runtime parameters" page lists every parameter with its effective value, source (runtime / environment / sys.config / default) and description; parameters read only at startup are marked "Restart required"
(`http_bind`, `http_max_connections`, `tls_*`, `slm_concurrency`; `data_dir` and `http_port` are read-only and shown grayed out).
The tables below list the defaults by topic.

### Upstream requests, fallback and queueing

| Parameter | Default | Description |
|---|---|---|
| `upstream_connect_timeout_ms` | `10000` | Upstream connect timeout |
| `user_agent` | `BeamAI LiteGate` | User-Agent of outbound requests (upstream calls, quota queries, catalog sync, ...); a User-Agent in the credential's custom headers wins; empty sends none |
| `route_max_attempts` | `3` | Maximum upstream targets tried per request (including fallbacks) |
| `route_cooldown_ms` | `10000` | Base cooldown of a failed target, doubling on repeat failures; an exhausted quota cools down until its reset time, insufficient balance for 30 minutes |
| `queue_limit` / `queue_wait_ms` | `32` / `30000` | When a credential's concurrency (credential option `max_concurrency`) is full: maximum queued requests per credential and maximum wait; a timeout returns 429 |
| `patience_ms` / `patience_rounds` | `2000` / `1` | When every candidate is busy (5xx, timeout, network error, short rate limit) and the client has received nothing yet, how long to wait before a whole new round and how many rounds; `patience_ms = 0` disables it |
| `probe_interval_ms` | `0` | Active upstream probe interval; 0 disables it |
| `plan_poll_interval_ms` | `300000` | Subscription plan quota polling interval; 0 queries only after requests and on manual refresh |
| `balance_poll_interval_ms` | `1800000` | Pay-as-you-go key balance polling interval; 0 queries only after requests and on manual refresh |

### Streaming keepalive and output guards

| Parameter | Default | Description |
|---|---|---|
| `stream_hold_ms` | `15000` | When waiting for the upstream to start streaming takes longer than this, send the client 200 and a keepalive comment first so it does not time out |
| `stream_hold_max_ms` | `300000` | Total wait before the stream starts (including queueing and candidate fallback); past it no new candidate is tried and the request ends with 504; 0 means unlimited |
| `keepalive_ms` | `15000` | After the stream starts, write a keepalive comment to the client when the upstream sends nothing for this long |
| `loop_repeat` | `30` | Repetition detection: output ends when the same fragment at the tail (≥ 8 bytes, containing text) repeats N times in a row, or the same line appears N times within the last 2×N lines |
| `reasoning_guard_tokens` | `16000` | Runaway-reasoning guard: output ends when the model has reasoned for about N tokens in a row (estimated at 4 bytes / token) without any answer text or tool call; 0 disables it |

Repetition detection and the runaway-reasoning guard share the route option `loop_guard` (on by default; set it to `false` on a route to turn both off there). They apply only to streaming
paths that are not native Responses pass-through; the reasoning count resets as soon as answer text or a tool call appears. When output is ended early:

- OpenAI / Anthropic clients see a length stop (`finish_reason = length` / `stop_reason = max_tokens`);
- Responses clients (such as Codex) get `response.failed` with `error.code` `model_repetition` (repetition) or `reasoning_runaway` (runaway reasoning),
  and an `error.message` starting with `litegate:` that explains why (language follows `Accept-Language`); the client shows it and can retry. The failed response is not stored and cannot be used as `previous_response_id`;
- the request log carries `loop_detected = true` (repetition) or `reasoning_runaway = true` (runaway reasoning), and the detail page explains it next to "Finish reason".

### Model catalog (models.dev)

| Parameter | Default | Description |
|---|---|---|
| `catalog_url` | `https://models.dev/api.json` | Model catalog data URL |
| `catalog_sync_interval_ms` | `0` | Automatic sync interval; 0 disables it; a runtime change applies from the next round (including turning it on from 0) |
| `catalog_fetch_timeout_ms` | `900000` | Response timeout for fetching the catalog from `catalog_url` (15 minutes); raise it for slow networks or large files |
| `catalog_import_timeout_ms` | `900000` | Processing timeout for importing `api.json` (console upload or after a sync) (15 minutes); raise it for large files |

Syncs and imports run one at a time; the in-progress state is stored, so the console still shows it after you leave the page and come back. Syncing, importing or writing custom / override models
while a task is running returns `409 catalog_busy`. A network sync that would delete more than 30% of the existing models is treated as truncated upstream data, aborted and recorded as a failed sync
(raising the `catalog_sync_failed` alert); manual imports are not limited. User overrides (custom models, price overrides) are never touched by a sync.

### Rule routing and intent classification

| Parameter | Default | Description |
|---|---|---|
| `intent_timeout_ms` | `8000` | Overall intent classification timeout; on timeout this round does not match by intent and routes as usual |
| `timezone_offset_min` | `480` | Time zone offset (minutes, 480 = UTC+8) used by the rules' "hours" condition and by reset times in error explanations |
| `laya_enabled` / `laya_url` | `true` / `http://laya:4001` | Local Laya switch and URL; see "Local models" below |
| `laya_min_prob` / `laya_timeout_ms` | `0.7` / `2000` | Minimum probability for a Laya match and its timeout (should be shorter than `intent_timeout_ms`) |
| `decision_min_prob` / `decision_timeout_ms` | `0.7` / `3000` | Minimum probability and timeout for the decision model (`intent_engine = systemone`) |

The local small model's `slm_*` parameters are under "Small model settings" below.

### Adaptive outbound rate limiting

| Parameter | Default | Description |
|---|---|---|
| `out_rate_enabled` | `true` | Counts outbound requests per `{credential, model}` over the last minute and tightens the rate with AIMD when the upstream returns 429 |
| `out_rate_factor` | `0.7` | On the first 429 the cap = measured rate × this factor; repeat offences halve it |
| `out_rate_min_rpm` | `6` | The learned cap never goes below this |
| `out_rate_recovery_ms` | `120000` | When this long has passed since the last 429 / last raise and a request succeeds, the cap grows by 10%; it is lifted entirely once it reaches 1.5× the rate at the 429, or after 4× this long without a 429 once it is back to that rate |
| `out_rate_wait` | `queue` | At the cap: `queue` (wait for the rate window to roll, then proceed) or `fail` (429 immediately) |

The credential option `max_rpm` is a static cap; the effective cap is the smaller of the learned cap and `max_rpm`.

### Tracing export and metrics

| Parameter | Default | Description |
|---|---|---|
| `otlp_enabled` | `false` | Enable OTLP/HTTP trace export |
| `otlp_endpoint` | empty | Collector base URL (`/v1/traces` is appended), e.g. `http://localhost:4318` or Langfuse's `https://<host>/api/public/otel` |
| `otlp_headers` | empty | Extra request headers, comma-separated `k=v`, values may be percent-encoded (a space is `%20`) |
| `otlp_bodies` | `false` | Export request and reply content (truncated to 256KB) |
| `otlp_queue_max_bytes` | `67108864` | Export queue byte limit (64MB): above half, request bodies are stripped first; above the limit the oldest entries are dropped |
| `otlp_metrics_enabled` / `otlp_metrics_interval_ms` | `false` / `60000` | OTLP metrics export switch and push interval (minimum 5000) |
| `metrics_token` | empty | When non-empty, `/metrics` requires `Authorization: Bearer <token>` |

### Data retention and backups

| Parameter | Default | Description |
|---|---|---|
| `record_messages` | `true` | Record request messages and replies |
| `log_retention_days` | `30` | Days to keep request logs, conversations and search indexes; 0 keeps them forever |
| `usage_retention_days` | `400` | Days to keep hourly usage rollups; 0 keeps them forever |
| `backup_enabled` | `false` | Automatic configuration backups |
| `backup_interval_h` / `backup_keep` | `24` / `14` | Backup interval (hours) and number of copies kept |
| `backup_passphrase` | empty | Backup encryption passphrase (≥ 8 bytes); backups fail while it is empty; prefer `LITEGATE_BACKUP_PASSPHRASE` |

### Console, TLS and middleware

| Parameter | Default | Description |
|---|---|---|
| `session_ttl_ms` | `604800000` | Console login lifetime (7 days) |
| `tls_enabled` | `false` | Start an extra HTTPS listener (alongside the plain one, on the same bind address); restart required |
| `tls_port` | `443` | HTTPS port (restart required) |
| `tls_cert_file` / `tls_key_file` | empty | PEM certificate and private key paths; must be readable when TLS is on, otherwise startup fails (restart required) |
| `middleware_plugin_dir` | empty | Middleware plugin directory (`*.beam` and `<app>/ebin/*.beam`), empty means `<data_dir>/plugins`; see `examples/middleware/README.md` |

### Timeouts, limits and shutdown

| Parameter | Default | Description |
|---|---|---|
| `upstream_timeout_ms` | `300000` | Timeout waiting for upstream response headers / the first streaming chunk; for non-streaming responses, the body read has this deadline from when the request is sent |
| `stream_idle_timeout_ms` | `120000` | After the first streaming chunk, the stream ends if the gap between chunks exceeds this value (504, phase=idle); upstream ping comment frames count as data |
| `stream_max_ms` | `1800000` | Total stream duration limit (from stream start); once exceeded, the stream ends with an error frame even if the upstream is still sending (phase=total) |
| `upstream_max_body_bytes` | `67108864` | Limit on non-streaming upstream response bodies; once exceeded, reading stops, the connection is discarded and 502 is returned without fallback (phase=too_large) |
| `sse_max_event_bytes` | `8388608` | Buffer limit for a single unfinished SSE event; once exceeded, the upstream is aborted and the stream ends with an error frame (phase=too_large) |
| `upstream_pool_idle_max` | `128` | Maximum idle connections kept in the pool per upstream host (scheme + host + port); extra connections are closed asynchronously when returned; raise it under high peak concurrency to avoid re-handshaking on the next wave |
| `http_max_connections` | `16384` | Connection limit per listener (restart required) |
| `shutdown_drain_ms` | `20000` | Maximum time to wait for in-flight requests to finish on shutdown |
| `store_queue_soft` / `store_queue_hard` | `5000` / `50000` | Storage writer backlog thresholds for degradation: above soft, conversations, search documents and the response cache are dropped; above hard, only usage is kept |
| `alert_silence_ms` | `1800000` | Alert silence period: upstream_down (keyed by target + rule; a repeat failure within the period sends neither an alert nor a recovery), redact_ner_failed (per rule) and catalog_sync_failed are notified only once within it; budget, plan_quota and balance_low deduplicate by their own periods / state and are not affected |
| `alert_recover_ms` | `60000` | A recovery notification is sent only after the upstream has gone this long without failing again |
| `alert_language` | `zh` | Language of alert notification titles and bodies: `zh` or `en`, independent of the console UI language |

### Upstream error explanations

| Parameter | Default | Description |
|---|---|---|
| `error_explain` | `true` | An upstream error the client receives is written in two lines: first `upstream: <the upstream's words> (HTTP 403, code …, request id …)` (only the codes its words don't already say), then `litegate: <explanation and what to do>` (left out when there is none). Context-length errors are rewritten the way the client's protocol says them: OpenAI / Responses get 400 + `invalid_request_error` + `context_length_exceeded`, Anthropic gets 400 + `invalid_request_error` with `prompt is too long` in the message, so the client compacts and retries. An upstream error body in the client's own protocol keeps every other field; only `error.message` changes. The gateway's own errors (network, timeouts, a web page instead of an API reply) read `litegate: <explanation> (<original message>)`. `false` forwards upstream errors as they came |
| `error_show_credential` | `false` | Start the first line with the credential's name; by default it says `upstream`, keeping credential names from clients |

Explanations follow the request's `Accept-Language`: Chinese when the first language starts with `zh`, English otherwise or when it is absent.

With `error_explain` on, also:

- **An upstream that rejects the credential (401 / 403) reaches the client as 502 + `api_error`**, its second line saying it was litegate's stored
  upstream credential that was refused, not the client's API key (before, the 401 was passed on and clients took their own key for invalid);
- an exhausted balance, a used-up plan quota (with its reset time, in local time by `timezone_offset_min`), a model this upstream doesn't serve,
  a region restriction, rate limiting (with the `Retry-After` seconds), a busy upstream, a request body too large and a model the upstream retired
  each get a sentence; GLM Coding Plan (1308 / 1310 / 1113) and MiniMax (2056 / 1008) are said more precisely by their error codes;
- when every fallback failed, one line per candidate follows (at most 4; with `error_show_credential` on they name the credential);
- a route with no available target (503) says its targets are all disabled or retired by their upstream.

The listener idle timeout is fixed at `upstream_timeout_ms + 60s` (sending data also resets it) and is not configurable on its own: idle keep-alive time between
HTTP/1.1 requests is governed by cowboy's `request_timeout` (5s), while HTTP/2 idle timing is per connection and must exceed the upstream timeout.

## Local models: Laya and the small model

Both local models are optional standalone services, not part of the gateway image:

| | Laya (`decision/laya/`) | Local small model (`decision/slm/`) |
|---|---|---|
| Service | ggmlc `laya serve` (TypeSafe System One API) | llama.cpp `llama-server` (OpenAI-compatible API), Qwen3.5-2B by default, 0.8B optional |
| Intent classification | Route method "Local Laya" (`intent_engine = laya`) | Route method "Local small model" (`intent_engine = slm`) |
| Redaction | ⛔ Not supported: it only answers choice and yes/no questions and cannot say where a name / address is | ✅ Finds person names and street addresses in user messages |
| Switch / URL | `laya_enabled` (on by default) / `laya_url` (default `http://laya:4001`) | `slm_enabled` (off by default) / `slm_url` (default `http://slm:4002`) |
| compose | `docker compose --profile laya up -d` | `docker compose --profile slm up -d` |

Combine them as needed:

- **Rule-based redaction only**: use neither (`laya_enabled` / `slm_enabled` off, or routes do not pick them). With redaction on (key or route option `redact`), only the types enabled on the Redaction page are masked by rules.
- **Laya for intents + small model for redaction**: run both services and turn on `slm_enabled`; routes use "Local Laya", and the small model adds names / addresses to redaction.
- **Small model only**: run only the small model service and turn on `slm_enabled`; routes use "Local small model", and one service does both intent classification and redaction detection.

Without the small model, model-based redaction is unavailable (Laya cannot do it); rule-based redaction works as before.

### Small model settings

| Setting | Default | Description |
|---|---|---|
| `slm_enabled` | `false` | Master switch: the small model is used for intents and redaction only when on; start the service first |
| `slm_url` | `http://slm:4002` | llama-server URL; the default is the slm service in compose, change it for a standalone deployment |
| `slm_model` | empty | Model name sent in requests; leave empty when only one model is loaded |
| `slm_min_prob` | `0.6` | Minimum probability for an intent match (tuned for 2B; use 0.4 with 0.8B, and ideally calibrate on your own data) |
| `slm_timeout_ms` | `3000` | Intent classification timeout; on timeout the fallback classifier route is asked |
| `slm_concurrency` | `2` | Concurrent redaction detection requests; match llama-server `-np` (`SLM_PARALLEL` in the container) (restart required) |

The detection switch, time limit and timeout / error handling are set on the console Redaction page (see Redaction below); the old settings `redact_ner`, `redact_ner_timeout_ms` and `redact_ner_on_fail` are deprecated.

Intent classification is one multiple-choice question in a single forward pass: options are single letters and the probability distribution of the first token (`logprobs`) is read; the model generates no text.

Redaction detection reads **only text written by the user** (role = user messages; system prompts, tool results and assistant turns are not sent). Found values are replaced everywhere in the request
with `[[LG_PERSON_N]]` / `[[LG_ADDRESS_N]]` (rule hits are named by type, e.g. `[[LG_EMAIL_N]]`) and restored before the reply reaches the client.
Results are cached by text hash, so history resent by the client every turn is read only once.

When detection **times out** (messages still unread at the time limit set on the Redaction page) or **errors** (service unreachable, HTTP error), the "On timeout or error" setting decides:

- `rules` (default): redact by rules only this time and send the request as usual; a warning is logged and `litegate_redact_ner_total{action="rules"}` is counted.
- `block`: block the request with 503 and `Retry-After` (seconds = detection timeout rounded up); nothing is sent upstream or billed.

Either way, unread messages keep being read in the background and cached: with `rules` they are covered when the client resends the history; with `block`
they are usually ready when the client retries after `Retry-After` (the OpenAI / Anthropic SDKs retry 503 automatically by default). If the service is down, `block`
blocks every request with redaction on, so turn on `slm_enabled` only when the small model service is actually running; with `rules` a broken service degrades silently, so
configure a "redaction detection failing" alert (event `redact_ner_failed`, notifies when failures within 1 minute reach the threshold, 3 by default).

When `slm_enabled` is turned on (or the URL changes), the detector warms up by sending a short text to every slot so the prompt is cached in llama-server.

Deployment:

```sh
decision/slm/download-model.sh ./data/slm                    # download Qwen3.5-2B and verify it (add 0.8b for the 0.8B model)
docker compose --profile slm up -d                           # start litegate-slm (llama.cpp is compiled on first build)
# turn on the setting slm_enabled (or LITEGATE_SLM_ENABLED=true in deploy/litegate.env); slm_url defaults to http://slm:4002
```

Without compose, see the `docker run` example at the top of `decision/slm/Dockerfile`. Adjust the model directory, threads and slots with compose's
`SLM_MODEL_DIR`, `SLM_MODEL_FILE`, `SLM_THREADS` and `SLM_PARALLEL`. For 0.8B set `SLM_MODEL_FILE=Qwen3.5-0.8B-Q4_K_M.gguf`
and lower `slm_min_prob` to 0.4 (0.8B rarely picks "none of the above" and has low detection recall; see `designs/D07-local-small-model.md`).

## Redaction

The console page "Data › Redaction" (admins) manages redaction in one place. Settings live in the `redact_config` setting (JSON, included in
config export / import / backups); API: `GET / PUT /api/redact/config`, `GET /api/redact/types`, `POST /api/redact/preview`. Design: `designs/D08-redaction-center.md`.

- **Scope**: off / per API key or route (default; key / route option `redact`) / all chat requests.
- **Types**: detection is beamai_privacy (22 built-in types in three groups: secrets, personal information, network & devices). Each group has a master switch;
  each type has its own switch and action: **mask**, **warn** (sent as-is, counted only) or **block** (the request gets a 400 naming the types).
  LiteGate's own `lgk-` keys and GitHub `gho_`-style tokens are recognized too. Masked values can use `format = shape` for the secret group,
  `BANK_CARD`, `ID_NUMBER`, `IBAN` and custom types. The upstream sees a fake with the same prefix, length and character classes; it is restored from the mapping
  in replies. The shape key is derived per API key, so replacements are stable across requests and isolated between keys. Conflicts (for example the fake already
  appears in the original request) fall back to a placeholder. `EMAIL`, `PHONE` and similar types cannot use it, so a fake cannot become someone else's real address.
- **Word list**: fixed words, assignable to any type (default "Custom words", `WORD`), optionally case-insensitive / whole-word. **Never redact**: values sent as-is even when
  detected (`*` wildcard; values shaped like API keys are still masked).
- **Custom types**: your own code (e.g. `EMPLOYEE_ID`) and name, detected by regexes (optional group, Luhn / length checks), cue words ("Employee ID: A10293" masks only
  the value) or word lists; any match counts. Every sample must be matched when saving. Up to 64.
- **Local small model**: when on (also needs `slm_enabled`) it finds names / addresses in user messages; its time limit and what to do on timeout or error
  (continue with rules / block with 503) are set here.
- **Overview / By value**: "Overview" shows, for today / 7 / 30 days, the number of masked values, requests, distinct values and warnings, a per-day chart,
  per-type counts, a Sankey chart for sources (API keys) to destinations (upstream credentials / models) (`flows`; top 8 on each side with the rest merged as
  "Other"; narrow screens keep the two-column rankings; clicking a link or node filters the requests below), and a per-request list (filter by group, local model,
  key or upstream; click to open the request). Counts come from the hourly usage rollups, not from scanning logs. "By value" lists each masked value: type, leading characters,
  length, number of requests, first / last seen and the last key / upstream. **Original values are never stored**, only an HMAC digest (key derived from the
  master key, used only to recognize the same value). Kept for `log_retention_days`, up to 100,000 rows; nothing is written while "Redaction records" is off.
  API: `GET /api/redact/summary`, `/api/redact/requests`, `/api/redact/values`. Requests rejected by a "block" type are not logged; they are counted in
  `litegate_redact_blocked_total{type}`.
- **Try it**: runs detection on some text with the current (including unsaved) settings and shows hits, what goes upstream and the restored text; nothing is stored or counted.

Placeholders carry the type: `[[LG_<TYPE>_<N>]]`, e.g. `[[LG_EMAIL_1]]`, `[[LG_API_KEY_2]]`, `[[LG_EMPLOYEE_ID_3]]`; the same value gets the same placeholder within
a request and is restored before the reply reaches the client. With format-preserving mode the mapping is fake → original; whole replies, JSON tool arguments
(including escaped newlines) and streaming tail holds are supported.

The old settings `redact_pii`, `redact_rules`, `redact_ner`, `redact_ner_timeout_ms` and `redact_ner_on_fail` are deprecated: while `redact_config` is empty an
equivalent config is derived from them (the categories in `redact_pii` on, each `redact_rules` entry becomes a regex custom type `CUSTOM_N`); after saving once on the
Redaction page they no longer apply.

## Security

- By default only loopback is bound, which suits local use.
- Before exposing the gateway beyond localhost, enable console login: in the console create an administrator on the Users page first, then set the runtime parameter `console_auth` to true (it is refused while no usable administrator exists);
  or start with the environment variable `LITEGATE_CONSOLE_AUTH=true`, which creates `admin` when no account exists.
- For public deployments, prefer terminating TLS at a reverse proxy and restricting the sources allowed to reach `/console` and `/api`.
- Prefer injecting `LITEGATE_ENCRYPTION_KEY` and `LITEGATE_BACKUP_PASSPHRASE` via environment variables,
  so these secrets never land in the database.
- If the encryption master key is lost, stored upstream credentials can no longer be decrypted.

## Data and backups

The data directory contains the Mnesia configuration, Bitcask runtime data, and the encryption key generated automatically when no master key is set in the environment.
For a full backup, stop the service first, then copy the whole directory.

Automatic configuration backups can be enabled in the console (`backup_enabled`). Backups are written to `<data_dir>/backups/` every `backup_interval_h` hours,
encrypted with `backup_passphrase` (or `LITEGATE_BACKUP_PASSPHRASE`) and rotated to keep `backup_keep` copies; a backup can also be taken by hand in the console
(`POST /api/backups`). A backup holds the same content as a configuration export: credentials, routes, gateway keys, limits, budgets, model catalog overrides, runtime parameters, users, alert channels and rules;
it does not include interaction data such as request logs and usage, nor the models.dev catalog. Upstream keys are re-encrypted with a key derived from the passphrase, so a backup can be imported on a machine with a different master key.

### Secure binding (1.1.0 breaking change)

With a non-loopback bind address (such as `0.0.0.0`) and `console_auth` set to `false`, the gateway **refuses to start**,
preventing the admin API (plaintext credentials, middleware configuration) from being exposed to the network without authentication.

Migration options (pick one):
1. Enable console login: set `LITEGATE_CONSOLE_AUTH=true`, and on first start create the administrator with `LITEGATE_ADMIN_PASSWORD`.
2. Bind to a loopback address: set `LITEGATE_HTTP_BIND=127.0.0.1` (with a reverse proxy / tunnel forwarding to the gateway).
3. Explicitly accept the risk: set `LITEGATE_ALLOW_INSECURE_BIND=true` (trusted, isolated networks only).

The check runs before the HTTP listener starts; when it refuses, no listener starts at all (`/health` and `/v1` are unavailable too) and the startup log explains how to migrate.
With `allow_insecure_bind = true` the gateway starts as usual and only logs a warning.
