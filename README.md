# LiteGate

[English](README.en.md) | 简体中文

LiteGate 是基于 Erlang/OTP 的 LLM API 统一网关，兼容 OpenAI 与 Anthropic 接口格式。
它提供多凭证路由、失败回退、额度控制、规则与意图路由、会话粘性、出站自适应限流、敏感信息脱敏、上游报错解释、
流式复读与推理失控保护、用量计费和管理控制台。

**仪表盘**：请求与 Token 趋势、上游额度与预算、429 节流状态

![仪表盘](docs/screenshots/dashboard.png)

**上游健康**：凭证冷却、节流与出站速率（RPM）

![上游健康](docs/screenshots/health.png)

**路由表**：目标优先级、回退链路与规则数量

![路由表](docs/screenshots/routes.png)

**接入配置**：Claude Code、Codex、opencode 的客户端配置

![接入配置](docs/screenshots/integrations.png)

## 文档

| 文档 | 内容 |
|---|---|
| [架构](docs/architecture.md) | 组件划分、请求链路、数据模型和控制台 |
| [配置](docs/configuration.md) | 配置分层、运行参数、本地模型、脱敏、安全和备份 |
| [路由](docs/routing.md) | 路由匹配、回退、策略、规则、冷却、路由与凭证选项 |
| [接入](docs/integrations.md) | OpenAI、Anthropic、Claude Code、Codex、opencode 和 SDK 测试 |
| [可观测性](docs/observability.md) | 日志、用量、指标、链路、告警和健康 |
| [部署](docs/deploy.md) | systemd 与 Docker 部署、运维、备份、升级和多实例 |
| [开发](docs/development.md) | 本地构建、测试、检查和项目结构 |
| [更新日志](CHANGELOG.md) | 版本变更与破坏性变更 |

## 依赖

- Erlang/OTP 27 或更新版本、rebar3
- CMake、支持 C++23 的编译器、`libicu-dev`、git
- Node.js 26 或更新版本（构建控制台）

## 快速开始

```sh
rebar3 compile
cd web
npm install
npm run build
cd ..
rebar3 shell
```

打开 `http://localhost:4000/console`，按引导完成初始化：

1. 同步模型目录
2. 添加上游凭证
3. 创建路由
4. 创建 API Key

控制台支持中文和英文，可在顶栏的语言按钮切换，缺省跟随浏览器语言。

发送 OpenAI 格式请求：

```sh
curl http://localhost:4000/v1/chat/completions \
  -H "Authorization: Bearer lgk-..." \
  -H "Content-Type: application/json" \
  -d '{"model": "<路由名>", "messages": [{"role": "user", "content": "hi"}]}'
```

Anthropic 客户端把基础地址指向 `http://localhost:4000`，并用 `x-api-key` 传入同一个网关 Key。

## Docker

镜像构建分三阶段（控制台前端 → Erlang release → 精简运行时），状态保存在容器内 `/data`，
运行参数用 `LITEGATE_*` 环境变量传入。

```sh
docker build -t litegate .
docker run -d --name litegate -p 4000:4000 -v litegate-data:/data \
  -e LITEGATE_CONSOLE_AUTH=true -e LITEGATE_ADMIN_PASSWORD='<至少 8 个字符>' litegate
```

用 compose 部署（推荐，配置从 `deploy/litegate.env` 读取，模板见 `deploy/litegate.env.example`；宿主机数据目录缺省 `./data/litegate`，用 `LITEGATE_HOST_DATA_DIR` 改，可写进仓库根的 `.env`）：

```sh
docker compose build --build-arg GIT_SHA=$(git rev-parse --short HEAD)
docker compose up -d
docker compose logs -f
```

升级用 `deploy/upgrade.sh`：优雅停旧容器、起新镜像并等健康检查，失败自动回滚，见[部署 · Docker 部署与升级](docs/deploy.md#docker-部署与升级)。

可选的本地小模型（意图判断与脱敏识别人名 / 地址，见[配置 · 本地模型](docs/configuration.md#本地模型laya-与小模型)）：

```sh
decision/slm/download-model.sh ./data/slm
docker compose --profile slm up -d      # 然后打开运行参数 slm_enabled（地址缺省即 http://slm:4002）
```

容器内监听 `0.0.0.0`，因此必须开启控制台登录：`LITEGATE_CONSOLE_AUTH=true`，
首次启动用 `LITEGATE_ADMIN_PASSWORD` 创建 admin。非回环绑定且未开启登录时网关拒绝启动，
除非显式设置 `LITEGATE_ALLOW_INSECURE_BIND=true` 接受风险（仅限受信任的隔离网络）。
