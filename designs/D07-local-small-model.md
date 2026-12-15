# D07 — 本地小模型：意图判断与脱敏识别

状态：第一轮、第二版均已实现并随 v1.4.0 发布（T35），§15 的修订随 v1.4.1 发布；识别开关、时限与失败处理后来移到脱敏中心（D08，v1.5.0），`redact_ner*` 参数已废弃。第二版（2026-12-01）整理全部已定需求，并新增「2B 为缺省」与「超时 / 失败策略可配置」；
依赖 beamai_extra v2.4.1（已发布）。

## 1. 背景

LiteGate 的意图路由已有三种判断方式：判断模型（`llm`）、决策模型（`systemone`，如百炼 decision-model-preview）、本地 Laya（`laya`）。
脱敏（Key / 路由选项 `redact`）只有规则：密钥类内容、`redact_rules` 自定义正则、`redact_pii` 选的身份证 / 银行卡 / 手机号。

锦书与观澜的测试显示 Qwen3.5 小模型在中文判断题上胜过 Laya（观澜 AL-01 G4/G10，检索相关性判断：
R@5 2B 0.858 / 0.8B 0.803 / Laya 0.703，MRR 0.626 / 0.517 / 0.449），而且小模型能做 Laya 做不了的事：
从文字里摘出人名、地址，用于脱敏。

## 2. 需求（已定）

| # | 需求 | 定于 |
|---|---|---|
| R1 | **保留 Laya**，不替换、不删 | 第一轮 |
| R2 | 两种组合都支持：**Laya 判断意图 + 小模型脱敏**；**只用小模型**，判断意图 + 脱敏 | 第一轮 |
| R3 | 先查 Laya 能不能脱敏；不能的话，**没有小模型就不能用模型脱敏**（规则脱敏照旧） | 第一轮 |
| R4 | 小模型要有 **Docker 部署** | 第一轮 |
| R5 | 小模型只经 **llama.cpp HTTP**（llama-server）调用，不内嵌 | beamai_extra 一轮 |
| R6 | **beamai_extra 作为外部依赖**（识别内核用 beamai_privacy） | 第一轮 |
| R7 | **2B 作为缺省模型**（0.8B 留作可选） | 第二版 |
| R8 | **超时时长可配置** | 第二版 |
| R9 | **识别超时 / 失败时的处理是一个开关**：直接跳过、只按规则脱敏；或者暂停这个请求（不发上游） | 第二版 |

R3 的查证结果：Laya 的题型只有 `choice` / `score` / `noul`，README 原话「It never generates text」——
它只能答「这段里有没有人名」，给不出位置，没法替换。⇒ 模型脱敏只能由小模型做。

关于 R9 的「暂停」，本稿理解为**拦下这个请求、返回错误、不发往上游**（客户端可重试），不是无限期等待。
理由见 §6.3。若本意是「一直等到识别完再发」，见 §6.5 的备选。

## 3. 部署组合

| 组合 | 配置 | 意图判断 | 脱敏 |
|---|---|---|---|
| 只用规则 | 都不配 | 判断模型 / 决策模型 | 规则 |
| Laya + 规则 | 起 laya 服务（`laya_enabled` 缺省开） | 本地 Laya | 规则 |
| **Laya + 小模型脱敏** | 起两个服务 + `slm_enabled` | 本地 Laya | 规则 + 小模型（人名 / 地址） |
| **只用小模型** | 起 slm 服务 + `slm_enabled` | 本地小模型 | 规则 + 小模型（人名 / 地址） |

意图判断方式按路由选（路由选项 `intent_engine`）；脱敏按 Key / 路由开（选项 `redact`），`slm_enabled` 与 `redact_ner` 都开着时自动叠加小模型识别。
地址都有缺省值（compose 里的服务名）：`laya_url` = `http://laya:4001`、`slm_url` = `http://slm:4002`；用不用由开关决定（1.4.0 之后的修订，见 §15）。

## 4. 架构

