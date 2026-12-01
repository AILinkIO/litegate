# 配置

[English](en/configuration.md) | 简体中文

## 配置分层

生效值按以下优先级读取：

1. Mnesia 中的运行参数，可在控制台修改。
2. `LITEGATE_<参数名>` 环境变量。
3. `sys.config` 应用环境。
4. 代码默认值。

只有 `lg_config` 声明过的参数可以读写，避免拼错的参数静默失效。

运行参数与环境变量两层的解析结果缓存在内存中：控制台修改、配置导入都会立即失效对应缓存；
环境变量只在首次读取时生效，修改后需重启。

## 核心参数

| 参数 | 环境变量 | 默认值 | 说明 |
|---|---|---|---|
| HTTP 端口 | `LITEGATE_HTTP_PORT` | `4000` | 网关和控制台监听端口 |
| HTTP 绑定地址 | `LITEGATE_HTTP_BIND` | `127.0.0.1` | 容器或反向代理场景可设为 `0.0.0.0` |
| 数据目录 | `LITEGATE_DATA_DIR` | `data` | Mnesia 和 Bitcask 的存储根目录 |
| 控制台登录 | `LITEGATE_CONSOLE_AUTH` | `false` | 是否要求控制台账号登录 |
| 初始管理员密码 | `LITEGATE_ADMIN_PASSWORD` | 随机生成 | 开启登录且没有账号时用于创建 admin |
| 加密主密钥 | `LITEGATE_ENCRYPTION_KEY` | `data/secret.key` | Base64 编码的 32 字节 AES-GCM 主密钥 |

其余参数、默认值、校验规则和说明见控制台的「运行参数」页。

### 超时、上限与关停

| 参数 | 默认值 | 说明 |
|---|---|---|
| `upstream_timeout_ms` | `300000` | 等上游响应头 / 流式首块数据的超时；非流式读响应体从发出请求起按此截止 |
| `stream_idle_timeout_ms` | `120000` | 流式收到首块数据后，块间空闲超过该值即结束（504，phase=idle）；上游 ping 注释帧也算数据 |
| `stream_max_ms` | `1800000` | 流的总时长上限（从开流起算），超过后即使上游仍在发数据也以错误帧结束（phase=total） |
| `upstream_max_body_bytes` | `67108864` | 非流式上游响应体上限，超过即中止读取、丢弃连接，返回 502 且不回退（phase=too_large） |
| `sse_max_event_bytes` | `8388608` | 单个未结束 SSE 事件的缓冲上限，超过即中止上游，以错误帧结束（phase=too_large） |
| `upstream_pool_idle_max` | `128` | 每个上游主机（协议 + 主机 + 端口）在连接池中保留的空闲连接上限，超出的连接归还时异步关闭；高峰并发高时调大可减少下一波的重新握手 |
| `http_max_connections` | `16384` | 每个监听器的连接上限（需重启） |
| `shutdown_drain_ms` | `20000` | 关停时等待在途请求完成的最长时间 |
| `store_queue_soft` / `store_queue_hard` | `5000` / `50000` | 存储写者积压降级阈值：超过 soft 丢弃对话、检索文档与响应缓存，超过 hard 只保留用量 |
| `alert_silence_ms` | `1800000` | 同一事件静默期内只通知一次；upstream_down 按目标 + 规则计算，静默期内再次故障既不告警也不发恢复 |
| `alert_recover_ms` | `60000` | 上游恢复后持续这么久没有再失败才发恢复通知 |
| `alert_language` | `zh` | 告警通知标题与正文的语言：`zh` 或 `en`，与控制台界面语言无关 |

监听器空闲超时固定为 `upstream_timeout_ms + 60s`（发送数据也会重置计时），不单独配置：HTTP/1.1 请求之间的
keep-alive 空闲由 cowboy 的 `request_timeout`（5s）管理，HTTP/2 的空闲计时是整条连接级别的，必须高于上游超时。

## 本地模型：Laya 与小模型

两种本地模型都是可选的独立服务，不打进网关镜像：

| | Laya（`decision/laya/`） | 本地小模型（`decision/slm/`） |
|---|---|---|
| 服务 | ggmlc 的 `laya serve`（TypeSafe System One 接口） | llama.cpp 的 `llama-server`（OpenAI 兼容接口），缺省 Qwen3.5-2B，可换 0.8B |
| 意图判断 | 路由判断方式「本地 Laya」（`intent_engine = laya`） | 路由判断方式「本地小模型」（`intent_engine = slm`） |
| 脱敏 | ⛔ 不支持：只回答分类题与是非题，给不出人名 / 地址在哪 | ✅ 从用户消息里识别人名、具体地址 |
| 开关 / 地址 | `laya_enabled`（缺省开）/ `laya_url`（缺省 `http://laya:4001`） | `slm_enabled`（缺省关）/ `slm_url`（缺省 `http://slm:4002`） |
| compose | `docker compose --profile laya up -d` | `docker compose --profile slm up -d` |

可以按需组合：

- **只用规则脱敏**：两个都不用（`laya_enabled`、`slm_enabled` 关着，或路由不选它们）。开了脱敏（Key 或路由选项 `redact`）时只按规则遮密钥类内容与 `redact_pii` 选的个人信息。
- **Laya 判断意图 + 小模型脱敏**：两个服务都起，打开 `slm_enabled`；路由选「本地 Laya」，脱敏由小模型补上人名 / 地址。
- **只用小模型**：只起小模型服务、打开 `slm_enabled`；路由选「本地小模型」，同一个服务既判断意图又做脱敏识别。

没有小模型时不能用模型脱敏（Laya 做不了），规则脱敏照常。

### 小模型参数

