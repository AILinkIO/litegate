# Routing

English | [简体中文](../routing.md)

## Route matching

The gateway matches the request's model name in this order:

1. Exact route name.
2. Route alias.
3. Wildcard route with the longest prefix.

An API key can restrict which routes it may call, and a route can restrict which API keys may access it. A request goes through only when both sides allow it.

## Targets and fallback

A route contains multiple targets; each target maps the route model to one credential and one upstream model. Targets are grouped by ascending priority,
and ordered within each group by the configured strategy. On a fallback-eligible failure, the next candidate is tried.

Fallback-eligible failures include rate limiting, upstream or gateway timeouts, network errors, upstream credential authentication failures, exhausted quotas and 5xx responses.
4xx responses that indicate the request itself is invalid are returned straight to the client. A streaming request can fall back only before any content has been sent to the client.

## Same-priority strategies

| Strategy | Value | Behavior |
|---|---|---|
| Weighted random | `weighted` | Sampling without replacement by weight |
| In order | `order` | Keep using the first target until it fails or its quota runs out |
| Rotate | `rotate` | Prefer the target with the fewest recent sessions, rotating on ties |
| Least used first | `usage` | Prefer the target with the lowest used fraction of its plan window |
| Earliest reset first | `smart` | When close to exhaustion, prefer the plan credential that resets soonest |
| Weekly pace | `pace` | Choose by remaining plan fraction and remaining time |

The last three strategies rely on available plan quota information. Plain credentials without such information are still ordered by weighted random among themselves.

## Session stickiness

LiteGate identifies sessions from common client request headers and request fields. Stickiness keeps a conversation on the credential that has already answered it whenever possible,
so that the upstream prompt cache is hit.

The default scope keeps stickiness for the current turn; when a new turn starts, it is kept if the cache is still worth it. Route options can widen it to the whole session
or turn stickiness off. An explicitly matched routing rule takes precedence over stickiness.

## Rules and intent routing

Rules (route option `rules`, at most 16) run before target selection; the first matching rule from the top wins. A matching rule has one of two actions:
`use` sends the request to another route, and `skip` skips the listed credentials or nested routes for this request.

Conditions (`when`, all must hold) include:

- Prompt token count (`min_tokens` / `max_tokens`).
- Whether images are included (`images`) or reasoning is enabled (`thinking`).
- Client API format (`client`: openai / anthropic / responses).
- The recognized client tool (`tool`, e.g. `claude-code`, `codex`).
- Request tags (`tags`).
- Local time of day (`hours`, time zone from the setting `timezone_offset_min`).
- Classified intent (`intent`).

A new turn (the last message is from the user) is evaluated again; later requests in the same turn reuse that turn's decision.

The route option `intent_engine` selects how intents are classified:

| Value | Method |
|---|---|
| `llm` (default) | Ask the classifier route (`classifier`); the number at the start of its answer picks the intent |
| `systemone` | Ask the decision model route first (`decision_route`, TypeSafe System One such as Bailian decision-model-preview; `decision_style` is `choice` or `noul`), then `classifier` on failure or timeout |
| `laya` | Ask the local Laya service first; on failure, timeout or with `laya_enabled` off, ask `classifier` |
| `slm` | Ask the local small model (Qwen3.5 on llama-server) first; on failure, timeout or with `slm_enabled` off, ask `classifier` |

A probability below the configured threshold counts as no match; without a fallback `classifier`, this round does not match by intent and routes as usual. Results are cached for 10 minutes per "messages + intent list".
See [Configuration · Local models](configuration.md#local-models-laya-and-the-small-model) for how the two local models differ and how to deploy them.

After 3 consecutive failures, a classifier (classifier / decision_route) is tripped for 30 seconds, during which the current request does not match by intent (when decision_route is tripped,
classifier is asked directly instead); once the period expires, one probe request is let through — success restores it, failure trips it again. Concurrent classifications of the same messages
and intent list call the classifier model only once. After a classification timeout the caller stops waiting, but the classification call keeps running to completion and is logged and billed as usual
(it is forcibly ended only after 60 seconds).

## Concurrency, cooldowns and retries

A credential can have a concurrency limit. When a credential is busy, other targets are preferred; if there are none, the request is queued. A client that disconnects while queued is removed
from the queue immediately; when the concurrency control process restarts, queued requests return immediately instead of blocking forever.

Cooldown durations depend on the failure type. Rate-limit responses use `Retry-After`; exhausted quotas use the reset time returned by the upstream;
authentication, balance and ordinary failures use the configured base duration or an exponentially growing duration. A successful request clears the consecutive failure count.

When every candidate is busy or temporarily unavailable, the gateway can wait and then re-evaluate the route for a full round; the number of rounds and the total wait are bounded by configuration.

## Route options

A route's `options` (the settings in the console's route editor):

| Option | Values | Description |
|---|---|---|
| `strategy` | see "Same-priority strategies" above | Ordering of same-priority targets, default `weighted` |
| `affinity` | `auto` / `session` / `off` | Session stickiness scope: default `auto` (the current turn, kept across turns while the cache is worth it), the whole session, or off |
| `rules` / `classifier` | see "Rules and intent routing" above | Rule list and fallback classifier route |
| `intent_engine` / `decision_route` / `decision_style` | see above | Intent classification method |
| `cache_ttl_s` | seconds, 0 off | Response cache: successful results of non-streaming chat and embeddings requests are cached by request content; a hit skips the upstream and records zero usage and cost (plus `saved_usd`), with the response header `x-litegate-cache`; a client `cache-control: no-cache` bypasses it |
| `loop_guard` | boolean, on by default | Streaming repetition detection and runaway-reasoning guard; see [Configuration · Streaming keepalive and output guards](configuration.md#streaming-keepalive-and-output-guards) |
| `redact` | boolean | With the redaction scope "per API key or route", redact requests going through this route; see [Configuration · Redaction](configuration.md#redaction) |

API keys also have the option `redact`, with the same meaning.

## Credential options

| Option | Values | Description |
|---|---|---|
| `max_concurrency` | integer, 0 unlimited | Per-credential concurrency limit; requests queue when it is full (`queue_limit` / `queue_wait_ms`) |
| `max_rpm` | integer, 0 unlimited | Static cap on outbound requests per minute; the smaller of it and the adaptive cap applies |
| `plan` | object | Subscription plan quota query, used by the `usage` / `smart` / `pace` strategies and quota alerts |
| `balance` | object | Pay-as-you-go balance query, with an optional low-balance alert |
| `responses_api` / `responses_base_url` | boolean / URL | When the upstream supports the native Responses API, pass `/v1/responses` through directly, optionally to a separate URL |
| `structured_output` | `native` / `tool` | How structured output is written for Anthropic-protocol upstreams; unset means `native` for api.anthropic.com and `tool` (a forced call to a same-named tool) otherwise |
| `think_tags` | `split` | Move `<think>…</think>` in the content to `reasoning_content` (e.g. MiniMax's OpenAI-compatible API) |
| `prompt_cache` | `auto` | Anthropic-protocol upstreams: when the client sends no `cache_control`, add cache breakpoints to the system prompt, tool definitions and the last user message |
| `media_api` | `openai` / `minimax` | Upstream format for image generation and speech synthesis |
| `extra_body` | object | Extra fields merged into every upstream request body (never overriding `model`, `messages`, `input`, `stream`, `stream_options`) |