```
llama-server（decision/slm/，Qwen3.5-2B 缺省；compose 的 slm profile，只在 compose 网络内）
   ├─ 意图判断：lg_slm:classify/3,4              ← lg_rules:ask_slm（intent_engine = slm）
   └─ 脱敏识别：lg_slm_ner（beamai_privacy_llama） ← lg_web_llm:redact → lg_redact
                 chat_fun = lg_slm:ner_chat/2（经 lg_http）
```

- **依赖**：`{beamai_privacy, {git_subdir, "https://github.com/TTalkPro/beamai_extra.git", {tag, "v2.4.1"}, "apps/beamai_privacy"}}`。
  v2.4.0 起 beamai_core 是可选依赖（LiteGate 的 release 里不带它），识别器支持并发与按次时限，导出 `chat_body/2` / `chat_content/1`
  供宿主用自己的 HTTP 客户端；v2.4.1 起 `detect/3` 接选项 map，`on_timeout => error` 时给出明确的超时信号。本地联调可把 `_checkouts/beamai_privacy` 软链到 beamai_extra 工作区（`_checkouts` 已 gitignore）。
- **进程**：`lg_slm_ner` 在 `lg_provider_sup` 下（注册名 `lg_slm_ner`），`slm_enabled` 关着时闲着。
- 意图判断不经过 lg_slm_ner 的队列（单次前向、很快，直接经 lg_http）；llama-server 的槽由两者共享。

## 5. 意图判断（`intent_engine = slm`）

- **一道单选题、一次前向**：选项用单字母 A、B、C……（每个字母一个 token），最后一个是「以上都不是」；
  `max_tokens = 1`、`logprobs = true`、`top_logprobs = 20`，读第一个 token 在各字母上的分布，同一字母的变体（前导空格、小写）合并后在选项间归一化。
  不低于 `slm_min_prob` 才算命中。最多 25 条意图。
- ⛔ 每条意图一道是非题：Qwen3.5 是混合注意力，llama.cpp 对它复用前缀有限，N 道题 ≈ 把消息算 N 遍。
- `chat_template_kwargs.enable_thinking = false`（否则第一个 token 是思考），服务端要 `--jinja`。
- 只看最后一条用户消息的前 600 个字符（1.5.1 起；原为 2000，CPU 上预填充约 8ms/字，2000 字必然超时回退）。
- 结果按「意图列表 + 消息」缓存 10 分钟；失败或超时（`slm_timeout_ms`）改问后备判断路由（有配置时），否则本轮照常路由——与 Laya 同一套。
  选 `slm` 时后备判断路由可以不配。
- 意图判断的失败**不受 R9 开关影响**：判断不出来只是不按意图命中，不涉及隐私。

## 6. 脱敏识别

### 6.1 读什么、遮什么

- 只读**用户写的文字**（`lg_redact:user_texts/2`）：OpenAI / Anthropic 的 role = user 字符串内容与 text 部件（Anthropic 的 `tool_result` 块不算）；
  Responses 的字符串 `input`，或 role = user 输入项里的 `input_text` / `text`。
  系统提示、工具结果、助手回合不送——Codex / Claude Code 的工具输出动辄上万 token，CPU 上读不完；它们仍过规则。
- 认出的值作为**字面规则**（`lg_redact:entity_rules/1`，多模式匹配）在**整个请求体**里遮：历史、系统提示、工具结果里出现的同一个名字一并换掉。少于 2 个字的丢掉。
- 时间词组合（「明天下午」「周三上午10点」）小模型偶尔当成人名，`lg_slm_ner:time_phrase/1` 丢掉（beamai_privacy 的停用词只认单个时间词；以后可上移到 beamai_privacy）。
- 按正文 SHA-256 缓存识别结果（beamai_privacy_llama，存偏移不存正文），客户端每轮重发的历史只读一次；并发上限 `slm_concurrency` 与 llama-server 的 `-np` 对齐。

### 6.2 占位符

- 规则命中：`[[LG_SECRET_N]]`（与旧版相同，兼容）；人名 `[[LG_PERSON_N]]`；地址 `[[LG_ADDRESS_N]]`。类型名让上游模型知道这是什么。
- 同一请求内同一个值用同一个占位符，编号在各类型间共用（按出现顺序）；同位置同长度时规则优先于模型实体。
- 还原：回复（非流式 / 流式）写给客户端前换回原值；流式扣留按公共开头 `[[LG_` + 类型名 + 编号判断半个占位符。签名的思考块、加密内容不动（同旧版）。

