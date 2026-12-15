# D08 — 脱敏中心：分类开关、自定义类型与总览

状态：已定稿（2026-12-01，§10 仓主全部按建议定），已实施（任务 [T36](../tasks/T36-redaction-center.md)，v1.5.0）。
参考 magpie（yetone/magpie，MIT）的脱敏页与「要遮什么」设置，Keelson `designs/privacy-masking.md` §1 有它的源码笔记。
依赖 beamai_extra **v2.5.0** 的 beamai_privacy（类型目录、提示词规则、新内置类型；设计见 beamai_extra `designs/privacy_catalog_cues.md`）。

## 1. 现状与问题

| 现在 | 问题 |
|---|---|
| 开关：Key / 路由选项 `redact`（布尔） | 只有「开 / 不开」，要遮哪些类型没法逐项定 |
| 规则：运行参数 `redact_rules`（自定义正则的 JSON 串）、`redact_pii`（逗号分隔的 `id_card,bank_card,phone`） | 一串文本当配置，不直观；内置只有 8 条密钥规则 + 3 类个人信息 |
| 模型：`slm_enabled`、`redact_ner`、`redact_ner_timeout_ms`、`redact_ner_on_fail` | 和脱敏的其他设置散在运行参数页各处 |
| 占位符：规则命中一律 `[[LG_SECRET_N]]`，模型实体 `[[LG_PERSON_N]]` / `[[LG_ADDRESS_N]]` | 邮箱、手机号也叫 SECRET，上游模型和用户都看不出是什么 |
| 记录：请求日志只有一个数字 `redacted`（这次遮了几处） | 看不到遮了哪些类型、哪些客户端发出最多、发去了哪些上游；没有总览 |

## 2. 需求

| # | 需求 | 来源 |
|---|---|---|
| R1 | Laya 的缺省地址要有 | 已在 1.4.1 落地：`laya_url` 缺省 `http://laya:4001`，生产上来源显示「默认值」。若控制台仍显示空，需复查 |
| R2 | 脱敏是**一组参数**：总开关 + 每一类各自开关（照 magpie 2.png） | 仓主 |
| R3 | 参考 magpie 的 UI：总览（1.png）、按请求 / 按值的记录、「要遮什么」设置 | 仓主 |
| R4 | 我们自己的特色：**自定义脱敏类型**——按正则、按提示词（「工号：」「合同编号是」后面的值）、按词表识别，**新增类型**并有自己的占位符名 | 仓主 |

## 3. 配置模型

脱敏设置从运行参数里搬出来，成为一份结构化配置（mnesia，随配置备份 / 导入导出走）：

```jsonc
{
  "scope": "opt_in",              // off | opt_in（Key / 路由选项 redact 开着的请求，现状）| all（所有请求）
  "record": true,                 // 脱敏记录：按值的明细（§6.2）；关掉只留计数
  "groups": {                     // 分组总开关（2.png 的「脱敏密钥」「脱敏个人信息」）
    "secret": true, "pii": true, "network": true, "custom": true
  },
  "types": {                      // 每一类：开关 + 动作；没写的取类型目录里的缺省（§4）
    "EMAIL":   { "enabled": true,  "action": "mask" },
    "IP":      { "enabled": false, "action": "mask" },
    "API_KEY": { "enabled": true,  "action": "block" }
  },
  "model": {                      // 本地小模型识别（原 redact_ner*；还要 slm_enabled 开着）
    "enabled": true, "timeout_ms": 3000, "on_fail": "rules"
  },
  "words": [ { "text": "张三", "type": "PERSON", "ignore_case": false, "whole_word": true } ],   // 脱敏词
  "never": [ "hi@corp.cn", "build-*-public" ],                                             // 从不脱敏
  "custom_types": [ … ]           // §5
}
```

- **动作**（magpie 同款）：`mask` 换成占位符 · `warn` 原样发出、只记录 · `block` 拦下请求（400，说明哪一类触发）。
- **接口**：`GET / PUT /api/redact/config`（整份读写，带校验）、`POST /api/redact/preview`（试一试，§7）、`GET /api/redact/types`（类型目录）。
- **迁移**：第一次读不到这份配置时，从旧参数生成——`redact_pii` 的三类开、其余个人信息按目录缺省；`redact_rules` 每条变成一个正则型自定义类型；
  `redact_ner*` 进 `model`。旧参数从运行参数页移除（仍读一次用于迁移，文档注明废弃）。
