# 开发

[English](en/development.md) | 简体中文

## 依赖

- Erlang/OTP 27 或更新版本（CI 在 27 与 28 上测试，Dialyzer 只在 28 上门禁）、rebar3 3.14+
- CMake、C++23 编译器和 ICU 头文件（`libicu-dev`），用于编译 Bitcask NIF
- git 2.25+：`bitcask` 与 `beamai_privacy` 按 `git_subdir` 依赖，拉取时用稀疏检出
- Node.js 26 或更新版本（当前 LTS），用于构建控制台；`web/package.json` 的 `engines.node` 为 `>=26`

## 构建和运行

```sh
rebar3 compile
cd web
npm install
npm run build
cd ..
rebar3 shell
```

控制台构建产物输出到 `apps/lg_web/priv/static`。打开 `http://localhost:4000/console`。

前端开发模式：

```sh
cd web
npm run dev
```

Vite 默认把 `/api` 和 `/v1` 代理到 `http://localhost:4000`，可以用 `LITEGATE_URL` 覆盖。

## 测试和检查

```sh
rebar3 eunit
rebar3 xref
rebar3 dialyzer
cd web
npm test
npm run lint
npm run build
```

发布脚本会生成包含 ERTS 的自包含发布包：

```sh
scripts/release.sh
```

## 项目结构

| 路径 | 用途 |
|---|---|
| `apps/` | Erlang 应用，每个目录对应一个子系统 |
| `config/` | `sys.config` 与 `vm.args`（release 与 `rebar3 shell` 共用） |
| `web/` | React 控制台 |
| `docs/` | 用户、运维、架构和开发文档（英文版在 `docs/en/`） |
| `deploy/` | systemd 单元、环境变量模板、Docker 升级脚本 `upgrade.sh` |
| `decision/` | 可选的本地判断服务：`laya/`（Laya）、`slm/`（llama-server 小模型）、`vllm/`（vLLM 部署示例） |
| `scripts/` | 发布（`release.sh`）和兼容性测试工具（`compat/`） |
| `examples/` | 中间件示例（插件与远程节点） |
| `designs/`、`tasks/` | 设计文档与任务拆分，进度见 `TASK.md` |

## 文档约定

行为变化必须同步更新文档。文档写当前行为和原因，不保留实现历史或任务状态。
只有面向不同读者或独立主题时才新增页面，并在 `README.md` 中链接。
文档与更新日志中英文同步维护：改 `docs/*.md`、`README.md`、`CHANGELOG.md` 时同时改 `docs/en/` 下的同名文件、`README.en.md`、`CHANGELOG.en.md`。

控制台界面文案用中文原文作键：`t('原文')` / `tk('原文')`，英文译文放 `web/src/i18n/en/*.ts`；`npm test` 会检查漏包的中文与缺失的译文（见 `web/src/i18n/index.ts` 开头的说明）。
