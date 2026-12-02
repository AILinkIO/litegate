# T37 — 上游报错解释

设计：[D10](../designs/D10-upstream-error-explain.md)（§9 四项已定，均按建议，2026-12-01）

## P1 格式、超长改写、网络与网页

**开关与语言**
- [x] 运行参数 `error_explain`（缺省 true）：false 时完全是现在的行为（`to_client/3` 原样转发、错误帧不变）
- [x] 运行参数 `error_show_credential`（缺省 false）：首行前缀写凭证名而不是 `upstream`
- [x] 解释语言：请求 `Accept-Language` 首选 `zh*` → 中文，其余 / 没带 → 英文
- [x] 控制台运行参数说明（中英文）、docs/configuration.md（中英文）

**消息格式（D10 §3）**
- [x] 首行：`upstream: <原话> (HTTP n, code x, request id y)`，编号只列原话里没有的
- [x] 第二行 `litegate: <解释>`，没有解释时不加；原话已含 `litegate:` 行时不叠加
- [x] request id 取响应头 `x-request-id` / `request-id`，或错误体 `request_id`

**改写位置（D10 §4）**
- [x] 同协议 4xx：保留错误体其余字段，只改 `error.message`；错误体不是客户端形状时按 `render` 重建
- [x] 跨协议：`render` 重建，message 用新格式
- [x] 网络 / 超时 / 非 API 响应：message 为解释，原 message 附在括号里
- [x] 开流后的错误帧：同格式，type 按 kind（`type_of/3`）
- [x] 实时语音（lg_web_realtime）错误同样走新格式

**规则**
- [x] E1 超长：4xx（400 / 413 / 422）且原话命中超长词表 → OpenAI / Responses 改 400 + `invalid_request_error` + `code: context_length_exceeded`；
      Anthropic 改 400 + `invalid_request_error`，message 不含 `prompt is too long` 时前面补上
- [x] N1–N7 网络：nxdomain、econnrefused、不可达、证书不受信任、对端不讲 TLS、首字节前断开、分级超时
- [x] E11 网页：HTML / Cloudflare 验证页 / 空响应

**测试**
- [x] lg_llm_explain 单测：首行编号去重、两行格式、中英文、凭证名开关、各规则（夹具用真实原文）
- [x] 同协议透传：除 message 外字段不变；超长改写三种协议；开关关闭时与现在逐字节相同
- [x] lg_web_llm 端到端：同协议 400、超长、流式错误帧、Accept-Language
- [x] CHANGELOG（中英文）

P1 补充（2026-12-02，未提交）：新模块 `lg_llm_explain`；`lg_llm_error` 加 `to_client/4`、`render/5`、`type_of/2`，网关自己产生的错误带
`cause`（`{network, connect | request, R}` / `{timeout, P}` / `{page, P}`）；语言由 HTTP 处理进程 `put_lang/1` 记在进程字典（开流后的错误帧在
`lg_provider_stream` 里生成，拿不到请求头）。eunit 512 全过、xref / dialyzer 干净、tsc 过；vitest 的 i18n 检查有 3 项失败，全在
`features/redact`（T36 已有代码：records.tsx 两处模板串、「知道了」缺译文、「上游凭证」两份译文不一致），与本任务无关。

## P2 其余分类、供应商规则、失败汇总

- [x] E2–E10 解释（余额、额度带重置时刻、不提供、上游凭证、地域、限流、繁忙、太大、下线）
- [x] E5：上游 401 / 403（auth）回给客户端改 502 + `api_error`（破坏性变更，CHANGELOG 显著标注；`error_explain` 关时不改）
- [x] §5.3 供应商规则：GLM 1113 / 1308 / 1310、MiniMax 1008 / 2056
- [x] §6 回退全部失败汇总（最多 4 行，`no_available_target` 附冷却原因）
- [x] 测试与文档

P2 补充（2026-12-02，未提交）：供应商规则按错误体里的码认（不要求凭证标了供应商）；`no_available_target` 只在路由没有可用目标
（全部禁用 / 下线）时出现（冷却中的目标只排到最后），改为说明这一点而不列冷却原因（D10 §6 已注明）。
P1 遗留的前端 i18n 失败已修（records.tsx 两处模板串改 t() 占位符、「知道了」补译文、脱敏页「上游凭证」改 `上游凭证@@flow`）。
eunit 517 全过、xref / dialyzer 干净、vitest 27 全过、tsc / oxlint 干净。

## P3 控制台

- [x] 请求日志加 `explain`（`{Key, Args}` 列表），`lg_narrate` 的 error 行后跟解释（中英文）
- [x] 日志详情原话与解释分开显示，原话可复制
- [x] 测试与文档

P3 补充（2026-12-02，未提交）：日志 `error` 加 `explain`（`[#{key, args}]`，元组键写成 `timeout.idle`，JSON 往返后也能渲染）、`upstream_status`、
`code`、`request_id`；`GET /api/logs/:id` 与会话详情按界面语言加 `error.explain_text`；`lg_narrate` 错误行后加 muted 行「说明：…」/「Why: …」。
界面在隔离实例截图核对过（中英文）。eunit 518 全过、xref / dialyzer 干净、vitest 27 全过、tsc / oxlint 干净。