### 6.3 超时与失败（R8、R9，新增）

**失败的种类**

| 情形 | 现在（第一轮） | 改后 |
|---|---|---|
| `slm_enabled` / `redact_ner` 关着 | 不做模型识别，只按规则 | 不变（这不是失败） |
| 超时：到 `redact_ner_timeout_ms` 还有消息没读完 | 只按规则（识别器悄悄回空） | 按开关 |
| 出错：连不上、HTTP 错误、回复不对、识别进程不在 | 拦下，503 | 按开关 |

**开关** `redact_ner_on_fail`：

- `rules`（缺省）——直接跳过，这一次只按规则脱敏，请求照常发出；记一行警告、计数。超时的那几段在后台继续读，客户端下一轮重发历史时补上。
- `block`——暂停这个请求：不发上游，回 **503** + `Retry-After`，错误信息说明是脱敏识别没完成。
  超时的情况下识别仍在后台继续，结果进缓存 ⇒ 客户端按 `Retry-After` 重试时通常直接命中缓存、请求放行。
  SDK（OpenAI / Anthropic）对 503 + Retry-After 默认会自动重试，用户基本无感。

为什么「暂停」= 拦下 + 可重试，而不是一直挂着等：网关请求有客户端超时、流式保活等约束；挂着等会占住连接，
服务坏了时会无限期卡住。拦下 + 后台续读 + 客户端重试，效果上等价于「等识别完再发」，又不会卡死。

缺省取 `rules`：与第一轮「超时按规则处理」的决定一致；`block` 给对隐私要求高、宁可不发也不漏的部署。
⚠ 行为变化：第一轮里「出错」是拦下（503），改后缺省变成按规则放行。

**超时时长** `redact_ner_timeout_ms`（R8）：已是运行参数，热改生效（`detect/3` 按次传时限）。缺省从 2000 改为 **3000**
（2B 第一次识别实测 3.3 s，之后 0.4–1.2 s；见 §9）。

**需要 beamai_privacy 配合**：现在的识别器到点只回空，调用方分不清「超时」和「确实没有」。要给出明确的超时信号：

```erlang
%% beamai_privacy_llama（新增，detect/2,3 行为不变）
detect(Server, Texts, #{deadline_ms => Ms,                 %% 缺省 = 启动时的 deadline_ms
                        on_timeout => empty | error})      %% 缺省 empty（同旧行为）
  -> {ok, [[span()]]}
   | {error, {timeout, Pending :: pos_integer()}}          %% on_timeout = error 且有没读完的段
   | {error, Reason}.
```

后台续读与缓存不受影响。LiteGate 总是传 `on_timeout => error`，再按自己的开关决定 `rules` 还是 `block`。
⇒ beamai_extra 出一个补丁版本（v2.4.1），LiteGate 依赖跟进。

**可观测**

- 指标 `litegate_redact_ner_total{result}`：`found` / `none` / `timeout` / `error`，外加 `action`：`rules` / `blocked`（失败时）。
- 日志：失败时记一行（原因、待读段数、动作），不带正文。
- 告警（可选）：新增告警事件 `redact_ner_failed`（连续失败 N 次，同 upstream_down 的口径），服务坏了能被发现——
  缺省 `rules` 时失败是静默降级，没有告警就可能长期只靠规则而不自知。

### 6.4 请求日志

请求日志与存储里保存的是脱敏后的请求体（同旧版）。拦下的请求不发上游、不计费；进实时请求面板（status 503）。

### 6.5 备选（未采用）

- **一直等**：`redact_ner_on_fail = wait`，识别不完不发。拒绝理由见 §6.3；若确实需要，可做成「最多再等 X 秒、仍不完则按开关」的两段式。
- **按 Key / 路由覆盖开关**：第一版只做全局运行参数；需要时在路由选项里加 `redact_ner_on_fail` 覆盖。

## 7. 缺省模型：2B（R7）

