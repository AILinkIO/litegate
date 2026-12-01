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

## Core parameters

| Parameter | Environment variable | Default | Description |
|---|---|---|---|
| HTTP port | `LITEGATE_HTTP_PORT` | `4000` | Listening port for the gateway and console |
| HTTP bind address | `LITEGATE_HTTP_BIND` | `127.0.0.1` | Can be set to `0.0.0.0` in containers or behind a reverse proxy |
| Data directory | `LITEGATE_DATA_DIR` | `data` | Storage root for Mnesia and Bitcask |
| Console login | `LITEGATE_CONSOLE_AUTH` | `false` | Whether the console requires an account login |
| Initial admin password | `LITEGATE_ADMIN_PASSWORD` | Randomly generated | Used to create admin when login is enabled and no accounts exist |
| Encryption master key | `LITEGATE_ENCRYPTION_KEY` | `data/secret.key` | Base64-encoded 32-byte AES-GCM master key |

For the remaining parameters, their defaults, validation rules and descriptions, see the console's "Runtime parameters" page.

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
| `alert_silence_ms` | `1800000` | Within the silence period the same event is notified only once; upstream_down is keyed by target + rule, and a repeat failure within the period sends neither an alert nor a recovery |
| `alert_recover_ms` | `60000` | A recovery notification is sent only after the upstream has gone this long without failing again |
| `alert_language` | `zh` | Language of alert notification titles and bodies: `zh` or `en`, independent of the console UI language |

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

- **Rule-based redaction only**: use neither (`laya_enabled` / `slm_enabled` off, or routes do not pick them). With redaction on (key or route option `redact`), only secrets and the PII categories in `redact_pii` are masked.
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
| `redact_ner` | `true` | With `slm_enabled` on, redaction uses the small model to find names / addresses |
| `redact_ner_timeout_ms` | `3000` | How long to wait for small model detection (2B: ~3.3 s the first time, then ~0.4–1.2 s) |
| `redact_ner_on_fail` | `rules` | On detection timeout or error: `rules` continues with rules only, `block` blocks the request |

Intent classification is one multiple-choice question in a single forward pass: options are single letters and the probability distribution of the first token (`logprobs`) is read; the model generates no text.

Redaction detection reads **only text written by the user** (role = user messages; system prompts, tool results and assistant turns are not sent). Found values are replaced everywhere in the request
with `[[LG_PERSON_N]]` / `[[LG_ADDRESS_N]]` (rule hits stay `[[LG_SECRET_N]]`) and restored before the reply reaches the client.
Results are cached by text hash, so history resent by the client every turn is read only once.

When detection **times out** (messages still unread at `redact_ner_timeout_ms`) or **errors** (service unreachable, HTTP error), the switch `redact_ner_on_fail` decides:

- `rules` (default): redact by rules only this time and send the request as usual; a warning is logged and `litegate_redact_ner_total{action="rules"}` is counted.
- `block`: block the request with 503 and `Retry-After` (seconds = detection timeout rounded up); nothing is sent upstream or billed.

Either way, unread messages keep being read in the background and cached: with `rules` they are covered when the client resends the history; with `block`
they are usually ready when the client retries after `Retry-After` (the OpenAI / Anthropic SDKs retry 503 automatically by default). If the service is down, `block`
blocks every request with redaction on, so turn on `slm_enabled` only when the small model service is actually running; with `rules` a broken service degrades silently, so
configure a "redaction detection failing" alert (event `redact_ner_failed`, notifies when failures within 1 minute reach the threshold, 3 by default).

When `slm_enabled` is turned on (or the URL changes), the detector warms up by sending a short text to every slot so the prompt is cached in llama-server.

Deployment:

```sh
decision/slm/download-model.sh /home/david/apps/slm          # download Qwen3.5-2B and verify it (add 0.8b for the 0.8B model)
docker compose --profile slm up -d                           # start litegate-slm (llama.cpp is compiled on first build)
# turn on the setting slm_enabled (or LITEGATE_SLM_ENABLED=true in deploy/litegate.env); slm_url defaults to http://slm:4002
```

Without compose, see the `docker run` example at the top of `decision/slm/Dockerfile`. Adjust the model directory, threads and slots with compose's
`SLM_MODEL_DIR`, `SLM_MODEL_FILE`, `SLM_THREADS` and `SLM_PARALLEL`. For 0.8B set `SLM_MODEL_FILE=Qwen3.5-0.8B-Q4_K_M.gguf`
and lower `slm_min_prob` to 0.4 (0.8B rarely picks "none of the above" and has low detection recall; see `designs/D07-local-small-model.md`).

## Security

- By default only loopback is bound, which suits local use.
- Before exposing the gateway beyond localhost, create an administrator first and set `console_auth` to true.
- For public deployments, prefer terminating TLS at a reverse proxy and restricting the sources allowed to reach `/console` and `/api`.
- Prefer injecting `LITEGATE_ENCRYPTION_KEY` and `LITEGATE_BACKUP_PASSPHRASE` via environment variables,
  so these secrets never land in the database.
- If the encryption master key is lost, stored upstream credentials can no longer be decrypted.

## Data and backups

The data directory contains the Mnesia configuration, Bitcask runtime data, and the encryption key generated automatically when no master key is set in the environment.
For a full backup, stop the service first, then copy the whole directory.

Automatic configuration backups can be enabled in the console. Backups are written to the configured backup directory at a fixed interval, encrypted with a passphrase,
and rotated according to the number of copies to keep.

### Secure binding (1.1.0 breaking change)

With a non-loopback bind address (such as `0.0.0.0`) and `console_auth` set to `false`, the gateway **refuses to start**,
preventing the admin API (plaintext credentials, middleware configuration) from being exposed to the network without authentication.

Migration options (pick one):
1. Enable console login: set `LITEGATE_CONSOLE_AUTH=true`, and on first start create the administrator with `LITEGATE_ADMIN_PASSWORD`.
2. Bind to a loopback address: set `LITEGATE_HTTP_BIND=127.0.0.1` (with a reverse proxy / tunnel forwarding to the gateway).
3. Explicitly accept the risk: set `LITEGATE_ALLOW_INSECURE_BIND=true` (trusted, isolated networks only).

`/health`, `/metrics` (with token) and `/v1` (API key authentication) are not affected by this check; it only governs whether the admin plane can start.
