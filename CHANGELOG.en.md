# Changelog

English | [简体中文](CHANGELOG.md)

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow Semantic Versioning.
The release version in `rebar.config` is authoritative; the console sidebar and `GET /api/version` show the same version and git commit.

## 1.7.5 — 2026-12-16

### Changed

- **Backend dependency upgrade**: `bitcask` `16.1.0` → `16.1.1` (PATCH, same API).

## 1.7.4 — 2026-12-14

### Changed

- **Backend dependency upgrades**: `bitcask` `16.0.0` → `16.1.0` (libbitcask 15.1.0: highlight snippet content
  changes and a lock race fix, same API); `beamai_privacy` (beamai_extra) `v2.5.0` → `v3.0.0` (the redaction core API
  is unchanged and still runs without `beamai_core`); `ranch` `2.2.0` → `2.5.0` (within Cowboy 2.22's range);
  test-only `meck` `0.9.2` → `1.2.0`.
- **Console dependency upgrades**: `typescript` `6.0` → `7.0`, `@tanstack/react-table` `8.21` → `9.3`,
  `@hookform/resolvers` `5` → `7`, `@types/node` `25` → `26`; `vite` `8.4`, `vitest` `5.1`, `oxlint`, `lucide-react`,
  `@tanstack/react-query` / `react-router` / `router-plugin`, Radix UI, Tailwind CSS, React 19.3.1 and others moved to
  their latest minor versions.
  - TanStack Table 9: the `Table` / `Column` types in `components/data-table/*` now carry the feature set
    (`StockFeatures`), and `table.getState()` became `table.store.state`.
  - Vite config: `advancedChunks` → `codeSplitting`, `__dirname` → `import.meta.dirname`.
- **Node.js moves to 26 (current LTS)**: the image's frontend build stage goes from `node:24-trixie-slim` to `node:26-trixie-slim`,
  CI's `node-version` from 22 to 26, and `web/package.json` gains `engines.node: ">=26"`; building the console locally now needs
  Node.js 26 or newer. `npm ci`, build, tests and lint all pass on Node 26.15.0.

### Fixed

- Environment variables for decimal and fixed-choice parameters are now converted by type (`LITEGATE_OUT_RATE_FACTOR`, `LITEGATE_*_MIN_PROB`, `LITEGATE_OUT_RATE_WAIT` and others used to be passed through as text, crashing in arithmetic or never matching), and invalid values (integers and booleans included) log a startup warning and fall back to the default; the console and configuration imports can now set decimal and fixed-choice parameters too (previously 400 / no match after import).
- `deploy/upgrade.sh` health checks probe the host port from `LITEGATE_HTTP_PORT` (shell environment or the repository-root `.env`, default 4000) instead of a hard-coded 4000, and the duplicate image check is gone.
- `max_body_bytes` is read on every request and takes effect immediately, so its wrong "restart required" mark is removed; the console's runtime parameters page now marks the parameters that really are read only at startup as "Restart required".
- The API document now includes `GET /api/version` and `GET /api/live/stream` (SSE), and the test checks it against the route table.
- The console's `alert_silence_ms` description now matches the actual behavior: it applies to upstream failure, redaction detection failure and catalog sync failure alerts, not just catalog sync failures.

## 1.7.3 — 2026-12-14

### Changed

- Upgrade the HTTP client and server framework: `gun` `2.1.0` → `2.9.0` and
  `cowboy` `2.13.0` → `2.22.0`; upgrade `cowlib` `2.16.1` → `2.23.0` as required
  by Cowboy.

## 1.7.1 — 2026-12-14

### Changed

- **Configurable models.dev sync timeout, defaulting to 15 minutes**: the new runtime parameter `catalog_fetch_timeout_ms`
  (default `900000`) can be changed in the console or with `LITEGATE_CATALOG_FETCH_TIMEOUT_MS`; slow catalog responses and
  large files no longer hit a fixed 60-second timeout.

## 1.7.2 — 2026-12-14

### Fixed

- **Catalog task status and mutual exclusion**: sync / import progress is persisted in `catalog_sync`, so leaving and returning
  to the console still shows it. While a task is running, another sync or import and custom / overlay model writes are rejected
  with `409 catalog_busy`; the console disables those actions.
- **Configurable large catalog import timeout, defaulting to 15 minutes**: the new runtime parameter `catalog_import_timeout_ms`
  (default `900000`) can be changed in the console's model catalog section, so a large `api.json` import no longer hits a fixed
  60-second `Internal server error`.

## 1.7.0 — 2026-12-14

### Added

- **Streaming runaway-reasoning guard**: when the model has reasoned for about `reasoning_guard_tokens` tokens in a row (default 16000,
  estimated at 4 bytes per token) without any answer text or tool call, the gateway closes the upstream stream and ends the response
  early instead of waiting for the upstream output limit. Trigger: one Codex request on glm-5.3-flash reasoned for 22 minutes,
  128,000 reasoning tokens and no answer at all, and was finally cut off as `max_output_tokens`; that reasoning was not verbatim
  repetition, so the repetition guard did not catch it.
  - Responses clients get `response.failed` with `error.code = reasoning_runaway` and a plain-language `error.message`
    (language follows Accept-Language); retrying is safe. OpenAI / Anthropic clients behave as with the repetition guard
    (`length` / `max_tokens`).
  - Any answer text or tool call resets the count; only streaming paths are covered (not Responses passthrough).
  - Shares the per-route switch `loop_guard` with the repetition guard; set the runtime parameter `reasoning_guard_tokens = 0` to turn it off.
  - Request logs gain `reasoning_runaway`; the log detail shows "Runaway reasoning, stopped early" next to the finish reason, and the
    narrative has an explanation line.

## 1.6.3 — 2026-12-14

### Changed

- **Storage engine**: Bitcask `13.2.0` → `16.0.0` (across 15.0.0 / 15.1.0 / 15.2.0 / 16.0.0; 13.3.0 and 14.0.0 were never released and
  went into 15.0.0). The embedded libbitcask goes `13.1.2` → `15.0.0` (its C++ ABI changes do not matter here: it is built from source and
  linked statically). This project uses only KV and search (`get` / `put` / `put_batch_atomic` / `range_fold` / `search_text` / `merge`
  …); those interfaces and the on-disk format are unchanged, so existing data is used as is and no adaptation code is needed. The only
  relevant changes in between: range scans use the zero-allocation batch view (same semantics), and the query cache is invalidated when
  statistics are rebased; boolean / phrase / near / fuzzy / wildcard search now score with global statistics (this project only uses
  `search_text`, so it is unaffected). 16.0.0 splits vector generation (embedding providers, local llama.cpp) into `apps/bitcask_vector`;
  this project uses no embedder and does not need that dependency.
- If your machine already fetched dependencies at 13.2.0, run `rebar3 upgrade bitcask` after changing the tag (or `rebar3 unlock bitcask` and
  delete `_build/default/lib/bitcask`) before compiling.

## 1.6.2 — 2026-12-14

### Fixed

- **Responses clients now get `response.failed` when the loop guard fires**: a looping stream used to be ended as if it hit the length limit,
  which the Responses conversion turned into `incomplete` / `max_output_tokens` (Codex: "Incomplete response returned, reason: max_output_tokens"),
  looking like an output-limit problem. It now ends with `response.failed`, `error.code = model_repetition` and an `error.message` starting with
  `litegate: the model got stuck repeating itself…` (language follows Accept-Language); Codex shows the reason and retries.
  The unfinished output item is dropped (no done events) and the failed response is not stored (it cannot be continued via `previous_response_id`).
  OpenAI / Anthropic clients are unchanged (still `length` / `max_tokens`); native Responses passthrough has no loop guard and is unchanged.

## 1.6.1 — 2026-12-07

### Fixed

- **`input_image.detail` values unsupported by Chat Completions (such as Codex's `original`) are now dropped during the Responses → Chat conversion**:
  Chat's `image_url.detail` only accepts `auto` / `high` / `low`; forwarding newer values verbatim gets rejected by upstreams like GLM with error 1210.

## 1.6.0 — 2026-12-02

### Added

- **Upstream error explanations** (T37 P1, design D10, after magpie): an upstream error the client receives is written in two lines,
  first `upstream: <the upstream's words> (HTTP 403, code …, request id …)`, then `litegate: <explanation and what to do>`.
  An upstream error body in the client's own protocol only has its `error.message` changed; every other field is kept.
  - **Context-length errors are rewritten the way the client's protocol says them**: OpenAI / Responses get 400 + `invalid_request_error` +
    `context_length_exceeded`, Anthropic gets 400 + `invalid_request_error` with `prompt is too long` in the message, so Claude Code, Codex and others
    compact and retry instead of failing the turn.
  - Network errors (unresolvable domain, connection refused, untrusted certificate, a peer that doesn't speak TLS, closed before replying, connect timeout),
    the staged timeouts, and a web page / Cloudflare challenge / empty reply from the upstream are said as a sentence you can act on instead of an
    Erlang error term (the original text follows in parentheses).
  - Error frames after a stream has opened carry the explanation too, with an error type by category (it was always `api_error`).
  - Explanations follow the request's `Accept-Language` (`zh*` gives Chinese, anything else English).
  - Settings `error_explain` (on by default; off forwards errors as they came) and `error_show_credential` (off by default: the first line starts
    with `upstream`, keeping credential names from clients).
  - (P2) Explanations for an exhausted balance, a used-up quota (with its reset time), a model not served, a region restriction, rate limiting
    (with seconds), a busy upstream, a body too large and a retired model; GLM Coding Plan / MiniMax are said precisely by error code.
  - (P2) When every fallback failed, one line per candidate follows (at most 4); a route with no available target (503) says why.
  - (P3) Request logs keep the explanation (stored by key, rendered in the console's language) and the upstream status / error code / request id;
    log details show the upstream's words (copyable), its codes and the explanation apart, and the routing narrative adds a "Why" line after the error.

### ⚠ Breaking changes

- **An upstream rejecting the credential (401 / 403) now reaches the client as 502 + `api_error`** (it was passed on as 401 / 403): a client
  seeing 401 takes its own API key for invalid. litegate's own authentication failures are still 401; turn `error_explain` off for the old behavior.

## 1.5.1 — 2026-12-01

### Changed

- **Small-model intent classification reads only the first 600 characters** (was 2000): CPU prefill takes about 8 ms per character, so
  2000 characters always timed out and fell back to the fallback classifier; 600 characters reliably return within `slm_timeout_ms`.
  Redaction detection is unaffected (it still processes the full text in chunks).
- **Small-model container defaults: 4 parallel slots instead of 2, total context 16384 instead of 8192** (`SLM_PARALLEL` / `SLM_CTX`):
  redaction detection (`slm_concurrency` = 2) and intent classification get their own slots and no longer compete; the thread pool is
  shared by the whole server, so more slots do not slow down a single request. ⚠ Rebuild an existing `litegate-slm` image, or set both
  variables in compose, for this to take effect.
- **docker compose no longer hard-codes host paths**: the data and model directories now come from `LITEGATE_HOST_DATA_DIR`
  (default `./data/litegate`), `SLM_MODEL_DIR` (default `./data/slm`) and `LAYA_MODEL_DIR` (default `./data/laya`); put them in a `.env`
  file at the repository root (gitignored). ⚠ Upgrading: if you deployed with the old default paths, set these three variables to your
  existing directories in `.env` before `docker compose up -d`, otherwise an empty directory is mounted.

## 1.5.0 — 2026-12-01

### Added

- **Redaction center**: the console page "Data › Redaction" manages redaction in one place (stored in the `redact_config` setting, included in config export / import):
  - scope: off / per API key or route / all chat requests;
  - detection now uses beamai_privacy 2.5.0: 22 built-in types in three groups, with group switches and per-type switches and actions (mask / warn / block = 400);
  - word list and never-redact list; custom types (regex + checks / cue words / word list; samples must match);
  - format-preserving fakes: secrets, cards / ID numbers / IBAN and custom types can use `shape`, derived stably per API key; restored in whole replies, JSON arguments and streams;
  - "Try it" previews hits, masked and restored text with unsaved settings;
  - API `GET / PUT /api/redact/config`, `GET /api/redact/types`, `POST /api/redact/preview`;
  - "Overview": masked count, requests, distinct values and warnings over a period, by day / type, key → upstream credential / model Sankey links with narrow-screen rankings, per-request list (`GET /api/redact/summary`, `/api/redact/requests`);
  - "By value": type, leading characters, length, count and last key / upstream of each masked value, stored as an HMAC digest without the original (new store `redact`, `GET /api/redact/values`);
  - request logs gain a `redaction` field (per-type / per-source counts, warned types, small-model status), shown in the detail view; new metric `litegate_redact_blocked_total{type}`.
    The field also includes `shaped` (format-preserving count by type) and `fallback` (conflicts that fell back to placeholders).

### Changed

- **Placeholders are named by type**: `[[LG_SECRET_N]]` becomes `[[LG_API_KEY_N]]`, `[[LG_EMAIL_N]]`, `[[LG_EMPLOYEE_ID_N]]` and so on (numbers are still shared across types).
- The settings `redact_pii`, `redact_rules` and `redact_ner*` are deprecated and removed from the settings page: while `redact_config` is empty an equivalent config
  is derived from them; after saving once on the Redaction page they no longer apply.
- beamai_privacy upgraded to v2.5.0.

## 1.4.1 — 2026-12-01

### Changed

- **Local small model now has a switch**: new setting `slm_enabled` (off by default); the small model is used for intents and redaction only when it is on.
  `slm_url` now defaults to the compose slm service, `http://slm:4002`. ⚠ Upgrading from 1.4.0: if you enabled it by setting `slm_url`, also turn on
  `slm_enabled` (otherwise the small model is no longer called: routes using "local small model" ask the fallback judge, and redaction uses rules only).
- **Laya default URL**: `laya_url` now defaults to `http://laya:4001`, and docker compose has a new `laya` service (`--profile laya`).
- The console rule editor's "Classifier" picker is now a radio group (the old segmented toggle made the selected option hard to tell); "Local Laya" /
  "Local small model" are greyed out and cannot be picked when off in settings (`laya_enabled` / `slm_enabled` off or the URL empty); routes that already
  use one keep it and show that the fallback judge will be asked instead.

## 1.4.0 — 2026-12-01

### Added

- **Local small model**: deployment for llama.cpp `llama-server` (`decision/slm/`, the compose `slm` profile,
  `decision/slm/download-model.sh` to download and verify models) and settings such as `slm_url`. The default model is **Qwen3.5-2B**
  (0.8B optional: 23 vs 18 of 24 intent questions right, detection recall 7/10 vs 3/10; see designs/D07).
  - New route classification method "Local small model" (`intent_engine = slm`): one multiple-choice question in a single forward pass,
    probabilities from logprobs; falls back to the fallback classifier route on failure or timeout. Laya is unchanged.
  - **Redaction of names / addresses**: with the small model configured, keys / routes with redaction on first let it pick person names and
    street addresses out of user messages, replace them everywhere in the request with `[[LG_PERSON_N]]` / `[[LG_ADDRESS_N]]` and restore them
    in replies (settings `redact_ner`, `redact_ner_timeout_ms`, default 3000). On detection timeout or error the new switch `redact_ner_on_fail` decides:
    `rules` (default) sends the request with rule-based redaction only, `block` blocks it (503 + `Retry-After`; detection continues in the background and is
    usually ready on retry). The detector warms up when it starts or when the URL is set. Laya does not support redaction; without the small model only
    rule-based redaction is available.
  - The detection core is `beamai_privacy` from beamai_extra (added as a dependency).
- Metric `litegate_redact_ner_total{result=found|none|timeout|error, action=pass|rules|blocked}`; alert event `redact_ner_failed`
  (redaction detection failures within 1 minute reach the threshold, 3 by default).

## 1.3.2 — 2026-11-26

### Added

- **Console UI i18n**: the console is available in Chinese and English. Switch languages from the button in the top bar or on
  the login page; the choice is stored in the browser and defaults to the browser language. The request decision narrative and
  the API docs page follow the UI language (sent to the backend as `Accept-Language`).
- **Alert notification language**: new setting `alert_language` (`zh` | `en`, default `zh`) selects the language of alert
  notification titles and bodies, independent of the UI language. It is a drop-down on the Settings page and applies to new
  notifications immediately.
- **English documentation**: `README.en.md`, `CHANGELOG.en.md` and `docs/en/`, with a language switch at the top of every page.

### Fixed

- **`POST /api/otlp/test-metric` missing from the API docs page**: its tag ("链路导出") was not declared at the top level of
  openapi.json, and the console only renders declared tags. It now belongs to "Settings & storage" (alongside
  `POST /api/otlp/test`), and a test checks that every tag is declared.

## 1.3.1 — 2026-11-26

### Fixed

- **Codex goal sessions kept failing with 400 through the Responses → Chat conversion**: Codex's internal context outputs (such as
  `agent.goal_objective`) use a `function_call_output` without a `call_id`, which the old converter rejected as
  `Unsupported by target protocol`. They are now converted into a user context message wrapped in a `<context_tool_output>` tag;
  normal tool results that carry a `call_id` behave as before. Regression tests are in `lg_conv_responses_tests`.

## 1.3.0 — 2026-11-25

### Changed

- **Storage engine**: Bitcask `13.1.2` → `13.2.0` (MINOR). Upstream only touched the graph layer in this release (graph storage layout 2:
  block directories of large groups moved out into a B+ tree, and new graph stores default to layout 2). This project uses only the KV and
  search interfaces, not the graph layer; the KV and search interfaces, the NIF, the embedded libbitcask (still 13.1.2) and the on-disk format
  are all unchanged, so existing data is used as is and no adaptation code is needed.
- If your machine already fetched dependencies at 13.1.2, run `rebar3 upgrade bitcask` after changing the tag (or `rebar3 unlock bitcask` and
  delete `_build/default/lib/bitcask`) before compiling.

### Fixed

- **Response bodies were cut off after 15 seconds when the upstream replied with `Connection: close`**, failing with
  `Upstream request failed: {closed,normal}` (502). After receiving response headers with `connection: close`, gun enters the closing state
  and closes the connection normally once the default 15-second `closing_timeout` expires, taking down any stream still receiving data
  (LLM SSE streams, slow non-streaming bodies). Upstream connections now set `closing_timeout` to `infinity`, so request duration is bounded only
  by the gateway's own tiered timeouts (`upstream_timeout_ms` / `stream_idle_timeout_ms` / `stream_max_ms`). Regression test:
  `lg_http_pool_tests:connection_close_stream_outlives_closing_timeout` (16-second pause between two frames).

## 1.2.2 — 2026-11-25

### Changed

- **Storage engine**: Bitcask `13.1.1` → `13.1.2` (PATCH). Upstream only bumped the embedded libbitcask from 13.1.1 to 13.1.2;
  the library sources, Erlang/NIF sources, C API and on-disk format are unchanged on both sides, so existing data is used as is and no
  adaptation code is needed.
- If your machine already fetched dependencies at 13.1.1, run `rebar3 upgrade bitcask` after changing the tag (or `rebar3 unlock bitcask` and
  delete `_build/default/lib/bitcask`) before compiling; rebar3 does not re-fetch an existing checkout on its own.

## 1.2.1 — 2026-11-24

### Changed

- **Storage engine**: Bitcask upgraded from `12.0.1` to `13.1.1`. The on-disk format is unchanged; KV data and the `store/search` index are
  used as is without rebuilding; the NIF must be recompiled. Following upstream's umbrella layout, the dependency is now declared as
  `{bitcask, {git_subdir, "https://github.com/DavidAlphaFox/bitcask.git", {tag, "13.1.1"}, "apps/bitcask"}}`
  (rebar3 3.14+; fetching uses a sparse checkout, so the build machine needs git 2.25+).
- **Do not stop at 13.1.0**: that tag does not build as a `git_subdir` dependency. `apps/bitcask/third_party` is a symlink to the repository
  root's `third_party/`, which dangles in a sparse checkout containing only `apps/bitcask`, and the old hook initialized the submodule at
  `apps/bitcask/third_party/libbitcask`, so the NIF failed to build (`pathspec ... did not match`).
  13.1.1 only fixes that hook (it resolves the submodule by physical path and adds `/third_party/` to the sparse set when the link dangles);
  the Erlang/NIF sources, C API and on-disk format are identical to 13.1.0, so no adaptation code is needed.
- If your machine fetched dependencies at 13.1.0: rebar3 does not re-fetch an existing checkout after the tag changes, so run
  `rebar3 unlock bitcask` and delete `_build/default/lib/bitcask` before `rebar3 compile`.
- Upstream behavior changes in this range do not affect this project: `range` / `range_fold` now read a snapshot taken at the start
  (the cleanup task deleting while scanning, migration paging and hourly aggregation do not rely on seeing their own writes mid-iteration).
- Fixed along with upstream: deleting an existing key inside an atomic batch and then reopening would make 12.0.x truncate the data file
  (losing the delete and every later write); cleanup tasks delete many keys, and that risk is gone after the upgrade.
- **Container image**: all three build stages now use Debian trixie (glibc 2.41) as the base image; the frontend moves from `node:22-bookworm-slim`
  to `node:24-trixie-slim` (Vite 8 builds without warnings; the two Vite notices also appear under Node 22 and were not introduced here).

## 1.2.0 — 2026-11-20

### Fixed

- **MiniMax Responses tool calls**: OpenAI orders parallel tool calls as "all calls → all outputs", while
  MiniMax requires each result to immediately follow its call, otherwise it returns 2013
  "invalid params, tool call result does not follow tool call". Before passing the request through, results are moved behind their
  matching call by `call_id`, and orphan results without a matching call are dropped.

### Changed

- **Storage engine**: Bitcask upgraded from `6.6.0` to `12.0.1`. KV data and the raw log / configuration formats need no migration;
  the NIF and native libraries must be recompiled (the release package already includes them). Past `8.1.0`, old search checkpoints and
  sealed BM25 indexes cannot be carried over losslessly, so rebuild the `store/search` index before upgrading as described in the
  deployment docs. The raw search documents are kept, so historical logs remain searchable after the rebuild.

## 1.1.1 — 2026-10-30

P0 regression fixes, P1 stability hardening and P2 performance work from the second review round ([D05](designs/D05-regressions-stability-perf.md), T16–T33),
plus a fix for the collapsed console sidebar.

### Fixed

- **Wildcard routes returned 404 after restart**: the wildcard prefix cache is now owned by the long-lived `lg_route_cache` process and built at startup,
  instead of being destroyed when the first request process exits; rebuilds insert before deleting, leaving no gap; a name exactly equal to a prefix (such as `or/`)
  once again falls through to a shorter wildcard (since 1.1.0 it was wrongly matched with an empty remainder).
- **Outbound adaptive rate limiting**: sweeps no longer clear every rate window each minute; updating a credential correctly clears its learned state;
  the Cap on the first 429 is measured rate × `out_rate_factor` (1.1.0 always used `out_rate_min_rpm`);
  a wave of concurrent 429s lowers the Cap only once; a 429 with Retry-After also establishes a Cap; when a cap is in place, admission reserves capacity immediately,
  so queued requests are not all released together when the window rolls over; the cap lifts automatically after 4×`out_rate_recovery_ms` without a 429;
  learned state not updated for 24h is reclaimed; remaining fallback candidates are kept after a successful queue wait.
- **Configuration cache**: runtime parameters take effect immediately after importing / restoring configuration (previously a restart was needed); fixed stale values
  being written back to the cache under concurrent reads and writes; the cache now starts and stops with lg_core, and `sys.config` application env is no longer cached.
- **Cooldown table sweep never ran**: `lg_cooldown` now schedules the first sweep at startup.
- **realtime (`/v1/live`)**: upstream disconnects are recognized using the gun 2.x message format and end the session (previously the session hung);
  upstream WebSocket connections verify the TLS certificate and hostname and send SNI.
- **OTLP exporter crash**: when the queue crossed the 50% byte threshold and request bodies were stripped, a miscount crashed the process;
  repeated crashes made the lg_router application exit and the node stop.

### Stability

- **Client disconnect detection**: when the client disconnects while queued, waiting for a full retry round, waiting for upstream response headers, or during a
  non-streaming request, the upstream request is cancelled within about 1s, the concurrency slot is released and fallback stops; the request log records 499
  (`client_closed`), and usage already incurred is still billed; non-streaming requests no longer lose their log and budget accounting on disconnect.
  New metric `litegate_client_closed_total`.
- **Storage write backpressure and disk write errors**: the writer's mailbox moved off-heap and degrades in tiers by backlog (`store_queue_soft` / `store_queue_hard`,
  counted by `litegate_store_degraded_total`), and the search index moved to its own process; disk write errors are counted by `litegate_store_write_errors_total`
  and make `/health` report degraded (previously they were silently lost); a failed write or writer crash no longer double-counts usage / sessions; cask handles are
  now held by `lg_store_handles`, so the response cache and Responses reads no longer return 500 while the writer restarts.
- **Concurrency queue and rate-limit slots**: clients that disconnect while queued are removed from the queue immediately and no longer fill up `queue_limit`; when the
  concurrency control process restarts, queued requests return immediately; a busy or unavailable process is treated as busy instead of crashing; rate-limit
  concurrency slots return only what is actually held, so being killed at the moment of acquiring a slot no longer leaks it.
- **Deduplicated quota / balance refresh**: at most one query per credential is in flight, and queries run in a separate worker, so refresh messages no longer pile up
  under high QPS; the console's "Refresh now" returns the current state on timeout (with a `refreshing` flag) instead of an error.
- **Tiered streaming timeouts and limits (behavior change)**: the idle timeout between chunks after the first byte **changes from reusing `upstream_timeout_ms` (300s) to
  `stream_idle_timeout_ms`, default 120s**; a new total stream duration limit `stream_max_ms` (default 30 minutes); non-streaming response bodies
  are now received with a limit (`upstream_max_body_bytes`, default 64MB, with a deadline measured from when the request is sent), and a single SSE event is capped at
  `sse_max_event_bytes` (default 8MB). New metric `litegate_upstream_timeouts_total{phase}`.
- **Runtime and deployment**: mnesia now starts as permanent, and `/health` returns 503 when mnesia is not running; on shutdown the listener is suspended and in-flight
  requests are allowed to finish (`shutdown_drain_ms`); new `http_max_connections`; compose adds `stop_grace_period: 60s` and nofile 65536;
  vm.args drops the ineffective `+K` / `+A` and adds `+sbwt none +sbwtdcpu none +sbwtdio none` and `+Q 65536`.
- **Schema migrations**: migrations are re-entrant (progress recorded per table, already converted records recognized), and each version is backed up only once; a node
  name that does not match the data directory now refuses to start instead of silently rewriting logs; `lg_schema:rename_node/1` was rewritten into a working offline rename;
  the `rebar3 shell` node name is now `litegate@127.0.0.1`, matching the release.
- **Intent classifier circuit breaker**: after 3 consecutive failures the classifier is tripped for 30 seconds (`litegate_classifier_skipped_total`), and identical concurrent
  classifications are coalesced; a classification timeout no longer loses the log and cost.
- **Alert debouncing**: rules are cached, so the hot path costs nothing when no rules exist; upstream_down recovery requires `alert_recover_ms` of continuous health and is subject to the
  `alert_silence_ms` silence period, so flapping no longer floods notifications; the send queue is capped at 1000 entries (`litegate_alert_dropped_total`);
  consecutive failure counters are cleared automatically after 24h without updates.

### Performance

- **Incremental SSE parsing**: event delimiters are searched only in newly arrived chunks, and `\r` normalization applies to a single event; parsing an MB-scale event
  arriving in 2000 chunks dropped from about 200ms to about 1ms, with time roughly linear in the number of chunks.
- **Repetition detection**: only new text is processed, and partial lines are truncated to 1KB; memory allocation for a single 50KB line of output dropped from about 54MB to about 2.5MB.
- **Streaming text accumulation**: deltas are copied instead of pinning the upstream's raw chunks; process binary references for a 100k-token stream dropped from about 3.4MB to under 20KB.
- **Single decode per streaming event**: Responses conversion, think splitting and structured output share the same decoded event, cutting decodes per event from up to 3–4 to 1.
- **Upstream backpressure and connection pool**: streaming upstreams enable gun flow control (window of 8 messages), so with slow clients backpressure propagates over TCP to the
  upstream and the handler's mailbox no longer grows without bound; the pool process no longer calls gun when connections are returned, and over-limit / expired connections are closed
  asynchronously; per-host idle limit `upstream_pool_idle_max` (default 128, previously a fixed 32); new `litegate_upstream_connections_total{result}`.
- **Storage queries**: `errors_only` uses the error index (first page over 50k logs dropped from about 125ms to 0.5ms); the overview and budget startup read only the hourly total /
  cost breakdown rows (decoded rows for a 15-day overview dropped from 14400 to 360); the alert list reads only the most recent time window.
- **janitor**: deletes are batched at ≤1000 keys and merged across index prefixes, and deleting non-usage data no longer flushes usage; the response cache and Responses records
  are cleaned in batches by time range over the expiry index, instead of decoding the whole table and deleting in one big batch.
- **rotate strategy**: session counts are maintained per target, so a single selection with 100k sessions dropped from about 60ms to about 1µs.
- Outbound rate-limit decisions reuse the credential record from the attempt plan; built-in middleware (including remote) runs inside the request process and no longer copies the request body
  (plugins still run in a separate process and can be interrupted on timeout).

### Storage format (backward compatible)

- Only derived data is added: `0xFF`-prefixed rows in the usage cask (hourly totals, cost breakdown, backfill markers), the `$e` error index in the idx cask, and
  expiry indexes in the cache / responses casks; existing key and value formats are unchanged. After upgrading, the janitor backfills automatically in the background, and queries use the
  original paths until backfill completes, with identical results. You can downgrade directly to the previous version; upgrading again after a downgrade automatically fills in data written
  during the downgrade. See [Deployment](docs/en/deploy.md#upgrading).

### Fixed (continued)

- When discarding an upstream connection, it is closed first and its mailbox is cleaned per connection (including `gun_down`) only after the connection process exits, so long-lived processes
  such as lg_otlp and lg_notify no longer accumulate stale messages.
- After a reused connection fails, the request is resent only when it can be determined that the upstream did not process it (the gun process has exited, or the connection dropped within 50ms
  of sending), avoiding duplicate POSTs and double billing.
- Entries in the health page's "Recent results" and the live view's "Recent route narrative" that have not been updated for more than 24 hours are now cleaned up.
- Configuration backup: an unwritable directory or a failed write or rename now returns an error instead of crashing the process; file names have millisecond precision, so multiple backups
  within the same second no longer overwrite each other.
- Configuration export reads all tables in a read-only transaction (a point-in-time snapshot with respect to transactional writes).
- **Duplicate replies from the admin API**: resources handled by `lg_api_admin` (credentials, routes, runtime parameters, etc.) still fell through to `lg_api`'s 404 fallback after replying and
  replied a second time; cowboy crashed the connection process over the duplicate reply, failing subsequent requests on the keep-alive connection. Matching now continues only on a miss.
- Model catalog: changing `catalog_sync_interval_ms` at runtime takes effect on the next round (including enabling it from 0); a network sync that would delete 30% or more of the existing
  models is aborted and recorded as a sync failure (triggering the `catalog_sync_failed` alert); manual imports are not subject to this limit.
- **User entry at the bottom of the sidebar**: with the sidebar collapsed, the avatar icon was squashed by flex; added `shrink-0` to keep it a full rounded square.
- **Sidebar version overflow**: in the collapsed state the version string (`v<version> · <commit>`) wrapped and overflowed the sidebar; it is no longer rendered when collapsed.

## 1.1.0 — 2026-10-21

Memory safety and hot-path performance work, outbound adaptive rate limiting, console login with tighter secure defaults, and Docker Compose deployment.

### Added

- **Outbound adaptive rate limiting** (applies uniformly to all providers and models): records outbound QPM over the last minute per `{credential, model}`;
  when the upstream returns 429, AIMD feedback lowers the send rate — multiplied by `out_rate_factor` on the first offense, halved on repeats, never below
  `out_rate_min_rpm` — and it recovers automatically per `out_rate_recovery_ms` once the window stops hitting the wall.
  Parameters: `out_rate_enabled`, `out_rate_factor`, `out_rate_min_rpm`, `out_rate_recovery_ms`.
- **Throttle wait policy**: `out_rate_wait = queue` (default; wait for the rate window to roll over, then proceed) or `fail` (return 429 immediately);
  credential options gain a static limit `max_rpm`, and the effective limit is the smaller of the learned Cap and `max_rpm`.
- **Outbound rate visibility**: the console's "Upstream health" page shows each credential's outbound RPM along with cooldown and throttle state,
  the "Dashboard" gains a 429 throttling card, and Prometheus exposes `litegate_out_qpm` and `litegate_out_throttled_total`.
- **`stream: true` compatibility for non-chat endpoints**: non-streaming endpoints such as embeddings and rerank ignore the stream flag and respond synchronously,
  with the request log recording `stream_ignored`, instead of silently hanging.
- **TLS listener**: `tls_enabled`, `tls_port`, `tls_cert_file`, `tls_key_file`; HTTPS and plaintext listeners can be enabled at the same time.
- **"Restart required" labels**: parameters read only at startup (data directory, listen address and port, maximum request body, TLS settings)
  are marked as requiring a restart on the console's runtime parameters page.
- **Console version display**: the bottom of the sidebar shows `v<version> · <commit>`, `GET /api/version` returns the version and commit,
  and Docker and release builds inject it via `GIT_SHA`.
- **Docker Compose deployment**: new `docker-compose.yml` and `deploy/litegate.env` template,
  image tag defaults to `litegate:1.1.0`, and state is fixed at `/data` inside the container.
- **Multi-instance deployment docs**: `docs/deploy.md` explains that quotas, concurrency, cooldowns, stickiness and throttle Caps are all node-local, and how to scale them.

### Changed

- **Breaking: non-loopback binds refuse to start by default**. When HTTP binds a non-loopback address, `console_auth = false`
  and nothing explicitly allows it, the gateway fails to start with migration guidance: enable console login, bind to a loopback address,
  or set `allow_insecure_bind = true` to explicitly accept the risk. See [Configuration](docs/en/configuration.md).
- **OTLP queue capped by bytes**: new `otlp_queue_max_bytes` (default 64MB); when the queue reaches the threshold, request bodies are stripped first,
  and beyond the limit the oldest entries are dropped, so traces no longer pile up in memory indefinitely when the exporter endpoint is unreachable.
- Cooldown (`lg_cooldown`) now handles only failure backoff, and rate limits are left to outbound throttling; an upstream 429 no longer merely lowers the weight.
- Version unified to 1.1.0 (release, every `*.app.src`, OpenAPI and the console display agree).

### Performance

- Two-level cache for `lg_config:get/1` (defaults in persistent_term plus a resolved-value cache), so hot-path reads touch Mnesia zero times.
- `lg_metrics` rendering and snapshots switched to Rows → RowMap, eliminating O(n²) scans over label combinations.
- Wildcard route matches are precompiled into an ETS cache and fully rebuilt after route writes.
- `lg_store` query flushes are split by scope (`logs` / `all`), so the two kinds of writes no longer block each other.
- Token estimation scans the binary code point by code point, eliminating the `characters_to_list` allocation for large strings.

### Fixed

- Periodic sweeps added for the `login_guard`, `cooldown`, `affinity` and `session` state tables, so long-running processes no longer grow monotonically.
- `mw_remote` dynamic atoms now use `binary_to_existing_atom`, preventing remote middleware configuration from polluting the atom table.

## 1.0.0 — 2026-10-16

Initial implementation (in-project version 0.1.0).

- LLM API gateway compatible with the OpenAI and Anthropic API formats, with streaming and non-streaming forwarding.
- Multi-credential routing, priority groups and failover, six same-priority strategies, route aliases and wildcard matching.
- Rule-based routing (rewrite, inject, block), session stickiness and upstream affinity.
- Quota control, budgets and rate limiting (inbound RPM/TPM/concurrency, upstream concurrency gate, plan quotas).
- Request logs, sessions, usage and billing statistics, Prometheus metrics, OTLP trace export and alerts.
- React admin console: model catalog, credentials, routes, API keys, integration guide, runtime parameters and users.
- systemd and Docker deployment scripts, Mnesia/Bitcask persistence and automatic configuration backups.