| 项 | 0.8B（可选） | **2B（缺省）** |
|---|---|---|
| 文件 | `Qwen3.5-0.8B-Q4_K_M.gguf`，532 MB | `Qwen3.5-2B-Q4_K_M.gguf`，1.28 GB |
| 意图判断（24 题） | 最高概率 17 / 24，阈值 0.4 时 18 / 24 | 最高概率 22 / 24，**阈值 0.6 时 23 / 24** |
| 识别（8 段） | 查准 3/7、查全 3/10 | 查准 7/10、查全 7/10 |
| 每次耗时（CPU，4 线程） | 意图 0.23 s、识别 0.17 s（多为回空） | 意图 0.53 s、识别 0.9 s；首次识别 3.3 s |

改动：

- `decision/slm/Dockerfile`：`SLM_MODEL=/models/Qwen3.5-2B-Q4_K_M.gguf`；
- `docker-compose.yml`：`SLM_MODEL_FILE` 缺省 `Qwen3.5-2B-Q4_K_M.gguf`；
- `decision/slm/download-model.sh`：缺省下载 2B（参数 `0.8b` 下载 0.8B）；
- `slm_min_prob` 缺省 **0.6**（0.4 是按 0.8B 定的）；用 0.8B 时文档建议调回 0.4；
- `redact_ner_timeout_ms` 缺省 **3000**；
- 启动预热（新增）：`lg_slm_ner` 在启动后、以及小模型被打开（或换了地址）时，向每个槽发一次识别请求（空文字），
  让系统提示与示例先进 llama-server 的提示缓存，避免第一个真实请求撞上 3 s 的首次处理。预热失败只记日志。

资源：2B 常驻约 1.3 GB 内存 + KV（每槽 4096，Qwen3.5 混合注意力，KV 很小）；线程数缺省 4，不要超过空闲核数。

## 8. 运行参数（最终）

| 参数 | 缺省 | 说明 |
|---|---|---|
| `slm_enabled` | **false** | 小模型总开关（§15） |
| `slm_url` | `http://slm:4002` | llama-server 地址（compose 里 slm 服务）；单独部署时改 |
| `slm_model` | 空 | 请求里带的模型名；只加载一个模型时留空 |
| `slm_min_prob` | **0.6** | 意图判断命中所需的最低概率 |
| `slm_timeout_ms` | 3000 | 意图判断超时，超时改问后备判断路由 |
| `slm_concurrency` | 2 | 同时在途的识别请求数，与 `-np`（`SLM_PARALLEL`）一致（需重启） |
| `redact_ner` | true | `slm_enabled` 开着时脱敏叠加小模型识别 |
| `redact_ner_timeout_ms` | **3000** | 识别最多等多久（R8） |
| `redact_ner_on_fail` | **`rules`** | 识别超时 / 出错时：`rules` 只按规则继续，`block` 拦下请求（503 + Retry-After）（R9，新增） |

环境变量照例 `LITEGATE_<参数名大写>`。`slm_enabled` 只在小模型服务确实在跑时打开（`block` 模式下服务不通会拦下全部开了脱敏的请求）。

## 9. 控制台

- 规则编辑器：判断方式多一个「本地小模型」，说明文字、后备路由提示里的超时参数随之变化；选它时后备路由可不配。
- 运行参数页：新分组「本地小模型」（`slm_*`）；「敏感信息脱敏」分组加 `redact_ner`、`redact_ner_timeout_ms`、`redact_ner_on_fail`。
  `redact_ner_on_fail` 用下拉框（`CHOICES`）：「按规则继续」/「拦下请求」。
- Key / 路由的「敏感信息脱敏」提示：配了小模型时还会识别人名 / 地址。
- 中英文翻译同步。

## 10. Docker 部署（R4）

- `decision/slm/Dockerfile`：Debian trixie 两阶段，从源码编译 llama.cpp `v1.1.0` 的 `llama-server`（静态链接 ggml、不要 libcurl、`GGML_NATIVE` 可关），
  运行层只有一个可执行文件 + libgomp；`/health` 健康检查；模型挂载到 `/models`。镜像 `litegate-slm:llama.cpp-v1.1.0`，约 111 MB。
