# D10 — 上游报错解释（参考 magpie）

状态：已实施（T37，v1.6.0）。
参考：magpie（yetone/magpie）的报错解释——`internal/provider/account.go`（每类账号的 `explain(status, body)`、`Provider.Explain`）、
`internal/gateway/upstream_said.go`（原话 / 判断分两行）、`internal/gateway/kept_error.go`（同协议保留错误体只改 message，
超长改成客户端协议的写法）、`internal/netproxy/why.go`（Go 网络错误 → 能照做的话）。
相关现状：`lg_llm_error`（分类、`to_client/3`）、`lg_web_llm_error`（网关自身错误）、`lg_provider_stream:error_frame/2`（开流后错误帧）、
`lg_router_attempt:attempt/6`（逐个候选、`attempts` 记录）、`lg_narrate`（决策叙述）。

## 1. 要解决什么

`lg_llm_error:classify/1` 已经把上游错误分成 `credit / quota / unserved / auth / rate_limit / server …`，用来决定回退和冷却；
但**这个判断只给了网关自己，客户端拿到的仍是上游原话**：

- 同协议 4xx 原样转发上游错误体（`to_client/3` 第一子句），跨协议只把 `message` 搬进客户端格式。原话经常误导：
  403 其实是余额不足、「负载已达上限」其实是繁忙不是额度、套餐不含该模型被说成 `model not found`、地域限制被说成无权限……
- **上游 401 被客户端当成自己的 Key 失效**：用户去换 litegate 的 Key，问题其实在管理员保存的上游凭证。
- **上下文超长各家说法不一**（`context length` / `maximum context` / `prompt is too long` / `输入长度超限` / 413 / 422），
  客户端 agent（Claude Code、Codex）只认自己协议的写法才会触发压缩，认不出就整轮失败。
- 网络层错误是 Erlang term：`Upstream connection failed: {tls_alert,{unknown_ca,…}}`、`nxdomain`、`econnrefused`。
- 上游回了网页（`not_api_reply`）只给 200 字节片段，看不出多半是 `base_url` 少了 `/v1` 或撞上 Cloudflare 验证页。
- 回退全部失败时，客户端只看到**最后一个**候选的错误（`attempt/6` 返回最后的 `E`），前面几个为什么失败只在日志里。
- 开流后的错误帧固定 `api_error` / 502，不分类型。

magpie 的做法：上游原话一字不改放第一行，网关的判断和建议放第二行（`magpie: …`），能让 agent 换个反应的错误（超长）
改成客户端协议的类型 / 错误码。litegate 照此做。

## 2. 目标与不做

目标：

- **G1** 客户端收到的上游错误：首行是上游原话 + 编号（HTTP 状态、错误码、request id），第二行 `litegate: …` 是解释与建议。
- **G2** 改写能改变客户端行为的错误：上下文超长改成客户端协议认的类型 / 错误码 / 状态。
- **G3** 网络、TLS、DNS、非 API 响应翻成人话。
- **G4** 回退全部失败时，第二行起汇总每个候选一句原因。
- **G5** 控制台日志详情、实时路由页（`lg_narrate`）显示同一份解释，中英文。

不做：

- 不调模型生成解释：纯规则表，热路径只在出错时多一次匹配。
- 不改分类、冷却、回退逻辑：解释只读 `classify/1` 的结果和 `attempts`。
- 不改 2xx 响应；不改网关自身错误（`lg_web_llm_error` 前几个子句本来就是 litegate 的话），只有 `no_available_target` 加汇总。

## 3. 消息格式

```
upstream: <上游原话> (HTTP 403, code 1113, request id req_abc)
litegate: <解释与建议>
```

- **首行**：`upstream: ` + 上游原话（`upstream_message/2` 取到的那句，原样）+ 括号里的编号。编号只列原话里没出现的；
  一个都没有就不加括号。只显示首行的客户端看到的仍是上游的话，用户能原样拿去问上游。
- **第二行**：只在有解释时出现，以 `litegate: ` 开头（对应 magpie 的 `\nmagpie: `）。多条解释用 ` — ` 连接。
- 原话里已有 `litegate:` 行（litegate 级联 litegate）时不再加一行，避免层层叠加。
- 首行前缀缺省 `upstream`，不暴露凭证名（凭证名是管理员起的，可能含内部信息）；`error_show_credential` 打开后写凭证名（§9-2）。
- 解释语言跟 `Accept-Language`，没有时英文（§9-3）。

