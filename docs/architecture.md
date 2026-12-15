# 架构

[English](en/architecture.md) | 简体中文

## 总览

LiteGate 是基于 Erlang/OTP 的 LLM API 网关。它对外提供 OpenAI 与 Anthropic 兼容接口，
把请求映射到可配置的路由和上游凭证，并记录用量、费用、日志和路由决策。

控制台挂在 `/console`。网关接口在 `/v1`（`chat/completions`、`messages`、`messages/count_tokens`、`responses`、
`embeddings`、`images/generations`、`audio/speech`、`systemone`、`models`，以及 Realtime 的 `/v1/live`），管理接口在 `/api`
（接口文档 `GET /api/openapi.json`，控制台「接口文档」页渲染），健康检查和指标分别是 `/health` 与 `/metrics`。

## 技术选型

| 领域 | 选型 |
|---|---|
| 运行时 | Erlang/OTP 27 或更新版本 |
| 元数据 | Mnesia 磁盘表 |
| 请求数据 | Bitcask（C++23 NIF，内嵌 libbitcask） |
| HTTP 服务 | Cowboy |
| 上游 HTTP | Gun |
| 脱敏内核 | beamai_privacy（beamai_extra） |
| 控制台 | React、TypeScript、Tailwind CSS、shadcn/ui、ECharts、Vite（构建需 Node.js 26+） |

## 应用划分

| 应用 | 职责 |
|---|---|
| `lg_core` | 配置分层、Mnesia 建表和迁移、加密、指标、通用工具 |
| `lg_catalog` | 模型目录同步、用户覆盖、协议推断、定价查询 |
| `lg_provider` | 连接池、SSE 解析、OpenAI / Anthropic / Responses 适配与协议转换、复读检测与推理失控保护、脱敏、上游报错解释、本地小模型客户端 |
| `lg_router` | 鉴权、路由解析、规则与意图判断、尝试排序、回退、冷却、出站自适应限流、额度与预算、告警、中间件、配置导入导出与备份 |
| `lg_store` | 请求日志、对话、检索、会话汇总、小时用量、响应缓存、脱敏记录和数据保留 |
| `lg_web` | 网关路由、管理 API、账号认证、控制台资源 |

## 请求链路

```text
Cowboy
  -> API Key 鉴权
  -> 路由解析与规则判定
  -> 生成上游尝试顺序
  -> 协议适配和必要转换
  -> Gun 请求上游
  -> 流式或非流式响应
  -> 记录用量、日志和链路
```

路由解析同时受 API Key 的路由白名单和路由的访问控制约束。候选目标先按优先级分组，
再按组内策略排序。可重试失败会尝试下一个候选；客户端已经收到响应内容后不再回退。

## 数据模型

Mnesia 存放配置和元数据。用户覆盖读取时合并到同步来的模型目录之上。上游凭证保存加密后的
Key。路由引用凭证和上游模型名，不复制模型目录数据。

Bitcask 存放高流量运行数据：

数据在 `<data_dir>/store/` 下，每个 cask 一个目录：

| 目录 | 内容 |
|---|---|
| `logs` | 请求摘要和路由详情 |
| `msgs` | 请求和回复消息（`record_messages` 开启时；开了脱敏时为脱敏后的内容） |
| `idx` | 按 API Key、路由、用户的查询索引与错误索引 |
| `usage` | 小时级用量和费用汇总 |
| `search` | 请求日志的全文检索 |
| `cache` | 响应缓存（路由选项 `cache_ttl_s`） |
| `responses` | Responses API 的响应记录（供 `previous_response_id` 续接） |
| `alerts` | 告警历史 |
| `sessions` | 会话聚合状态 |
| `redact` | 脱敏「按值」记录（只存 HMAC 摘要） |

写入由单一 writer 批量执行，检索索引由独立进程写入。读取前会先 flush 相关 cask，因此查询结果包含刚完成的请求。

## 控制台

控制台是 React 单页应用，构建产物由 `lg_web` 托管，支持中文和英文。侧栏分四组：

- **概览**：仪表盘、路由视图（实时路由决策）、Playground（测试对话、图片、语音与协议转换）；
- **网关配置**：模型目录、上游凭证、路由表、上游健康、中间件、告警、API Key、接入指南；
- **数据**：请求日志、会话、用量、脱敏；
- **系统**：用户（开启登录时）、运行参数、接口文档。

账号区分管理员和普通用户。普通用户只能管理自己的 API Key，也只能查看自己的请求和用量。
