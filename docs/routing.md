# 路由

[English](en/routing.md) | 简体中文

## 路由匹配

网关按以下顺序匹配请求的模型名：

1. 精确路由名。
2. 路由别名。
3. 前缀最长的通配路由。

API Key 可以限制可调用的路由，路由也可以限制可访问的 API Key。两边同时允许时请求才通过。

## 目标和回退

路由包含多个目标；每个目标把路由模型映射到一个凭证和一个上游模型。目标先按优先级升序分组，
组内按配置的策略排序。出现可回退失败时继续尝试下一个候选。

可回退失败包括限流、上游或网关超时、网络错误、上游凭证鉴权失败、额度耗尽和 5xx 响应。
表示请求本身无效的 4xx 会直接返回给客户端。流式请求只有在向客户端发出内容前才能回退。

## 同优先级策略

| 策略 | 值 | 行为 |
|---|---|---|
| 按权重随机 | `weighted` | 按权重无放回抽样 |
| 按顺序 | `order` | 一直使用第一个目标，直到失败或额度耗尽 |
| 轮流 | `rotate` | 优先最近会话最少的目标，数量相同时轮转 |
| 用得少的优先 | `usage` | 优先套餐窗口已用比例低的目标 |
| 先重置的优先 | `smart` | 接近耗尽时优先选择最早重置的套餐凭证 |
| 周进度 | `pace` | 按套餐剩余比例和剩余时间选择 |

后三种策略依赖可用的套餐额度信息。没有这类信息的普通凭证之间仍按权重随机排序。

## 会话粘性

LiteGate 从常见客户端请求头和请求字段识别会话。粘性让同一段对话尽量留在已经回答过它的凭证上，
以便命中上游提示词缓存。

默认范围是保留当前轮次的粘性；新轮次开始时，缓存仍有价值则继续保留。路由选项可以改成整个会话
或关闭粘性。显式命中的路由规则优先于粘性。

## 规则和意图路由

规则（路由选项 `rules`，最多 16 条）在目标选择前执行，从上往下第一条命中的生效。命中的规则有两种动作（二选一）：
`use` 把请求转给另一条路由，`skip` 在本次请求里跳过列出的凭证或嵌套路由。

条件（`when`，同时满足才命中）包括：

- 提示 token 数（`min_tokens` / `max_tokens`）。
- 是否包含图片（`images`）或开启推理（`thinking`）。
- 客户端接口格式（`client`：openai / anthropic / responses）。
- 识别出的客户端工具（`tool`，如 `claude-code`、`codex`）。
- 请求标签（`tags`）。
- 本地时段（`hours`，时区按运行参数 `timezone_offset_min`）。
- 分类得到的意图（`intent`）。

新的一轮（最后一条消息是用户发言）重新判定，同一轮的后续请求沿用这一轮的判定。

意图判断方式由路由选项 `intent_engine` 决定：

| 值 | 判断方式 |
|---|---|
| `llm`（缺省） | 问判断模型路由（`classifier`），回答开头的序号对应意图 |
| `systemone` | 先问决策模型路由（`decision_route`，TypeSafe System One，如百炼 decision-model-preview；问法 `decision_style` 为 `choice` 或 `noul`），失败或超时改问 `classifier` |
| `laya` | 先问本地 Laya 服务，失败、超时或 `laya_enabled` 关着时改问 `classifier` |
| `slm` | 先问本地小模型（llama-server 上的 Qwen3.5），失败、超时或 `slm_enabled` 关着时改问 `classifier` |

概率低于配置阈值时视为不命中；没有配置后备 `classifier` 时本轮不按意图命中、照常路由。判断结果按「消息 + 意图列表」缓存 10 分钟。
两种本地模型的区别与部署见[配置 · 本地模型](configuration.md#本地模型laya-与小模型)。

判断者（classifier / decision_route）连续失败 3 次后熔断 30 秒，期间本轮不按意图命中（decision_route 熔断时
直接改问 classifier）；到期后放行一个试探请求，成功即恢复、失败重新熔断。相同消息与意图列表的并发判断只调用
一次判断模型。判断超时后调用方不再等待，但判断调用会继续跑完并照常记日志、计费（超过 60 秒才强制结束）。

## 并发、冷却和重试

凭证可以设置并发上限。凭证繁忙时优先改用其他目标；没有其他目标时进入排队。排队中的客户端断开会立即移出队列；
并发控制进程重启时排队者立即返回，不会永久阻塞。

冷却时长按失败类型区分。限流响应使用 `Retry-After`；额度耗尽使用上游返回的重置时刻；
鉴权、余额和普通失败使用配置的基础时长或指数增长时长。请求成功后清空连续失败计数。

所有候选都繁忙或暂时不可用时，网关可以等待后整轮重新评估路由，等待轮数和总时长受配置限制。

## 路由选项

路由的 `options`（控制台路由编辑器里的各项设置）：

| 选项 | 取值 | 说明 |
|---|---|---|
| `strategy` | 见上文「同优先级策略」 | 同优先级目标的排序策略，缺省 `weighted` |
| `affinity` | `auto` / `session` / `off` | 会话粘性范围：缺省 `auto`（当前轮次，缓存仍有价值时跨轮保留）、整个会话、关闭 |
| `rules` / `classifier` | 见上文「规则和意图路由」 | 规则列表与后备判断路由 |
| `intent_engine` / `decision_route` / `decision_style` | 见上文 | 意图判断方式 |
| `cache_ttl_s` | 秒数，0 关闭 | 响应缓存：非流式对话与 embeddings 请求按请求内容缓存成功的结果；命中不访问上游、用量与费用记 0（另记 `saved_usd`），响应头 `x-litegate-cache`；客户端带 `cache-control: no-cache` 时跳过 |
| `loop_guard` | 布尔，缺省开 | 流式复读检测与推理失控保护，见[配置 · 流式保活与输出保护](configuration.md#流式保活与输出保护) |
| `redact` | 布尔 | 脱敏范围为「按 Key 或路由开启」时，对走这条路由的请求脱敏，见[配置 · 脱敏](configuration.md#脱敏) |

API Key 也有选项 `redact`，含义同上。

## 凭证选项

| 选项 | 取值 | 说明 |
|---|---|---|
| `max_concurrency` | 整数，0 不限 | 单凭证并发上限，满时排队（`queue_limit` / `queue_wait_ms`） |
| `max_rpm` | 整数，0 不限 | 出站每分钟请求数的静态上限，与自适应限流学到的上限取较小值 |
| `plan` | 对象 | 订阅套餐额度查询配置，供 `usage` / `smart` / `pace` 策略与额度告警使用 |
| `balance` | 对象 | 按量付费余额查询配置，可设低余额告警 |
| `responses_api` / `responses_base_url` | 布尔 / URL | 上游支持原生 Responses 接口时直接透传 `/v1/responses`，可另配接口地址 |
| `structured_output` | `native` / `tool` | Anthropic 协议上游的结构化输出写法；不设时 api.anthropic.com 用 `native`，其余用 `tool`（强制调用同名工具） |
| `think_tags` | `split` | 把正文里的 `<think>…</think>` 移到 `reasoning_content`（如 MiniMax 的 OpenAI 兼容接口） |
| `prompt_cache` | `auto` | Anthropic 协议上游：客户端没带 `cache_control` 时自动在系统提示、工具定义与最后一条用户消息上加缓存断点 |
| `media_api` | `openai` / `minimax` | 图片生成与语音合成的上游格式 |
| `extra_body` | 对象 | 合并进每个上游请求体的额外字段（不覆盖 `model`、`messages`、`input`、`stream`、`stream_options`） |