- `decision/slm/download-model.sh <目录> [2b|0.8b]`：从 ModelScope（unsloth 量化版）下载、断点续传、SHA-256 校验，不对就删。`SLM_MIRROR` 换源。
- `docker-compose.yml`：`slm` 服务在 `slm` profile 下（`docker compose --profile slm up -d`），只在 compose 网络内，不映射宿主端口；
  `SLM_MODEL_DIR`（缺省 `./data/slm`）、`SLM_MODEL_FILE`、`SLM_THREADS`、`SLM_PARALLEL`、`SLM_CTX` 可调。
- compose 里**不**缺省设 `LITEGATE_SLM_URL`：没起 profile 时它会指向不存在的服务。`deploy/litegate.env.example` 里给出注释掉的示例。
- Laya 的部署（`decision/laya/`）不变。

## 11. 测试

- 单元：`lg_slm_tests`（选项与提示词、logprobs 解析与归一化、请求形状、未配置 / HTTP 错误、识别经 lg_http、时间词）、
  `lg_redact_tests`（实体规则在整个请求体生效、规则优先、user_texts 三种格式、带类型占位符的流式切分）。
- 网关：`lg_web_llm_tests` 的 `redaction_ner`（人名遮成 `[[LG_PERSON_1]]`、回复还原、出错 503 不发上游）、
  `slm_intent`（模拟上游当 llama-server，单选题 + logprobs，命中规则 2）。
- 真机：`lg_slm_live_tests`（`LG_SLM_LIVE_URL` 才跑）：24 道意图题、8 段识别样本、整条脱敏；打印各阈值下的准确率与查准 / 查全。
- 第二版要补：开关两档 × 超时 / 出错四种组合的网关测试（`block` 的 503 + Retry-After、不发上游；`rules` 放行且只遮规则命中）；
  超时后重试命中缓存放行；beamai_privacy 的 `on_timeout => error`；预热请求。

## 12. 真机数据（.13 CPU，llama.cpp v1.1.0，4 线程 2 槽）

**第一轮**（0.8B，10 道意图题）：最高概率 9 / 10，答对的概率 0.46–1.00 ⇒ 当时把 `slm_min_prob` 定为 0.4。识别一句 50 字约 0.8–1.5 s；
「明天下午」被当成人名 ⇒ 加时间词过滤。

**第二轮**（扩充题集：24 道意图题、8 段识别样本，同机前后各跑一遍）：

| | 0.8B | 2B |
|---|---|---|
| 意图：按最高概率 | 17 / 24 | 22 / 24 |
| 意图：阈值 0.4 / 0.5 / 0.6 / 0.7 | 18 / 17 / 15 / 14 | 22 / 22 / **23** / 23 |
| 意图：每题 p50 / 最慢 | 232 / 390 ms | 531 / 813 ms |
| 识别：查准 / 查全 | 3/7 / 3/10 | **7/10 / 7/10** |
| 识别：每段 p50 / 最慢 | 168 / 4238 ms | 908 / 3286 ms |

- 0.8B 不会选「以上都不是」：天气、猪肉价格、行程、相对论都判成「闲聊」（两题把握 0.75 / 0.96，阈值挡不住）；识别 8 段里 5 段回空。
- 2B 答对的多在 0.82–1.00（只有「『人工智能』用法语怎么说」0.42），答错的两题 0.59 / 0.44 ⇒ 阈值 0.6。
  识别错在：「成都」「万达酒店」当地址（过度遮，方向安全，但上游看到的内容变了）、「深圳南山区」单独成段；杭州长地址整段漏掉；
  「小陈」「老周」这类称呼两个模型都认不出。
- 题集是自拟的，偏少偏简单；正式定阈值要用请求日志里的真实消息再测（见 §14）。

**第二版**（缺省 2B、启动预热）：结果与第二轮一致（意图 0.6 时 23 / 24，识别 7/10 / 7/10）；第一次真实识别 3286 ms ⇒ **1473 ms**（预热生效）。
第一道意图题 2378 ms：与预热请求抢槽，仍在 slm_timeout_ms（3000）之内。

## 13. 实施现状与待改

