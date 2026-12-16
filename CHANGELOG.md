# 更新日志

[English](CHANGELOG.en.md) | 简体中文

格式参考 [Keep a Changelog](https://keepachangelog.com/zh-CN/1.1.0/)，版本号遵循语义化版本。
版本号以 `rebar.config` 的 release 为准，控制台侧栏与 `GET /api/version` 显示同一版本与 git commit。

## 1.7.5 — 2026-12-16

### 变更

- **后端依赖升级**：`bitcask` `16.1.0` → `16.1.1`（PATCH，接口不变）。

## 1.7.4 — 2026-12-14

### 变更

- **后端依赖升级**：`bitcask` `16.0.0` → `16.1.0`（libbitcask 15.1.0：高亮片段内容变化、锁竞态修复，接口不变）；
  `beamai_privacy`（beamai_extra）`v2.5.0` → `v3.0.0`（脱敏内核接口没有变化，仍不带 `beamai_core`）；
  `ranch` `2.2.0` → `2.5.0`（Cowboy 2.22 允许的范围内）；测试用 `meck` `0.9.2` → `1.2.0`。
- **控制台依赖升级**：`typescript` `6.0` → `7.0`，`@tanstack/react-table` `8.21` → `9.3`，`@hookform/resolvers` `5` → `7`，
  `@types/node` `25` → `26`；`vite` `8.4`、`vitest` `5.1`、`oxlint`、`lucide-react`、`@tanstack/react-query` / `react-router` /
  `router-plugin`、Radix UI、Tailwind CSS、React 19.3.1 等升到最新小版本。
  - 适配 TanStack Table 9：`components/data-table/*` 的 `Table` / `Column` 类型带上特性集（`StockFeatures`），
    `table.getState()` 改为 `table.store.state`。
  - Vite 配置：`advancedChunks` 改为 `codeSplitting`，`__dirname` 改为 `import.meta.dirname`。
- **Node.js 升到 26（当前 LTS）**：容器镜像前端构建阶段 `node:24-trixie-slim` → `node:26-trixie-slim`，CI 的 `node-version` 22 → 26，
  `web/package.json` 加 `engines.node: ">=26"`；本地构建控制台需要 Node.js 26 或更新版本。在 Node 26.15.0 下 `npm ci`、构建、测试与 lint 全部通过。

### 修复

- 控制台补上 1.7.2 漏掉的英文译文（「models.dev api.json 导入的处理超时」）。
- 环境变量按参数类型转换小数与选项（`LITEGATE_OUT_RATE_FACTOR`、`LITEGATE_*_MIN_PROB`、`LITEGATE_OUT_RATE_WAIT` 等原先原样传文本，算术处崩溃或选项匹配不上），非法值（含整数、布尔）记启动警告并回落到缺省值；控制台与配置导入也能改小数与选项参数了（原先报 400 / 导入后匹配不上）。
- `deploy/upgrade.sh` 的健康检查按 `LITEGATE_HTTP_PORT`（shell 环境变量或仓库根 `.env`，缺省 4000）探测宿主机端口，不再写死 4000，并去掉重复的镜像检查。
- `max_body_bytes` 每个请求都读取、改了立即生效，去掉误标的「需重启」；控制台运行参数页给真正只在启动时读取的参数标「需重启」。
- 接口文档补上 `GET /api/version` 与 `GET /api/live/stream`（SSE），测试按路由表核对。
- 控制台 `alert_silence_ms` 说明改为实际行为：作用于上游故障、脱敏识别失败与模型目录同步失败的告警，不只是目录同步失败。

## 1.7.3 — 2026-12-14

### 变更

- **HTTP 客户端 / 服务框架升级**：`gun` `2.1.0` → `2.9.0`，`cowboy` `2.13.0` → `2.22.0`；
  `cowlib` 因 Cowboy 依赖要求同步 `2.16.1` → `2.23.0`。

## 1.7.1 — 2026-12-14

### 变更

- **models.dev 同步超时可配置，默认 15 分钟**：新增运行参数 `catalog_fetch_timeout_ms`（缺省 `900000`），
  控制台或环境变量 `LITEGATE_CATALOG_FETCH_TIMEOUT_MS` 都能调整；目录响应慢、文件较大时不会再固定在 60 秒超时。

## 1.7.2 — 2026-12-14

### 修复

- **模型目录任务状态与互斥**：同步 / 导入的进行中状态持久化到 `catalog_sync`，控制台离开页面再回来也能继续显示；
  任务进行中时禁止再次同步、导入或写入自定义 / 覆盖模型（API 返回 `409 catalog_busy`），前端同步禁用对应入口。
- **大目录导入超时可配置，默认 15 分钟**：新增运行参数 `catalog_import_timeout_ms`（缺省 `900000`），可在控制台「模型目录」
  分组调整；较大 `api.json` 导入不会再固定在 60 秒时报 `Internal server error`。

## 1.7.0 — 2026-12-14

### 新增

- **流式推理失控保护**：模型连续推理约 `reasoning_guard_tokens`（缺省 16000，按 4 字节 / token 估）个 token 仍没有正文或工具调用时，
  网关结束上游流并提前收尾，不再一直等到上游的输出上限。起因：Codex 走 glm-5.3-flash 时有一次推理了 22 分钟、128,000 个推理 token、
  一个字的回答都没有，最后按 `max_output_tokens` 截断；这种推理不是逐字重复，复读检测认不出来。
  - Responses 客户端收到 `response.failed`，`error.code = reasoning_runaway`，`error.message` 用人话说明原因（语言跟 Accept-Language），
    可以重试；OpenAI / Anthropic 客户端同复读检测（`length` / `max_tokens`）。
  - 正文或工具调用一出现，连续推理计数就清零；只在流式、非 Responses 透传的路径上生效。
  - 与复读检测共用路由开关 `loop_guard`；运行参数 `reasoning_guard_tokens = 0` 关闭。
  - 请求日志加 `reasoning_runaway`，详情页「结束原因」旁显示「推理过长，提前结束」，处理过程里有说明行。

## 1.6.3 — 2026-12-14

### 变更

- **存储引擎**：Bitcask `13.2.0` → `16.0.0`（跨 15.0.0 / 15.1.0 / 15.2.0 / 16.0.0；13.3.0、14.0.0 没发出去，并入 15.0.0）。
  内嵌的 libbitcask `13.1.2` → `15.0.0`（上游 C++ ABI 变化对本项目无影响：从源码编、静态带入）。本项目只用 KV 与检索
  （`get` / `put` / `put_batch_atomic` / `range_fold` / `search_text` / `merge` 等），这些接口与盘上格式都没变，数据直接沿用，
  不用适配代码。中间版本里与本项目相关的只有：范围扫描改用免分配的批视图（语义不变）、查询缓存在统计重定基准时整体失效；
  布尔 / 短语 / 近邻 / 模糊 / 通配检索改用全局统计打分（本项目只用 `search_text`，不受影响）。
  16.0.0 把向量生成（embedding provider、本地 llama.cpp）拆到 `apps/bitcask_vector`，本项目不用 embedder，不需要加这个依赖。
- 本机已按 13.2.0 拉过依赖时，改 tag 后要 `rebar3 upgrade bitcask`（或 `rebar3 unlock bitcask` 并删掉
  `_build/default/lib/bitcask`）再编译。

## 1.6.2 — 2026-12-14

### 修复

- **Responses 客户端遇到复读检测时改发 `response.failed`**：以前复读被掐断后按长度上限收尾，转成 Responses 就成了
  `incomplete` / `max_output_tokens`，Codex 显示「Incomplete response returned, reason: max_output_tokens」，看起来像输出上限不够。
  现在以 `response.failed` 结束，`error.code = model_repetition`，`error.message` 写明 `litegate: 模型输出陷入复读…`（语言跟 Accept-Language），
  Codex 会显示原因并自动重试；未完成的输出项直接丢弃（不发 done 事件），失败的响应不存（不能当 `previous_response_id` 续接）。
  OpenAI / Anthropic 客户端不变（仍是 `length` / `max_tokens`）；原生 Responses 透传不做复读检测，也不变。

## 1.6.1 — 2026-12-07

### 修复

- **Responses API 的 `input_image.detail` 转成 Chat Completions 时丢弃不支持的值**（如 Codex 发来的 `original`）：
  Chat 的 `image_url.detail` 只接受 `auto` / `high` / `low`，原样透传新值会被 GLM 等上游拒绝（1210 参数错误）。

## 1.6.0 — 2026-12-02

### 新增

- **上游报错解释**（T37 P1，设计 D10，参考 magpie）：客户端收到的上游错误写成两行——首行 `upstream: <上游原话> (HTTP 403, code …, request id …)`，
  第二行 `litegate: <解释与建议>`。同协议的上游错误体只改 `error.message`，其余字段原样。
  - **上下文超长改成客户端协议认的写法**：OpenAI / Responses 为 400 + `invalid_request_error` + `context_length_exceeded`，
    Anthropic 为 400 + `invalid_request_error`、message 带 `prompt is too long`，Claude Code / Codex 等会压缩后重试，不再整轮失败。
  - 网络错误（解析不到域名、拒绝连接、证书不受信任、对端不讲 TLS、没回复就断开、连接超时）、分级超时、上游回网页 / Cloudflare 验证页 / 空响应，
    不再输出 Erlang 错误 term，而是一句能照着做的话（原信息附在括号里）。
  - 开流后的错误帧同样带解释，错误类型按分类（原来固定 `api_error`）。
  - 解释语言跟请求头 `Accept-Language`（`zh*` 为中文，其余为英文）。
  - 运行参数 `error_explain`（缺省开，关掉即原样转发）、`error_show_credential`（缺省关：首行前缀写 `upstream`，不暴露凭证名）。
  - （P2）余额、额度（带重置时刻）、不提供该模型、地域限制、限流（带秒数）、繁忙、请求体过大、模型下线各有解释；GLM Coding Plan / MiniMax 按错误码细说。
  - （P2）回退全部失败时附每个候选一行原因（最多 4 行）；路由没有可用目标（503）时说明原因。
  - （P3）请求日志记下解释（按 key 存，显示时按界面语言渲染）与上游状态码 / 错误码 / request id；日志详情把上游原话（可复制）、编号与说明分开显示，
    路由决策叙述在错误行后多一行「说明」。

### ⚠ 破坏性变更

- **上游拒绝凭证（401 / 403）回给客户端改为 502 + `api_error`**（原来原样回 401 / 403）：客户端看到 401 会以为自己的 API Key 失效。
  依赖 401 判断「litegate Key 无效」的脚本不受影响（litegate 自己的鉴权失败仍是 401）；需要旧行为时关掉 `error_explain`。

## 1.5.1 — 2026-12-01

### 变更

- **小模型意图判断只看前 600 字**（原 2000）：CPU 上预填充约 8ms/字，2000 字必然超时回退到后备判断；600 字能稳定在
  `slm_timeout_ms` 内返回。脱敏识别不受影响（仍分块处理全文）。
- **小模型容器缺省并发槽 2 → 4、总上下文 8192 → 16384**（`SLM_PARALLEL` / `SLM_CTX`）：脱敏识别（`slm_concurrency` = 2）与
  意图判断各有槽位、互不抢占；线程池整个服务共用，加槽不摊薄单次速度。⚠ 已有的 `litegate-slm` 镜像要重建或在 compose 里设这两个变量才会生效。
- **docker compose 不再写死宿主机路径**：数据目录与模型目录改由 `LITEGATE_HOST_DATA_DIR`（缺省 `./data/litegate`）、
  `SLM_MODEL_DIR`（缺省 `./data/slm`）、`LAYA_MODEL_DIR`（缺省 `./data/laya`）指定，可写进仓库根的 `.env`（已 gitignore）。
  ⚠ 升级：原来用缺省路径部署的，先在 `.env` 里把这三个变量设成原来的目录，再 `docker compose up -d`，否则会挂上一个空目录。

## 1.5.0 — 2026-12-01

### 新增

- **脱敏中心**：控制台「数据 › 脱敏」页集中管理脱敏（设置存运行参数 `redact_config`，随配置导出 / 导入）：
  - 范围：关闭 / 按 Key 或路由开启 / 所有对话请求；
  - 识别改用 beamai_privacy 2.5.0：22 类内置类型分三组，逐组总开关、逐类开关与动作（脱敏 / 只提醒 / 拦截 = 400）；
  - 脱敏词、从不脱敏名单；自定义类型（正则 + 校验 / 提示词 / 词表，样例必须命中）；
  - 保留格式替身：密钥、卡号 / 证件 / IBAN 与自定义类型可选 `shape`，按 API Key 稳定派生；整包、JSON 参数与流式还原；
  - 「试一试」按未保存的设置预览命中、脱敏后与还原后的文字；
  - 接口 `GET / PUT /api/redact/config`、`GET /api/redact/types`、`POST /api/redact/preview`；
  - 「总览」：时间段内遮掉几处、涉及请求、不同的值、只提醒，按天 / 按类型，Key → 上游凭证 / 模型桑基图与窄屏榜单，按请求列表（`GET /api/redact/summary`、`/api/redact/requests`）；
  - 「按值」：每个被遮的值的类型、开头、长度、次数、最近的 Key / 上游，只存 HMAC 摘要不存原值（新存储 `redact`，`GET /api/redact/values`）；
  - 请求日志新增 `redaction` 字段（按类型 / 来源计数、只提醒的类型、小模型状态），详情里显示；新指标 `litegate_redact_blocked_total{type}`。
    字段还包含 `shaped`（保留格式按类型计数）与 `fallback`（冲突退回占位符次数）。

### 变更

- **占位符按类型命名**：`[[LG_SECRET_N]]` 改为 `[[LG_API_KEY_N]]`、`[[LG_EMAIL_N]]`、`[[LG_EMPLOYEE_ID_N]]` 等（编号仍在各类型间共用）。
- 旧运行参数 `redact_pii`、`redact_rules`、`redact_ner*` 废弃、从运行参数页移除：`redact_config` 为空时由它们推导出等价设置，在「脱敏」页保存一次后不再生效。
- beamai_privacy 升到 v2.5.0。

## 1.4.1 — 2026-12-01

### 变更

- **本地小模型改用开关**：新增运行参数 `slm_enabled`（缺省关），打开后才用于意图判断与脱敏识别；
  `slm_url` 缺省改为 compose 里 slm 服务的地址 `http://slm:4002`。⚠ 从 1.4.0 升级：原来靠设 `slm_url` 启用的，
  要再打开 `slm_enabled`（否则小模型不再被调用，选了「本地小模型」的路由改问后备判断，脱敏只按规则）。
- **Laya 缺省地址**：`laya_url` 缺省改为 `http://laya:4001`，docker compose 新增 `laya` 服务（`--profile laya`）。
- 控制台规则编辑器的「判断方式」改成单选框（原来的切换按钮容易看不出选中的是哪一个）；运行参数里没开的「本地 Laya」
  「本地小模型」（`laya_enabled` / `slm_enabled` 关着或地址为空）置灰、不能选，已经选了的路由保留选择并提示会改问后备判断。

## 1.4.0 — 2026-12-01

### 新增

- **本地小模型**：新增 llama.cpp 的 `llama-server` 部署（`decision/slm/`、compose 的 `slm` profile、
  `decision/slm/download-model.sh` 下载并校验模型），运行参数 `slm_url` 等。缺省模型 **Qwen3.5-2B**（0.8B 可选：
  意图判断 24 题 23 对 vs 18 对、识别查全 7/10 vs 3/10，见 designs/D07）。
  - 路由判断方式新增「本地小模型」（`intent_engine = slm`）：一道单选题一次前向，读 logprobs 得概率，
    失败或超时改问后备判断路由。Laya 保留不变。
  - **脱敏识别人名 / 地址**：配了小模型时，开了脱敏的 Key / 路由会先让小模型从用户消息里摘出人名与具体地址，
    在整个请求里换成 `[[LG_PERSON_N]]` / `[[LG_ADDRESS_N]]`，回复中还原（运行参数 `redact_ner`、
    `redact_ner_timeout_ms`，缺省 3000）。识别超时或出错时按新开关 `redact_ner_on_fail`：`rules`（缺省）只按规则脱敏放行，
    `block` 拦下请求（503 + `Retry-After`，识别在后台继续，客户端重试时通常已就绪）。识别进程启动 / 配上地址时先预热。
    Laya 不支持脱敏，没有小模型时只有规则脱敏。
  - 识别内核来自 beamai_extra 的 `beamai_privacy`（作为依赖引入）。
- 指标 `litegate_redact_ner_total{result=found|none|timeout|error, action=pass|rules|blocked}`；告警事件 `redact_ner_failed`
  （1 分钟内识别失败次数达到阈值，缺省 3）。

## 1.3.2 — 2026-11-26

### 新增

- **控制台界面多语言**：控制台支持中文和英文，在顶栏或登录页的语言按钮切换，选择保存在浏览器中，
  缺省跟随浏览器语言。请求的路由决策叙述与接口文档页随界面语言返回（以 `Accept-Language` 传给后端）。
- **告警通知语言**：新增运行参数 `alert_language`（`zh` | `en`，缺省 `zh`），决定告警通知标题与正文的语言，
  与界面语言无关；运行参数页以下拉框设置，修改后新产生的通知立即生效。
- **英文文档**：新增 `README.en.md`、`CHANGELOG.en.md` 与 `docs/en/`，各页顶部可切换语言。

### 修复

- **接口文档页看不到 `POST /api/otlp/test-metric`**：该接口的分组「链路导出」未在 openapi.json 顶层声明，
  控制台只渲染已声明的分组。现归入「运行参数与存储」（与 `POST /api/otlp/test` 同组），并加测试检查所有分组均已声明。

## 1.3.1 — 2026-11-26

### 修复

- **Codex goal 会话经 Responses → Chat 转换时持续 400**：Codex 内部上下文输出（如
  `agent.goal_objective`）使用无 `call_id` 的 `function_call_output`，旧转换器将其判定为
  `Unsupported by target protocol`。现在转换为带 `<context_tool_output>` 标签的用户上下文消息；
  带 `call_id` 的正常工具结果行为不变。回归测试见 `lg_conv_responses_tests`。

## 1.3.0 — 2026-11-25

### 变更

- **存储引擎**：Bitcask `13.1.2` → `13.2.0`（MINOR）。上游这版只动了图层（图存储布局 2：大组的块目录外置成 B+ 树，
  新建的图库缺省是布局 2），本项目只用 KV 与检索接口、不用图层，KV 与检索的接口、NIF、内嵌的 libbitcask（仍是 13.1.2）
  与盘上格式都没变，数据直接沿用，不用适配代码。
- 本机已按 13.1.2 拉过依赖时，改 tag 后要 `rebar3 upgrade bitcask`（或 `rebar3 unlock bitcask` 并删掉
  `_build/default/lib/bitcask`）再编译。

### 修复

- **上游回复带 `Connection: close` 时，响应体超过 15 秒就被截断**，报
  `Upstream request failed: {closed,normal}`（502）。gun 收到带 `connection: close` 的响应头后进入 closing 状态，
  缺省 `closing_timeout` 15 秒一到就以 normal 断开连接，还在收数据的流（大模型的 SSE、慢的非流式响应体）随之失败。
  上游连接现在把 `closing_timeout` 设为 `infinity`，请求时长只受网关自己的分级超时约束
  （`upstream_timeout_ms` / `stream_idle_timeout_ms` / `stream_max_ms`）。回归测试
  `lg_http_pool_tests:connection_close_stream_outlives_closing_timeout`（两帧之间停 16 秒）。

## 1.2.2 — 2026-11-25

### 变更

- **存储引擎**：Bitcask `13.1.1` → `13.1.2`（PATCH）。上游只把内嵌的 libbitcask 从 13.1.1 升到 13.1.2，
  两边的库源码、Erlang/NIF 源码、C API 与盘上格式都没变，数据直接沿用，不用适配代码。
- 本机已按 13.1.1 拉过依赖时，改 tag 后要 `rebar3 upgrade bitcask`（或 `rebar3 unlock bitcask` 并删掉
  `_build/default/lib/bitcask`）再编译，rebar3 不会自己重拉已有的 checkout。

## 1.2.1 — 2026-11-24

### 变更

- **存储引擎**：Bitcask 从 `12.0.1` 升级到 `13.1.1`。盘上格式不变，KV 数据与 `store/search` 检索索引都直接沿用，
  不用重建；NIF 需重新编译。依赖写法随上游的 umbrella 结构改为
  `{bitcask, {git_subdir, "https://github.com/DavidAlphaFox/bitcask.git", {tag, "13.1.1"}, "apps/bitcask"}}`
  （rebar3 3.14+；拉取时用 sparse checkout，构建机的 git 需 2.25+）。
- **不要停在 13.1.0**：这个 tag 按 `git_subdir` 依赖时构建不通——`apps/bitcask/third_party` 是指向仓库根
  `third_party/` 的符号链接，在只含 `apps/bitcask` 的 sparse checkout 里悬空，旧 hook 又按
  `apps/bitcask/third_party/libbitcask` 初始化子模块，NIF 编不出来（`pathspec ... did not match`）。
  13.1.1 只修了这个 hook（按物理路径取子模块，悬空时把 `/third_party/` 加进 sparse 范围）；Erlang/NIF 源码、
  C API 与盘上格式和 13.1.0 完全相同，不用适配代码。
- 本机若按 13.1.0 拉过依赖：改 tag 后 rebar3 不会重新拉取已有的 checkout，需要
  `rebar3 unlock bitcask` 并删掉 `_build/default/lib/bitcask` 后再 `rebar3 compile`。
- 上游这段的行为变化对本项目没有影响：`range` / `range_fold` 改为读开始那一刻的快照（清理任务边扫边删、迁移分页、
  按小时聚合都不依赖迭代中看到自己的写）。
- 随上游修掉的问题：原子批里删除存在的 key 之后重开，12.0.x 会截断数据文件（删除与之后的写丢失）；清理任务大量删键，
  升级后不再有这个风险。
- **容器镜像**：三个构建阶段的基镜像统一为 Debian trixie（glibc 2.41）；前端从 `node:22-bookworm-slim`
  升到 `node:24-trixie-slim`（Vite 8 构建无告警，两条 vite 提示在 Node 22 下也相同，不是本次引入）。

## 1.2.0 — 2026-11-20

### 修复

- **MiniMax Responses 工具调用**：并行工具调用按 OpenAI 排序是「全部 call → 全部 output」，
  MiniMax 要求每个 result 紧跟对应 call，否则返回 2013
  「invalid params, tool call result does not follow tool call」。透传前按 `call_id`
  把结果移动到对应 call 后面，并去掉没有匹配 call 的孤立结果。

### 变更

- **存储引擎**：Bitcask 从 `6.6.0` 升级到 `12.0.1`。KV 数据与原始日志 / 配置格式无需迁移；
  NIF 与 native 库需重新编译（发布包已包含）。跨过 `8.1.0` 后，旧版 search checkpoint 与
  已封存 BM25 索引不能无损沿用，升级前需按部署文档重建 `store/search` 索引；原始检索文档
  保留，重建后历史日志仍可搜索。

## 1.1.1 — 2026-10-30

第二轮审查的 P0 回归修复、P1 稳定度加固与 P2 性能优化（[D05](designs/D05-regressions-stability-perf.md)，T16–T33），
以及控制台侧栏收起态修复。

### 修复

- **通配路由重启后 404**：通配前缀缓存改由常驻进程 `lg_route_cache` 持有并在启动时构建，
  不再随首个请求进程退出而销毁；重建先插入后删除，无空窗；名称恰好等于前缀（如 `or/`）时
  恢复为落到更短的通配（1.1.0 起误匹配为剩余部分为空）。
- **出站自适应限流**：清扫不再每分钟清空全部速率窗口；凭证更新后正确清除该凭证的学习状态；
  首次 429 的 Cap 按实测速率 × `out_rate_factor` 计算（1.1.0 恒为 `out_rate_min_rpm`）；
  同一波并发 429 只下调一次；带 Retry-After 的 429 同时建立 Cap；有上限时放行即预占，
  排队者不会在窗口滚动时一起放行；无 429 持续 4×`out_rate_recovery_ms` 后自动解除；
  学习状态 24h 无更新回收；排队等待成功后保留后续回退候选。
- **配置缓存**：导入 / 恢复配置后运行参数立即生效（此前需重启）；修复并发读写时旧值回写缓存；
  缓存随 lg_core 启停，`sys.config` 应用环境不再缓存。
- **冷却表清扫从未运行**：`lg_cooldown` 启动时调度首次清扫。
- **realtime（`/v1/live`）**：按 gun 2.x 消息格式识别上游断开并结束会话（此前会话挂起）；
  上游 WebSocket 连接校验 TLS 证书与主机名并带 SNI。
- **OTLP 导出进程崩溃**：队列超过 50% 字节阈值剥离请求体时计数出错导致进程崩溃，
  反复崩溃会使 lg_router 应用退出、节点停机。

### 稳定度

- **客户端断开感知**：排队、整轮重试等待、等上游响应头期间以及非流式请求中客户端断开，约 1s 内取消上游、
  释放并发名额并停止回退；请求日志记 499（`client_closed`），已产生的用量照常计费；非流式请求不再因断开
  丢失日志与预算记账。新增指标 `litegate_client_closed_total`。
- **存储写入背压与写盘错误**：写者邮箱移到堆外并按积压分级降级（`store_queue_soft` / `store_queue_hard`，
  计数 `litegate_store_degraded_total`），检索索引拆到独立进程；写盘错误计数 `litegate_store_write_errors_total`
  并使 `/health` 返回 degraded（此前静默丢失）；写失败或写者崩溃不再重复计入用量 / 会话；cask 句柄改由
  `lg_store_handles` 持有，写者重启期间响应缓存与 Responses 读取不再 500。
- **并发排队与限流槽位**：排队中断开的客户端立即移出队列，不再占满 `queue_limit`；并发控制进程重启时排队者
  立即返回；进程忙或不可用时按 busy 处理不再崩溃；限流并发槽位只归还实际持有的部分，占槽瞬间被 kill 不再泄漏。
- **额度 / 余额刷新去重**：每个凭证最多一个查询在进行，查询在独立 worker 中执行，高 QPS 下不再堆积刷新消息；
  控制台「立即刷新」超时返回当前状态（带 `refreshing` 标记），不再报错。
- **流式超时分级与上限（行为变更）**：首包后块间空闲超时由沿用 `upstream_timeout_ms`（300s）**改为
  `stream_idle_timeout_ms`，默认 120s**；新增流总时长上限 `stream_max_ms`（默认 30 分钟）；非流式响应体
  改为有上限的接收（`upstream_max_body_bytes`，默认 64MB，按发出请求后的总时长截止），SSE 单事件上限
  `sse_max_event_bytes`（默认 8MB）。新增指标 `litegate_upstream_timeouts_total{phase}`。
- **运行时与部署**：mnesia 改为 permanent 启动，`/health` 在 mnesia 未运行时返回 503；关停时暂停监听并等在途
  请求完成（`shutdown_drain_ms`）；新增 `http_max_connections`；compose 增加 `stop_grace_period: 60s` 与 nofile 65536；
  vm.args 删除无效的 `+K` / `+A`，增加 `+sbwt none +sbwtdcpu none +sbwtdio none` 与 `+Q 65536`。
- **schema 迁移**：迁移可重入（按表记录进度、识别已转换的记录），每个版本只备份一次；节点名与数据目录不符时
  拒绝启动，不再静默改写日志；`lg_schema:rename_node/1` 重写为可用的离线改名；`rebar3 shell` 节点名改为
  `litegate@127.0.0.1`，与 release 一致。
- **意图判断熔断**：判断者连续失败 3 次熔断 30 秒（`litegate_classifier_skipped_total`），相同判断并发合并；
  判断超时不再丢失日志与费用。
- **告警防抖**：规则缓存，无规则时热路径零开销；upstream_down 恢复需持续健康 `alert_recover_ms`，并受
  `alert_silence_ms` 静默期约束，抖动不再刷屏；发送队列上限 1000 条（`litegate_alert_dropped_total`）；
  连续失败计数 24h 无更新自动清理。

### 性能

- **SSE 增量解析**：只在新到的数据块中查找事件分隔符，`\r` 规范化只作用于单个事件；MB 级事件分 2000 块
  到达时解析从约 200ms 降到约 1ms，耗时与块数近似线性。
- **复读检测**：只处理新增文本，半行截到 1KB；单行 50KB 输出的内存分配从约 54MB 降到约 2.5MB。
- **流式文本累积**：拷贝 delta，不再钉住上游原始数据块；10 万 token 流的进程 binary 引用从约 3.4MB 降到 20KB 以内。
- **流式事件单次解码**：Responses 转换、think 拆分、结构化输出共用同一个已解码事件，每事件解码从最多 3～4 次降为 1 次。
- **上游背压与连接池**：流式上游开启 gun flow 控制（窗口 8 条），慢客户端时背压经 TCP 传回上游，处理进程邮箱
  不再无限增长；归还连接时池进程不再调用 gun，超限 / 过期连接异步关闭；每主机空闲上限 `upstream_pool_idle_max`
  （默认 128，原为固定 32）；新增 `litegate_upstream_connections_total{result}`。
- **存储查询**：`errors_only` 走错误索引（5 万条日志首页从约 125ms 降到 0.5ms）；概览与预算启动只读每小时总量 /
  费用分解行（15 天概览解码行数从 14400 降到 360）；告警列表只读最近时间窗口。
- **janitor**：删除每批 ≤1000 键并跨索引前缀合并，删除非 usage 数据时不再 flush 用量；响应缓存与 Responses 记录
  按过期索引的时间范围分批清理，不再整表解码后一次性大批删除。
- **rotate 策略**：按目标维护会话计数，10 万会话时单次选择从约 60ms 降到约 1µs。
- 出站限流判定复用尝试计划中的凭证记录；内置中间件（含 remote）在请求进程内运行，不再拷贝请求体
  （插件仍在独立进程中运行，超时可被打断）。

### 存储格式（向后兼容）

- 只新增派生数据：usage cask 的 `0xFF` 前缀行（每小时总量、费用分解、回填标记）、idx cask 的 `$e` 错误索引、
  cache / responses cask 的过期索引；原有键与值格式不变。升级后 janitor 在后台自动回填，回填完成前查询走原有路径，
  结果不变。可直接降级回上一版本；降级后再升级会自动补上降级期间写入的数据。详见 [部署](docs/deploy.md#升级)。

### 修复（续）

- 丢弃上游连接时先关闭、等连接进程退出后再按连接清理邮箱（含 `gun_down`），lg_otlp、lg_notify 等长生命周期进程
  不再累积残留消息。
- 复用连接失败后只在可判定请求未被上游处理时重发（gun 进程已退出，或发出后 50ms 内断开），避免重复发送 POST、重复计费。
- 健康页「最近结果」与实时视图「路由最近叙述」超过 24 小时未更新的条目会被清理。
- 配置备份：目录不可写、写入或改名失败时返回错误，不再导致进程崩溃；文件名精确到毫秒，同一秒内多次备份不再互相覆盖。
- 配置导出在只读事务中读取各表（对事务性写入是同一时刻的快照）。
- **管理 API 重复回复**：`lg_api_admin` 处理的资源（凭证、路由、运行参数等）回复后仍会落到 `lg_api` 的 404 兜底再回复一次，
  cowboy 因重复回复让连接进程崩溃，keep-alive 连接上的后续请求随之失败；现在只有未命中时才继续匹配。
- 模型目录：运行时修改 `catalog_sync_interval_ms` 下一轮即生效（包括从 0 开启）；从网络同步时若要删除 30% 以上现有
  模型则中止并记为同步失败（触发 `catalog_sync_failed` 告警），手动导入不受此限。
- **侧栏底部用户入口**：收起侧栏后头像图标被 flex 压缩变形，补 `shrink-0` 保持完整圆角方块。
- **侧栏版本号溢出**：版本号（`v<版本> · <commit>`）在收起态下换行并溢出侧栏边界，收起时不再渲染。

## 1.1.0 — 2026-10-21

内存安全与热路径性能治理，出站自适应限流，控制台登录与安全默认值收紧，Docker Compose 部署。

### 新增

- **出站自适应限流**（对所有供应商与模型统一生效）：按 `{凭证, 模型}` 记录最近一分钟出站 QPM，
  上游返回 429 时以 AIMD 反馈降低发送速率——首犯乘以 `out_rate_factor`、再犯减半、不低于
  `out_rate_min_rpm`，窗口内不再撞墙则按 `out_rate_recovery_ms` 自动回升。
  参数：`out_rate_enabled`、`out_rate_factor`、`out_rate_min_rpm`、`out_rate_recovery_ms`。
- **节流等待策略**：`out_rate_wait = queue`（默认，等待速率窗口滚动后放行）或 `fail`（立即返回 429）；
  凭证选项新增静态上限 `max_rpm`，生效上限取学习 Cap 与 `max_rpm` 的较小值。
- **出站速率观测**：控制台「上游健康」页显示每个凭证的出站 RPM 与冷却、节流状态，
  「仪表盘」新增 429 节流卡片，Prometheus 暴露 `litegate_out_qpm` 与 `litegate_out_throttled_total`。
- **非 chat 端点的 `stream: true` 兼容**：嵌入、重排等非流式端点忽略流式标记并按同步返回，
  请求日志记 `stream_ignored`，不再静默挂起。
- **TLS 监听**：`tls_enabled`、`tls_port`、`tls_cert_file`、`tls_key_file`；HTTPS 与明文监听可同时启用。
- **配置「需重启」标注**：只在启动时读取的参数（数据目录、监听地址与端口、最大请求体、TLS 相关）
  在控制台运行参数页标记为需重启生效。
- **控制台版本显示**：侧栏底部显示 `v<版本> · <commit>`，`GET /api/version` 返回版本与 commit，
  Docker 与 release 构建通过 `GIT_SHA` 注入。
- **Docker Compose 部署**：新增 `docker-compose.yml` 与 `deploy/litegate.env` 模板，
  镜像标签默认 `litegate:1.1.0`，状态固定在容器内 `/data`。
- **多实例部署文档**：`docs/deploy.md` 说明配额、并发、冷却、粘性、节流 Cap 均为节点本地的语义与折算方式。

### 变更

- **破坏性：非回环绑定默认拒绝启动**。HTTP 绑定非 loopback 地址、`console_auth = false`
  且未显式放行时网关启动失败并给出迁移指引：开启控制台登录、改绑回环地址，
  或设置 `allow_insecure_bind = true` 明确接受风险。详见 [配置](docs/configuration.md)。
- **OTLP 队列按字节封顶**：新增 `otlp_queue_max_bytes`（默认 64MB），队列达到阈值先剥离请求体，
  超限丢弃最旧条目，避免导出端不可达时链路在内存里无限堆积。
- 冷却（`lg_cooldown`）只负责失败退避，速率上限交给出站节流；上游 429 不再只降权。
- 版本号统一到 1.1.0（release、各 `*.app.src`、OpenAPI 与控制台显示一致）。

### 性能

- `lg_config:get/1` 两级缓存（persistent_term 存默认值 + 已解析值缓存），热路径读取零 Mnesia 访问。
- `lg_metrics` 渲染与快照改为 Rows → RowMap，消除按标签组合的 O(n²) 扫描。
- 通配路由匹配结果预编译进 ETS 缓存，路由写入后全量重建。
- `lg_store` 查询 flush 按范围拆分（`logs` / `all`），两类写出不互相阻塞。
- token 估算改为 binary 逐码点扫描，消除大字符串的 `characters_to_list` 分配。

### 修复

- `login_guard`、`cooldown`、`affinity`、`session` 状态表补齐周期清扫，长跑进程不再单调增长。
- `mw_remote` 动态原子改用 `binary_to_existing_atom`，避免远程中间件配置污染原子表。

## 1.0.0 — 2026-10-16

初始实现（工程内版本号 0.1.0）。

- 兼容 OpenAI 与 Anthropic 接口格式的 LLM API 网关，流式与非流式转发。
- 多凭证路由、优先级分组与失败回退，六种同优先级策略，路由别名与通配匹配。
- 规则路由（改写、注入、拦截）、会话粘性与上游亲和。
- 额度控制、预算与限流（入站 RPM/TPM/并发、上游并发闸、套餐额度）。
- 请求日志、会话、用量计费统计，Prometheus 指标、OTLP 链路导出与告警。
- React 管理控制台：模型目录、凭证、路由、API Key、接入指南、运行参数与用户。
- systemd 与 Docker 部署脚本，Mnesia/Bitcask 持久化与配置自动备份。