## 4. 改写的位置

| 情形 | 现状 | 改后 |
|---|---|---|
| 同协议、上游 4xx（`to_client/3` 第一子句） | 原样转发错误体 | 保留错误体全部字段（status、type、code、param、未知字段），**只改 `error.message`**；错误体不是 JSON 或不是客户端协议的形状时按 `render/4` 重建 |
| 跨协议 | `render/4` 重建，message 为原话 | 同上，message 换成 §3 格式 |
| 网络 / 超时 / 非 API 响应（`mk/4` 构造） | message 是 litegate 自己的英文 | message 直接写解释（无「上游原话」行） |
| 开流后的错误帧（`error_frame/2`） | 固定 `api_error` / 502 | 同 §3 格式；type 按 kind 走 `type_of/3` |
| 回退全部失败 | 最后一个候选的错误 | 最后一个的首行 + 汇总（§6） |

实现：`lg_llm_error` 加 `explain/2`（或新模块 `lg_llm_explain`），返回 `undefined | {Key, Args}`；`to_client/3` 与 `error_frame/2`
多一个 `Ctx` 参数（`#{route, upstream_model, credential, protocol, base_url, provider, attempts}`）。解释文本按 `Key` 查表，中英文各一份。

## 5. 解释规则

规则表原则（沿用 `lg_llm_error` 已有约定）：**措辞样本只用真实上游返回的原文**，每条规则带一份原文样本进测试夹具。

### 5.1 按分类

| 编号 | 触发 | 解释（大意） | 额外动作 |
|---|---|---|---|
| E1 超长 | 4xx 且原话命中超长词表（`context length`、`maximum context`、`prompt is too long`、`too many tokens`、`input is too long`、`超出最大长度`、`输入长度`…），或 413 且原话指 token | 请求超出 `<upstream_model>` 的上下文窗口 | **改写**：OpenAI / Responses → status 400、`type: invalid_request_error`、`code: context_length_exceeded`；Anthropic → status 400、`type: invalid_request_error`，message 不含 `prompt is too long` 时前面补上。客户端据此压缩重试 |
| E2 余额 | `credit` | 上游账户余额不足，充值后恢复；与你的 API Key 无关 | — |
| E3 额度 | `quota` | 套餐额度用尽；有 `reset_at` 时写「约 <时刻> 重置」 | — |
| E4 不提供 | `unserved` | 这个上游的套餐不提供 `<upstream_model>`，与 Key 和请求内容无关 | — |
| E5 凭证 | `auth` 401 / 403 | **上游拒绝的是 litegate 保存的上游凭证，不是你的 API Key**；请管理员在控制台检查该路由的凭证 | **改写**：status 502、type `api_error`（§9-1） |
| E6 地域 | 原话命中地域词表（`unsupported_country_region_territory`、`not available in your region`、`User location is not supported`…） | 上游按出口地区拒绝：限制在模型 / 地区上，不在账号上；换出口地区或换上游 | — |
| E7 限流 | `rate_limit` | 上游限流；有 `Retry-After` 时写「N 秒后重试」 | — |
| E8 繁忙 | `server` 且 529 / 原话命中繁忙词表（`overloaded`、`负载已达上限`、`busy`） | 上游繁忙，不是额度问题，稍后重试 | — |
| E9 太大 | 413 且不是 E1 | 请求体超过上游上限：减少图片 / 附件 | — |
| E10 下线 | `lg_unfit:retired_error/2` 为真 | 上游已宣告该模型下线，本周不再尝试这个目标 | — |
| E11 网页 | `not_api_reply` 且片段是 HTML | 上游回了网页而不是 API 响应：多半 `base_url` 不对（少了 `/v1`），或被拦截（片段含 `Just a moment` / `cf-` 时指明 Cloudflare 验证页） | — |

### 5.2 网络（对应 magpie `netproxy/why.go`）

`connect_failed` / `request_failed` 的 Reason 按 term 模式匹配，不再 `~0p` 原样输出（原 term 附在括号里，便于排查）：

