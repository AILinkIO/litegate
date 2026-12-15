# Observability

English | [简体中文](../observability.md)

## Request logs

Every gateway request records its status, protocol, route, credential, upstream model, client, latency, tokens, cost, routing attempts and errors.
The `x-request-id` response header returns the request ID. Message storage and data retention can be configured separately.

When the client disconnects before the gateway has the upstream reply (while queued for a concurrency slot, queued by outbound throttling, waiting for a full retry round, or waiting for upstream
response headers), the gateway stops waiting within about 1s, cancels the upstream request, releases the concurrency slot, tries no further candidates and does not count it toward target health; the log records
`status = 499`, `client_aborted = true`, `error.kind = client_closed`. A non-streaming request that disconnects after the upstream has replied but before the gateway replies
is likewise recorded as 499 and billed for actual usage. A streaming request that disconnects after the stream has started is still recorded as 200 + `client_aborted = true`.

The console can filter by time, route, API key, user, client and failure status. With message storage enabled,
the detail view shows the routing decision and the conversation. When streaming output is ended early by repetition detection or the runaway-reasoning guard, the log carries
`loop_detected` or `reasoning_runaway` (see [Configuration › Streaming keepalive and output guards](configuration.md#streaming-keepalive-and-output-guards)); requests with redaction on carry `redaction`
(counts by type / source, warn-only types, small model status).

For failed requests, `error` also keeps the upstream's own words (`message`), its status and error codes
(`upstream_status`, `code`), its request ID (`request_id`) and the explanation rendered in the console's language (`explain`).
With the `error_explain` setting on, the client sees the same two lines: `upstream: <the upstream's words> (HTTP …, code …, request id …)`
and `litegate: <explanation and what to do>` — see [Configuration › Upstream error explanations](configuration.md#upstream-error-explanations).

## Usage and cost

Token usage is normalized into prompt, cache read, cache write, reasoning and output tokens, then rolled up hourly by API key, user, route,
credential, upstream model and tag. Prices come from the model catalog and can be overridden per model.

## Metrics

Prometheus metrics are exposed at `/metrics`. Once the `metrics_token` runtime parameter is set, scrapers must send a Bearer token.

| Metric | Description |
|---|---|
| `litegate_requests_total{route,format,status}` | Gateway requests |
| `litegate_request_duration_seconds{route,format}` | Request duration histogram |
| `litegate_ttft_seconds{route,format}` | Streaming time-to-first-output histogram |
| `litegate_tokens_total{route,type}` | Tokens, `type` is `input`, `output`, `cache_read`, `cache_write` |
| `litegate_cost_usd_total{route}` | Cost (USD) |
| `litegate_active_streams` | Streaming responses in progress |
| `litegate_upstream_attempts_total{credential,outcome}` | Upstream attempts and outcomes |
| `litegate_cache_requests_total{route,result}` | Response cache lookups: `hit`, `miss` |
| `litegate_rate_limited_total{reason}` | Requests rejected by inbound rate limits, budgets or plan quotas |
| `litegate_credential_inflight{credential}` / `litegate_credential_queued{credential}` | In-flight / queued requests per credential |
| `litegate_cooling_targets` | Upstream targets in cooldown |
| `litegate_out_qpm{credential,model}` | Outbound requests per minute |
| `litegate_out_throttled_total{credential,model}` | Requests held back by adaptive outbound rate limiting |
| `litegate_upstream_timeouts_total{phase}` | Upstream timeouts and limit violations: `first_byte`, `idle`, `total`, `too_large` |
| `litegate_upstream_connections_total{result}` | Upstream connection checkouts: `reused` from the idle pool, `new` freshly opened; reuse ratio = rate(reused) / rate(reused + new) |
| `litegate_http_pool_idle_connections{host}` | Idle connections per upstream host |
| `litegate_client_closed_total{route}` | Requests ended early because the client disconnected (499 before the stream starts, and aborts after it starts) |
| `litegate_classifier_skipped_total{classifier}` | Intent classifications skipped while the classifier is tripped |
| `litegate_redactions_total` | Values replaced before forwarding upstream |
| `litegate_redact_blocked_total{type}` | Requests rejected by a "block" type |
| `litegate_redact_ner_total{result,action}` | Small-model redaction detection: `result` is `found` / `none` / `timeout` / `error`, `action` is `pass` / `rules` / `blocked` |
| `litegate_store_degraded_total{level}` | Storage backlog degradation: `soft`, `hard`; search index backlog drops are `index` |
| `litegate_store_write_errors_total{cask}` | Failed storage batch writes |
| `litegate_otlp_exported_total` / `litegate_otlp_dropped_total` / `litegate_otlp_stripped_total` | Spans exported, dropped, and stripped of bodies by the OTLP exporter |
| `litegate_alert_dropped_total` | Alert notifications dropped because the send queue was full |
| `litegate_vm_memory_bytes{type}`, `litegate_vm_processes`, `litegate_vm_run_queue` | BEAM memory, process count and run queue |

OpenTelemetry metrics reuse the trace exporter's `otlp_endpoint` and `otlp_headers`, and are pushed to the
`/v1/metrics` path under that endpoint.

## Trace export

Set `otlp_endpoint`, set `otlp_headers` if authentication is required, then set `otlp_enabled` to true.
LiteGate exports one trace per request, with one child span per upstream attempt.

Common collectors:

| Collector | OTLP endpoint |
|---|---|
| Langfuse | `https://<host>/api/public/otel` |
| OpenTelemetry Collector | `http://localhost:4318` |

When the client sends a W3C `traceparent`, the request joins that trace. With `otlp_bodies` enabled,
request and response bodies are exported as well, truncated to 256KB.

## Alerts and health

Alert channels support a generic webhook (POST JSON) and Feishu, DingTalk and WeCom group bots; Feishu and DingTalk can use a signing secret. Alert events:

| Event | Trigger |
|---|---|
| `budget` | A key / user / tag budget reaches its threshold |
| `upstream_down` | An upstream target keeps failing |
| `plan_quota` | A subscription plan quota reaches its threshold |
| `balance_low` | A pay-as-you-go balance falls below the value set in the credential option `balance` |
| `catalog_sync_failed` | A models.dev sync failed |
| `login_brute_force` | Repeated failed console logins |
| `redact_ner_failed` | Small-model redaction detection failures within 1 minute reach the threshold (3 by default) |

Rules support thresholds, silence periods, acknowledgement and recovery notifications. The health page summarizes recent upstream failures,
cooldown state, quota state, outbound rate and concurrency load.

upstream_down alerts are subject to the `alert_silence_ms` silence period, and a recovery notification is sent only after `alert_recover_ms` of continuous health;
a failure in the meantime counts as the same outage and does not alert again. The send queue is capped at 1000 entries, and notifications beyond that are recorded as `dropped` in the alert history.
The language of notification text is set by the `alert_language` setting (`zh` / `en`).
Events with no enabled rule are not evaluated at all.

`/health` provides a lightweight service health check:

| State | Response |
|---|---|
| Healthy | 200 `{"status":"ok"}` |
| Storage disk write errors in the last 5 minutes, or still failing consecutively | 200 `{"status":"degraded","store":{...}}` (the gateway keeps forwarding, but logs and conversations may be lost; failed usage and session rollup writes are kept and retried automatically) |
| mnesia not running | 503 `{"status":"unavailable","mnesia":"..."}` |

Request data is written to disk asynchronously by a single writer whose mailbox is off-heap; when the backlog exceeds `store_queue_soft` / `store_queue_hard`, it degrades in tiers,
and the search index is written by a separate process.
