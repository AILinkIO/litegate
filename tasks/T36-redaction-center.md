# T36 — 脱敏中心：分类开关、自定义类型与总览

设计：[D08](../designs/D08-redaction-center.md)

## P0（beamai_extra 侧，见其 `tasks/privacy_catalog_cues.md`）

- [ ] beamai_privacy 2.5.0：类型目录、提示词规则、`compile/2`、六类新内置类型 ⇒ 发布后 LiteGate 依赖升到 v2.5.0

## P1 设置与自定义类型

- [x] 配置模型（mnesia，随配置备份 / 导入导出）：scope（off / opt_in / all）、record、groups、types（开关 + 动作）、model、words、never、custom_types
- [x] 迁移：从 redact_rules / redact_pii / redact_ner* 生成；运行参数页移除这几项并留链接
- [x] 接口：GET / PUT /api/redact/config（校验）、GET /api/redact/types、POST /api/redact/preview
- [x] lg_redact：识别改用 beamai_privacy（规则 + 词 + 从不脱敏 + 自定义类型 + 人名启发式 + 小模型实体），`lgk-` 附加规则；
      占位符按类型命名；动作 mask / warn / block（400）；规则集按配置版本缓存
- [x] scope = all：不看 Key / 路由选项，所有对话请求都脱敏
- [x] 自定义类型：正则 / 提示词 / 词表、代码与显示名校验、样例必须命中、上限
- [x] 控制台「数据 › 脱敏」：「要遮什么」「自定义类型」「试一试」三个标签页（中英文）
- [x] 测试：迁移、配置校验、各动作、scope、自定义类型三种方式、试一试不落盘；文档与 CHANGELOG

P1 补充：自定义类型的正则支持 Luhn / 长度校验（带校验的规则以内部类型 <代码>~<序号> 编入 beamai_privacy_words，命中后在 lg_redact_cfg:find_user/2 校验并改回代码）；流式还原扣留窗口按类型名至多 32 字放宽。

## P2 记录与总览

- [x] 请求日志 `redaction`：按类型计数、来源计数、只提醒的类型、小模型状态
- [x] 小时汇总行加按类型计数（T31 派生行）
- [x] 按值记录：类型、开头、长度、值摘要（HMAC，主密钥派生）、次数、首次 / 最近时间与 Key / 上游；保留天数与条数上限；record 关掉时不写
- [x] 接口：总览（时间段统计、按天、来源 / 去向榜单）、按请求列表（过滤）、按值列表
- [x] 控制台「总览」「按值」；请求日志详情显示按类型计数
- [x] 测试与文档

P2 补充：按值记录存在新 cask `redact`（<<$v, 摘要>> 与最近出现键，同会话的写法），「次数」= 出现在几次请求里；拦截（400）的请求不进日志，只计指标 litegate_redact_blocked_total{type}。

## P3 保留格式与连线图

设计：[D09](../designs/D09-redaction-shape-and-flow.md)（§7 五项已定，均按建议，2026-12-01）

**设置**
- [x] `types[K].format` / `custom_types[].format`：`placeholder`（缺省）| `shape`；只在 action = mask 时生效；旧设置按 placeholder 读
- [x] 类型目录加 `shape: boolean`：密钥组全部、BANK_CARD、ID_NUMBER、IBAN、自定义类型可选；其余在校验里拒绝（400）

**替身**
- [x] 钥匙：`lg_crypto:mac(<<"litegate/redact-shape/v1">>, KeyId)`，按 API Key 派生、跨请求稳定；试一试用固定的 `preview`
- [x] lg_redact：mask 且 format = shape 的命中改用 `beamai_privacy_shape:fake/3`；同一请求同一个值同一个替身
- [x] 冲突退回占位符：替身已在原请求体里出现、与本请求其他值的原值 / 替身相同、含 `[[LG_`
- [x] 日志 `redaction` 加 `shaped`（按类型）与 `fallback`

**还原**
- [x] 映射扩成「占位符或替身 → 原值」；整包还原改为多模式一次匹配，有替身时不再以 `[[LG_` 作快速判断
- [x] JSON 文本参数（arguments / partial_json）另备「转义后的替身 → 转义后的原值」
- [x] 流式扣留：末尾是任一替身的真前缀就扣下（首字节集合 + 末尾窗口比对），上限 = 最长替身
- [x] 思考块不还原、Responses 会话存原值（与占位符相同）

**连线图**
- [x] `lg_store_redact:summary/1` 加 `flows`（Key × 上游凭证 / 上游模型，两侧前 8 + 其他），`GET /api/redact/summary?flow_to=credential|model`
- [x] 注册 ECharts `SankeyChart`；总览用桑基图取代「两列榜单 + 箭头」，窄屏仍是两列榜单
- [x] 点连线 / 节点联动下方「按请求」列表的 Key / 上游筛选

**界面**
- [x] 「要遮什么」：可选类型在动作为「脱敏」时显示「保留格式」开关，首次打开说明取舍；自定义类型编辑器同
- [x] 试一试：段带 `format`，替身在「发往上游的样子」里用虚线下划线标出

**测试与文档**
- [x] 替身确定性 / 按 Key 隔离 / 保格式 / 不可选类型被拒 / 冲突退回
- [x] 还原：整包、JSON 转义、流式按 UTF-8 代码点边界切分（含多字节、长 PEM 替身）；跨轮两次脱敏逐字节相同
- [x] flows 的前 8 + 其他与 flow_to=model
- [x] Playwright 截图审查（中英文）
- [x] OpenAPI（中英）、docs/configuration（中英）、CHANGELOG