| 编号 | Reason | 解释 |
|---|---|---|
| N1 | `nxdomain` | 解析不到 `<host>`：检查凭证的 `base_url` 域名 |
| N2 | `econnrefused` | `<host:port>` 拒绝连接：服务没开或端口不对 |
| N3 | `ehostunreach` / `enetunreach` | 网络不通 `<host>` |
| N4 | `{tls_alert, {unknown_ca, _}}` / `bad_certificate` | 上游证书不受信任 |
| N5 | TLS 握手收到明文（`unexpected_message`、`record_overflow`） | 对端不讲 TLS：`base_url` 改用 `http://` |
| N6 | `closed` 且发生在首字节前 | 上游连上后立刻断开：常见于协议不对或被中间设备掐断 |
| N7 | `{timeout, first_byte}` / `idle` / `total` | 已有区分，补一句建议（调 `stream_idle_timeout_ms` 等对应参数） |

### 5.3 按供应商

`#lg_credential.provider`（L0/L1 供应商 id）对应一组专属规则，对标 magpie 每类账号的 `explain`。首批只放已有真实原文的：
GLM 1113 / 1308 / 1310、MiniMax 1008 / 2056（`classify/1` 已在用这些码，此处补上解释文字）。没有原文样本的不预先写。
实现按错误体里的码认（各家的码不重叠），不要求凭证标了供应商。

## 6. 回退全部失败的汇总（G4）

`attempt/6` 已在 `Out.attempts` 里记了每个候选的 `kind` 与 `message`。失败返回时：

```
upstream: <最后一个候选的原话> (HTTP 429)
litegate: tried 3 upstreams of model `claude-sonnet`, none answered:
- #1 quota, resets around 14:00
- #2 credential rejected by upstream
- #3 rate limited, retry in 20s
```

- 最多 4 行（与 `lg_narrate` 的 `MAX_CANDIDATES` 一致），超出写「…及其他 N 个」。
- 候选只写序号；`error_show_credential` 打开时写凭证名（同 §3）。
- 返回给客户端的 status / type 仍取最后一个候选的（不改现有语义）。
- `no_available_target`：实现时发现冷却中的目标只是排到最后、不会被剔除，这个错误只在路由一个可用目标都没有（全部禁用或被上游宣告下线）时出现，
  所以改为说明这一点，不列冷却原因（2026-12-02，T37 P2）。

## 7. 控制台

- 请求日志加字段 `explain`（`{Key, Args}` 列表，不存渲染后的文字），`lg_narrate` 的 `error` 行后跟解释，中英文沿用 `lg_narrate` 的语言机制。
- 日志详情里上游原话与解释分开显示，原话可复制。
- 不改 openapi（错误体结构不变，只是 message 内容变化）。

## 8. 分期与测试

- **P1**：§3 格式、§4 改写位置、E1 超长改写、N1–N7、E11。收益最大的是 E1（agent 能自动压缩）和 E5（不再误换 Key）。
- **P2**：E2–E10、§5.3 供应商规则、§6 汇总。
- **P3**：§7 控制台与 `lg_narrate`。
- 测试：`test/fixtures/upstream_errors/` 放真实错误体（按供应商分文件），eunit 逐条断言分类、解释 Key、改写后的 status / type / code；
  同协议透传断言除 message 外所有字段逐字节不变；流式错误帧单独覆盖。

## 9. 已定（2026-12-01，作者全部按建议定）

1. **上游 401 / 403（`auth`）回给客户端时改成 502**，type `api_error`；解释写明是上游凭证被拒、不是客户端的 API Key。
   破坏性变更，进 RELEASE NOTES / CHANGELOG 显著标注。（§5.1 E5）
2. **首行前缀缺省 `upstream`**，不暴露凭证名；运行参数 `error_show_credential`（缺省 false）打开后写凭证名。§6 汇总同样受它控制（关时只写序号）。
3. **解释语言跟 `Accept-Language`**（`zh*` → 中文，其余 → 英文），请求没带时用英文。
4. **运行参数 `error_explain`（缺省 true）**：关掉后回到现在的行为（同协议 4xx 原样转发、不加解释行、不改写超长、401/403 不改 502）。
