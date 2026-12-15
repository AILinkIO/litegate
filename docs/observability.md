# 可观测性

[English](en/observability.md) | 简体中文

## 请求日志

每个网关请求都会记录状态、协议、路由、凭证、上游模型、客户端、耗时、token、费用、路由尝试和错误。
响应头 `x-request-id` 返回请求 ID。消息写入和数据保留可以分别配置。

客户端在网关拿到上游回复前断开（排队等并发名额、出站节流排队、整轮重试等待、等上游响应头期间）时，
网关在约 1s 内停止等待、取消上游请求、释放并发名额，不再尝试后续候选，也不计入目标健康；日志记
`status = 499`、`client_aborted = true`、`error.kind = client_closed`。非流式请求在上游已回复、网关回复前断开，
同样记 499 并按实际用量计费。开流后断开的流式请求仍记 200 + `client_aborted = true`。

控制台支持按时间、路由、API Key、用户、客户端和失败状态过滤。开启消息存储后，
详情视图会显示路由决策和对话内容。流式输出被复读检测或推理失控保护提前结束时，日志带 `loop_detected` 或
`reasoning_runaway`（见[配置 › 流式保活与输出保护](configuration.md#流式保活与输出保护)）；开了脱敏的请求带 `redaction`
（按类型 / 来源计数、只提醒的类型、小模型状态）。

失败请求的 `error` 还记着上游的原话（`message`）、上游的状态码与错误码（`upstream_status`、`code`）、
上游请求 ID（`request_id`），以及按界面语言渲染的解释（`explain`）。开着运行参数 `error_explain` 时，
客户端收到的上游错误也是两行：首行 `upstream: <上游原话> (HTTP …, code …, request id …)`，
第二行 `litegate: <解释与建议>`，详见[配置 › 上游报错解释](configuration.md#上游报错解释)。

## 用量和费用

token 用量会归一化成提示、缓存读、缓存写、推理和输出 token，再按小时汇总到 API Key、用户、路由、
凭证、上游模型和标签。价格来自模型目录，也可以按模型覆盖。

## 指标

Prometheus 指标暴露在 `/metrics`。设置运行参数 `metrics_token` 后，抓取端需要携带 Bearer token。

| 指标 | 说明 |
|---|---|
| `litegate_requests_total{route,format,status}` | 网关请求数 |
| `litegate_request_duration_seconds{route,format}` | 请求耗时直方图 |
| `litegate_ttft_seconds{route,format}` | 流式首个输出的耗时直方图 |
| `litegate_tokens_total{route,type}` | token 数，`type` 为 `input`、`output`、`cache_read`、`cache_write` |
| `litegate_cost_usd_total{route}` | 费用（美元） |
| `litegate_active_streams` | 进行中的流式响应 |
| `litegate_upstream_attempts_total{credential,outcome}` | 上游尝试次数与结果 |
| `litegate_cache_requests_total{route,result}` | 响应缓存查询：`hit`、`miss` |
| `litegate_rate_limited_total{reason}` | 被入站限流、预算或套餐额度拒绝的请求 |
| `litegate_credential_inflight{credential}` / `litegate_credential_queued{credential}` | 每个凭证的在途 / 排队请求数 |
| `litegate_cooling_targets` | 冷却中的上游目标数 |
| `litegate_out_qpm{credential,model}` | 出站每分钟请求数 |
| `litegate_out_throttled_total{credential,model}` | 被出站自适应限流挡下的请求 |
| `litegate_upstream_timeouts_total{phase}` | 上游超时与超限：`first_byte`、`idle`、`total`、`too_large` |
| `litegate_upstream_connections_total{result}` | 上游连接借出：`reused` 来自空闲池，`new` 为新建；复用率 = rate(reused) / rate(reused + new) |
| `litegate_http_pool_idle_connections{host}` | 每个上游主机的空闲连接数 |
| `litegate_client_closed_total{route}` | 因客户端断开而提前结束的请求（开流前 499 与开流后中止） |
| `litegate_classifier_skipped_total{classifier}` | 判断者熔断期间跳过的意图判断 |
| `litegate_redactions_total` | 发往上游前被替换的值 |
| `litegate_redact_blocked_total{type}` | 命中「拦截」类型而被拒的请求 |
| `litegate_redact_ner_total{result,action}` | 小模型脱敏识别：`result` 为 `found` / `none` / `timeout` / `error`，`action` 为 `pass` / `rules` / `blocked` |
| `litegate_store_degraded_total{level}` | 存储积压降级：`soft`、`hard`，检索索引积压丢弃为 `index` |
| `litegate_store_write_errors_total{cask}` | 存储批写失败 |
| `litegate_otlp_exported_total` / `litegate_otlp_dropped_total` / `litegate_otlp_stripped_total` | OTLP 链路导出、丢弃与剥离请求体的 span 数 |
| `litegate_alert_dropped_total` | 告警发送队列满而丢弃的通知 |
| `litegate_vm_memory_bytes{type}`、`litegate_vm_processes`、`litegate_vm_run_queue` | BEAM 内存、进程数与运行队列 |

OpenTelemetry 指标复用链路导出的 `otlp_endpoint` 和 `otlp_headers`，并推送到该端点下的
`/v1/metrics` 路径。

## 链路导出

设置 `otlp_endpoint`，需要认证时设置 `otlp_headers`，再把 `otlp_enabled` 设为 true。
LiteGate 会在每个请求导出一条 trace，每个上游尝试导出一个子 span。

常见收集器：

| 收集器 | OTLP endpoint |
|---|---|
| Langfuse | `https://<host>/api/public/otel` |
| OpenTelemetry Collector | `http://localhost:4318` |

客户端携带 W3C `traceparent` 时会接入同一个 trace。开启 `otlp_bodies` 后，
请求和回复内容也会导出，并截断到 256KB。

## 告警和健康

告警渠道支持通用 webhook（POST JSON）、飞书、钉钉和企业微信群机器人，飞书与钉钉可配签名密钥。告警事件：

| 事件 | 触发 |
|---|---|
| `budget` | Key / 用户 / 标签的预算达到阈值 |
| `upstream_down` | 上游目标连续失败 |
| `plan_quota` | 订阅套餐额度达到阈值 |
| `balance_low` | 按量付费余额低于凭证选项 `balance` 里设的值 |
| `catalog_sync_failed` | models.dev 同步失败 |
| `login_brute_force` | 控制台登录连续失败 |
| `redact_ner_failed` | 小模型脱敏识别 1 分钟内失败次数达到阈值（缺省 3） |

规则支持阈值、静默期、确认和恢复通知。健康页汇总最近的上游失败、冷却状态、额度状态、出站速率和并发负载。

upstream_down 告警受 `alert_silence_ms` 静默期约束，恢复通知需持续健康 `alert_recover_ms` 才发送，
期间再次失败视为仍在故障、不重复告警。发送队列上限 1000 条，超出的通知在告警历史中记为 `dropped`。
通知文案的语言由运行参数 `alert_language`（`zh` / `en`）决定。
某事件没有启用的规则时不做任何判定。

`/health` 提供轻量服务健康检查：

| 状态 | 返回 |
|---|---|
| 正常 | 200 `{"status":"ok"}` |
| 最近 5 分钟有存储写盘错误或仍在连续失败 | 200 `{"status":"degraded","store":{...}}`（网关照常转发，日志与对话可能丢失；用量与会话汇总写失败时保留并自动重试） |
| mnesia 未运行 | 503 `{"status":"unavailable","mnesia":"..."}` |

请求数据由单写者异步落盘，写者邮箱在堆外；积压超过 `store_queue_soft` / `store_queue_hard` 时分级降级，
检索索引由独立进程写入。