- Key / 路由选项 `redact` 不变（`scope = opt_in` 时决定哪些请求脱敏）；以后可加「按 Key / 路由选配置档」，第一版不做。

## 4. 类型目录（内置）

识别内核改用 beamai_privacy 的规则（已是依赖），litegate 只保留 JSON 遍历、按请求编号的占位符、流式还原这一层。
占位符一律 `[[LG_<类型>_<N>]]`，类型名就是下表的代码（邮箱是 `[[LG_EMAIL_3]]`，不再都叫 SECRET）。

| 分组 | 代码 | 显示名 | 缺省 | 识别 | 现有 / 新增 |
|---|---|---|---|---|---|
| 密钥 | PRIVATE_KEY | 私钥（PEM） | 开 | 规则 | beamai_privacy |
| | API_KEY | 各家 API Key（含 LiteGate 的 `lgk-`） | 开 | 前缀规则 | beamai_privacy；`lgk-` 是 LiteGate 自己的，留在 litegate 里作为 API_KEY 的附加规则 |
| | JWT | JWT 令牌 | 开 | 规则 | beamai_privacy |
| | PASSWORD | 口令（URL 里的、「密码：」后面的） | 开 | 规则 + 提示词 | beamai_privacy |
| | SECRET | `password=` / `*_TOKEN=` / Authorization / Cookie 的值 | 开 | 规则 | beamai_privacy |
| | CRYPTO | 加密钱包（ETH / BTC WIF / xprv / 助记词） | 开 | 规则 + 校验 | **新增**（beamai_privacy 2.5.0） |
| 个人信息 | EMAIL | 邮箱 | 开 | 规则（排除示例域名、noreply） | beamai_privacy |
| | PHONE | 中国手机号 | 开 | 规则 + 上下文排除 | beamai_privacy |
| | ID_NUMBER | 中国身份证号 | 开 | 规则 + 校验位 | beamai_privacy |
| | BANK_CARD | 银行卡号 | 开 | Luhn | beamai_privacy |
| | PASSPORT | 护照号 | 开 | 提示词 + 规则 | beamai_privacy |
| | IBAN | IBAN | 开 | 校验 | beamai_privacy |
| | BIRTHDAY | 生日 | 开 | 提示词 + 日期校验 | beamai_privacy |
| | SSN | 美国社会安全号 | 开 | 规则 + 号段排除 | **新增**（beamai_privacy 2.5.0） |
| | PERSON | 人名 | 开 | 中文人名启发式 + 小模型 | beamai_privacy + lg_slm_ner |
| | ADDRESS | 具体地址 | 开 | 小模型 | lg_slm_ner |
| 网络与设备 | MAC | MAC 地址 | 开 | 规则 | beamai_privacy |
| | SERIAL | 序列号（「序列号 / S/N / Serial」后面的） | 开 | 提示词 + 规则 | **新增**（beamai_privacy 2.5.0） |
| | IP | 公网 IP | 关 | 规则（排除内网段） | beamai_privacy |
| | HOME_USER | 主目录里的用户名（`/home/<名>`、`C:\Users\<名>`） | 关 | 规则 | **新增**（beamai_privacy 2.5.0） |
| | USER_HOST | 用户名和主机名（`user@host`、提示符） | 关 | 规则 | **新增**（beamai_privacy 2.5.0） |
| | BUCKET | 云存储桶（`s3://`、`gs://`、`oss://`、`*.s3.amazonaws.com` …） | 关 | 规则 | **新增**（beamai_privacy 2.5.0） |

- 分组总开关关着时，组内每一类都不遮（类自己的开关保留，重新打开分组时恢复）。
- PERSON / ADDRESS 的模型识别要 `slm_enabled` 开着；关着时这两行在界面上置灰，提示去打开（中文人名启发式照旧可用）。
- 「保留密钥格式」（magpie 的形状模式：发同格式的假 key 而不是占位符）放第三期（§9），替身由 beamai_privacy 的 `beamai_privacy_shape:fake/3` 生成。
- 类型的显示名、说明、样例取 `beamai_privacy_rules:catalog/0`（中英文都有），LiteGate 只补自己的 `lgk-` 与分组总开关。

## 5. 自定义脱敏类型（我们的特色）