| 参数 | 默认值 | 说明 |
|---|---|---|
| `slm_enabled` | `false` | 小模型总开关：打开后才用于意图判断与脱敏识别；打开前先起服务 |
| `slm_url` | `http://slm:4002` | llama-server 地址，缺省是 compose 里 slm 服务的地址；单独部署时改 |
| `slm_model` | 空 | 请求里带的模型名；只加载一个模型时留空 |
| `slm_min_prob` | `0.6` | 意图判断命中所需的最低概率（按 2B 定；用 0.8B 时调到 0.4，最好按自己的数据再标定） |
| `slm_timeout_ms` | `3000` | 意图判断超时，超时改问后备判断路由 |
| `slm_concurrency` | `2` | 同时在途的脱敏识别请求数，与 llama-server 的 `-np`（容器的 `SLM_PARALLEL`）一致（需重启） |
| `redact_ner` | `true` | `slm_enabled` 开着时脱敏用小模型识别人名 / 地址 |
| `redact_ner_timeout_ms` | `3000` | 小模型识别最多等多久（2B 首次约 3.3 s，之后约 0.4–1.2 s） |
| `redact_ner_on_fail` | `rules` | 识别超时或出错时：`rules` 只按规则继续，`block` 拦下请求 |

意图判断是一道单选题、一次前向：选项用单字母，读第一个 token 的概率分布（`logprobs`），不让模型生成文字。

脱敏识别只读**用户写的文字**（role = user 的消息；系统提示、工具结果、助手回合不送），认出的值在整个请求里都换成
`[[LG_PERSON_N]]` / `[[LG_ADDRESS_N]]`（规则命中仍是 `[[LG_SECRET_N]]`），回复写给客户端前换回原值。
按正文哈希缓存，客户端每轮重发的历史消息只读一次。

识别**超时**（到 `redact_ner_timeout_ms` 还有消息没读完）或**出错**（服务连不上、HTTP 错误）时，按开关 `redact_ner_on_fail`：

- `rules`（缺省）：这一次只按规则脱敏，请求照常发出；记一行警告、计入 `litegate_redact_ner_total{action="rules"}`。
- `block`：拦下请求，返回 503 和 `Retry-After`（秒数 = 识别时限向上取整），不发上游、不计费。

两种情况下没读完的消息都在后台继续读、进缓存：`rules` 下客户端下一轮重发历史时补上；`block` 下客户端按 `Retry-After`
重试时通常已经就绪（OpenAI / Anthropic 的 SDK 对 503 默认会自动重试）。服务坏了时 `block` 会拦下所有开了脱敏的请求，
所以只在小模型服务确实在跑时才打开 `slm_enabled`；`rules` 下服务坏了是静默降级，建议配一条「脱敏识别失败」告警（告警事件
`redact_ner_failed`，1 分钟内失败次数达到阈值时通知，缺省 3 次）。

`slm_enabled` 打开（或换了地址）后会先预热：向每个槽发一段短文字，让提示词先进 llama-server 的缓存。

部署：

```sh
decision/slm/download-model.sh /home/david/apps/slm          # 下载 Qwen3.5-2B 并校验（加参数 0.8b 下载 0.8B）
docker compose --profile slm up -d                           # 起 litegate-slm（首次编译 llama.cpp）
# 控制台运行参数打开 slm_enabled（或 deploy/litegate.env 里 LITEGATE_SLM_ENABLED=true）；slm_url 缺省即 http://slm:4002
```

不用 compose 时见 `decision/slm/Dockerfile` 头部的 `docker run` 写法。模型目录、线程数、槽数用 compose 的
`SLM_MODEL_DIR`、`SLM_MODEL_FILE`、`SLM_THREADS`、`SLM_PARALLEL` 调整。换 0.8B：`SLM_MODEL_FILE=Qwen3.5-0.8B-Q4_K_M.gguf`，
并把 `slm_min_prob` 调到 0.4（0.8B 不太会选「以上都不是」、识别查全低，见 `designs/D07-local-small-model.md`）。

## 安全

- 默认只绑定 loopback，适合本机使用。
- 暴露到 localhost 以外前，先创建管理员，并把 `console_auth` 设为 true。
- 公网部署优先由反向代理终止 TLS，并限制 `/console` 和 `/api` 的访问来源。
- 优先通过环境变量注入 `LITEGATE_ENCRYPTION_KEY` 和 `LITEGATE_BACKUP_PASSPHRASE`，
  避免这些口令落在数据库里。
- 加密主密钥丢失后，已保存的上游凭证将无法解密。

## 数据和备份

数据目录包含 Mnesia 配置、Bitcask 运行数据，以及未设置环境主密钥时自动生成的加密密钥。
做完整备份前先停止服务，然后复制整个目录。

可以在控制台开启配置自动备份。备份会按固定间隔写入配置的备份目录，使用口令加密，
并按保留份数滚动清理。

### 安全绑定（1.1.0 破坏性变更）

非回环绑定地址（如 `0.0.0.0`）且 `console_auth` 为 `false` 时，网关**拒绝启动**，
防止管理 API（凭证明文、中间件配置）在无鉴权状态下暴露到网络。

迁移方式（三选一）：
1. 启用控制台登录：设 `LITEGATE_CONSOLE_AUTH=true`，首次启动用 `LITEGATE_ADMIN_PASSWORD` 创建管理员。
2. 改绑回环地址：设 `LITEGATE_HTTP_BIND=127.0.0.1`（反向代理/隧道转发到网关）。
3. 明确接受风险：设 `LITEGATE_ALLOW_INSECURE_BIND=true`（仅限受信任的隔离网络）。

`/health`、`/metrics`（带 token）与 `/v1`（API Key 鉴权）不受此约束，只影响管理面启动条件。