已实现（第一轮，T35，未提交）：依赖 v2.4.0；lg_slm / lg_slm_ner；lg_redact 带类型占位符、实体规则、user_texts；
lg_web_llm 接入（超时按规则、出错 503）；`intent_engine = slm`；参数 `slm_*`、`redact_ner*`；指标；控制台；Docker；文档；测试。全量 450 个测试 0 失败，xref / dialyzer 干净。

第二版（已实现，未提交）：

1. beamai_extra：`detect/3` 支持选项 map（`on_timeout => error`）⇒ 发 v2.4.1；LiteGate 依赖跟进。
2. `redact_ner_on_fail`（`rules` | `block`）：lg_config、lg_web_llm（超时 / 出错统一按开关；`block` 回 503 + Retry-After）、
   参数校验（只认两个值）、控制台下拉框与说明、中英文翻译、文档。
3. 2B 缺省：Dockerfile、compose、下载脚本、`slm_min_prob` 0.6、`redact_ner_timeout_ms` 3000、文档里的阈值说明。
4. 启动预热（lg_slm_ner）。
5. 指标标签 `timeout` / `action`；（可选）告警事件 `redact_ner_failed`。
6. 测试补齐（§11 第二版部分）；CHANGELOG 注明「出错时缺省改为按规则放行」的行为变化。

第二版结果：全量 454 个测试 0 失败，xref / dialyzer 干净；前端 tsc / oxlint / vitest 通过；真机（2B 容器）跑过 lg_slm_live_tests。

beamai_extra v2.4.1 已发布（7d2185f）：已删掉 `_checkouts` 软链、`rebar3 upgrade beamai_privacy` 更新 rebar.lock，按 lock 重跑全量 454 个测试 0 失败、xref / dialyzer 干净，release 带 beamai_privacy-2.4.1。

## 14. 不做 / 以后

- 工具输出与系统提示的模型识别（太长，CPU 上读不完）；要做得有 GPU 或更快的模型。
- 用请求日志里的历史意图判断做正式评估集（Laya vs 0.8B vs 2B），标定 `slm_min_prob`。
- 规则内核换成 beamai_privacy 的 18 条规则（邮箱、护照、IBAN 等）——会改变现有脱敏范围，另议。
- 时间词过滤上移到 beamai_privacy；称呼类人名（小陈、老周）的识别（换提示词示例或换模型）。
- 按 Key / 路由覆盖 `redact_ner_on_fail`。

## 15. 1.4.0 之后的修订（仓主 2026-12-01）

1. **小模型用开关**，不再以「`slm_url` 有没有值」决定用不用：新增 `slm_enabled`（缺省关；开了才用，开之前先起服务）；
   `slm_url` 缺省为 compose 里 slm 服务的地址 `http://slm:4002`。`lg_slm:enabled/0` = 开关开着且地址非空，
   意图判断、脱敏识别、预热都看它；开关关着时选了「本地小模型」的路由与 Laya 关着时一样：有后备就问后备，没有就本轮照常路由。
2. **Laya 也给缺省地址**：`laya_url` 缺省 `http://laya:4001`；docker compose 新增 `laya` 服务（`--profile laya`，容器名 `litegate-laya`，
   模型目录 `LAYA_MODEL_DIR` 缺省 `./data/laya`，只在 compose 网络内）。开关仍是原有的 `laya_enabled`（缺省开，保持兼容）。
3. **规则编辑器的「判断方式」改成单选框**（radio group）：原来的切换按钮四个选项挨在一起，看不出选中的是哪一个。
4. **没开的本地判断方式不能选**：路由编辑器读运行参数，`laya_enabled` / `slm_enabled` 关着（或对应地址为空）时那一项置灰、不可点、标「（未开启）」，
   悬停说明原因；已经选了它的旧路由保留选择，「判断方式」下提示会直接改问后备判断（运行时本来就这样兜底）。
   在临时实例上用 Playwright 验证过：缺省只有小模型置灰；两个都关时两项都灰、点击不改变选择、提示出现。

升级注意：1.4.0 上靠设 `slm_url` 启用小模型的部署，升级后要再打开 `slm_enabled`。