用户自己定义一个新类型：有名字、有占位符代码、有识别方式，开关和动作同内置类型。三种识别方式可以组合（任一命中即算）：

| 方式 | 写法 | 例子 |
|---|---|---|
| **正则** | 正则 + 取第几组（缺省整段） + 可选校验（无 / Luhn / 长度范围） | 合同号 `HT-\d{4}-\d{3,6}`；内部令牌 `corp-[A-Za-z0-9]{24}` |
| **提示词** | 提示词列表 + 值的形状；自动认「提示词 + 可选的『：/:/=/是/为/号/编号』+ 值」 | 提示词「工号、员工编号、Employee ID」，值形状「字母数字 4–12 位」⇒ 「工号：A10293」遮 A10293 |
| **词表** | 固定的词，可选不分大小写、整词（汉字算词界） | 项目代号「青鸾、玄武」；客户名单 |

```jsonc
{
  "code": "EMPLOYEE_ID",          // 占位符代码：大写字母 / 数字 / 下划线，≤ 16 字，不能与内置类型重名 ⇒ [[LG_EMPLOYEE_ID_N]]
  "name": "工号",                  // 显示名
  "enabled": true, "action": "mask",
  "regex":  [ { "pattern": "…", "group": 0, "check": "none" } ],
  "cues":   { "words": ["工号", "员工编号", "Employee ID"], "value": "alnum", "min": 4, "max": 12 },  // value: digits | alnum | word | until_punct | regex（再给 pattern）
  "words":  [ { "text": "青鸾", "ignore_case": false, "whole_word": true } ],
  "samples": [ "我的工号：A10293", "Employee ID A10293" ]   // 样例：保存时逐条跑一遍，必须都命中（防写错）
}
```

- **校验**：正则能编译、不能匹配空串；提示词至少一个；`samples` 全部命中、且命中的值长度在范围内；上限 64 个自定义类型、每类正则 ≤ 8 条、词表 ≤ 2000 个词。
- **优先级**：自定义（用户的） > 内置规则 > 中文人名启发式 > 小模型 > 其他（同 beamai_privacy 的口径）；「从不脱敏」名单胜过一切，但放不过 API Key 形状的值。
- **引擎**：正则与词表用 beamai_privacy_words 现成的能力；**提示词型**由 beamai_privacy 2.5.0 提供（`cues` 规则）；
  条数超过缺省的 32 条用 `beamai_privacy_words:compile/2` 的 `max_rules`（LiteGate 取 600）。
- 旧的 `redact_rules` 迁移成正则型自定义类型（代码取 `CUSTOM_1…`，显示名取原 `name`）。

## 6. 记录与统计

### 6.1 按请求（必有，不含原值）

请求日志在 `redacted`（总数）之外加：

```jsonc
"redaction": { "types": { "EMAIL": 3, "API_KEY": 1, "EMPLOYEE_ID": 2 },   // 每类几处
               "sources": { "rule": 4, "custom": 2, "model": 0 },           // 谁认出的
               "warned": { "IP": 1 }, "ner": "ok | timeout | error | off" }
```

用量汇总的小时行里加按类型的计数（与请求数、token 同一套派生行，T31 的机制），总览按天 / 按 Key / 按上游聚合都从这里出，不扫日志。

### 6.2 按值（`record` 开着时）

每个被遮的值记一行（**不存原值**）：类型、开头 1–4 个字符（API Key 留前缀，其余留第 1 个字）、长度、
**值的摘要**（HMAC-SHA256，钥匙由 LiteGate 主密钥派生，只用于「同一个值」的去重计数）、出现次数、首次 / 最近时间、最近一次的 Key / 上游。
保留天数同请求日志（`log_retention_days`），条数有上限（缺省 10 万，满了删最旧的）。`record` 关掉时只有 §6.1 的计数。

## 7. 控制台「脱敏」页

侧栏「观测」下新增「脱敏」，四个标签页：

**总览**（照 1.png，按我们的数据裁剪）
- 左：时间段（今天 / 7 天 / 30 天）内遮掉的总处数（大号数字）、不同的值、涉及的请求数；按天的小柱图。
- 中右：**来源 → 去向**：左列按 API Key（或客户端：Codex、Claude Code……）、右列按上游提供方，各列前几名 + 其余；
  第一版用两列榜单 + 中间的连线示意，不做 1.png 那种逐条流线动画。
- 下方 **按请求** 列表：时间、Key / 客户端 → 上游 / 模型、各类型的计数标签（`邮箱 ×21`、`机密 ×33`，超过 3 种显示 `+N`）、合计；
  过滤：全部 / 密钥 / 个人信息 / 自定义 / 本地模型，按 Key、按提供方；点开进入请求日志详情。
- **按值** 标签：类型、开头…、长度、次数、最近时间、最近的 Key / 上游；可按类型过滤、按开头搜索。

**要遮什么**（照 2.png）
- 范围：关闭 / 按 Key 或路由开启 / 所有请求；脱敏记录 开 / 关。
- 分组卡片：每组一个总开关，组内每一类一行：开关（关闭 / 开启）+ 动作（脱敏 / 只提醒 / 拦截）+ 一句说明与例子。
- 本地小模型识别：开关、等多久、超时或出错时（按规则继续 / 拦下请求）；`slm_enabled` 关着时整块置灰并给出入口。
- 脱敏词：输入框 + 添加，类型可选（缺省「自定义词」）；导入（每行一个 / CSV）、复制、显示 / 隐藏（缺省隐藏成 `张•`）。
- 从不脱敏：同样的列表编辑。

**自定义类型**
- 列表：名称、代码、识别方式摘要、开关、动作、最近 7 天命中数。
- 编辑器：三种识别方式各一块，右侧实时预览——贴一段样例文字，高亮命中并显示脱敏后的样子。

**试一试**
- 贴一段文字（或一段 JSON 请求体），按当前设置（含未保存的修改）显示：高亮的命中、每处的类型与来源、脱敏后的全文、还原回来的全文。
  不存任何东西，不进统计；小模型可选是否参与。

运行参数页移除 `redact_rules`、`redact_pii`、`redact_ner*` 三项，留一行「脱敏设置已移到『脱敏』页」的链接。

## 8. 引擎改动（lg_redact）

- JSON 遍历、签名块豁免、按请求的映射、流式扣留、带类型的占位符：保持。
- 每个字符串的识别：`beamai_privacy_rules:find_all/2`（按配置算出的类型开关）+ 用户词 / 从不脱敏（`beamai_privacy_words`）+ 自定义类型
  + 中文人名启发式 + 小模型实体字面规则 ⇒ 合并去重叠（§5 的优先级）⇒ 按动作：`mask` 换占位符、`warn` 只计数、`block` 拦下。
- 编译好的规则集按配置版本缓存（persistent_term），配置一改即换。
- 统计在请求结束时随请求日志一起写（§6），不阻塞转发。

## 9. 分期

| 期 | 内容 | 依赖 |
|---|---|---|
| P0 | beamai_privacy 2.5.0：类型目录、提示词规则、`compile/2`、六类新内置类型（beamai_extra 侧） | — |
| P1 | 配置模型 + 迁移；类型目录；范围（含「所有请求」）；分组 / 逐类开关与动作（拦截 = 400）；脱敏词、从不脱敏；自定义类型（正则 / 词表 / 提示词）；占位符按类型命名；「要遮什么」「自定义类型」「试一试」三个页面 | P0 |
| P2 | 按请求的类型计数、按值记录（含值摘要）与小时汇总；「总览」页与「按值」 | P1 |
| P3 | 保留密钥格式（形状替身，beamai_privacy_shape）；来源 → 去向的连线图（细化设计见 [D09](D09-redaction-shape-and-flow.md)） | P2；beamai_privacy 带 C5 |

## 10. 已定（仓主 2026-12-01，均按建议）

| # | 问题 | 定 |
|---|---|---|
| a | 范围要不要「所有请求」 | **要**：`scope = off | opt_in | all` |
| b | 提示词规则与新内置类型放哪 | **beamai_privacy**（beamai_extra v2.5.0，Keelson 等也能用）；LiteGate 只留 `lgk-` 这条自己的规则 |
| c | 按值记录是否存值的摘要 | **存**：HMAC-SHA256，钥匙由 LiteGate 主密钥派生，只用于去重计数与按值聚合；不存原值 |
| d | 页面位置 | 侧栏 **「观测」下的「脱敏」**（照 magpie） |
| e | 「拦截」的状态码 | **400**（客户端问题、不该重试），与小模型失败的 503（可重试）区分；错误信息写明哪一类触发 |
