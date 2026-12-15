# Development

English | [简体中文](../development.md)

## Requirements

- Erlang/OTP 27 or later (CI tests 27 and 28; Dialyzer gates only on 28), rebar3 3.14+
- CMake, a C++23 compiler and ICU headers (`libicu-dev`), for building the Bitcask NIF
- git 2.25+: `bitcask` and `beamai_privacy` are `git_subdir` dependencies fetched by sparse checkout
- Node.js 26 or later (current LTS), for building the console; `engines.node` in `web/package.json` is `>=26`

## Build and run

```sh
rebar3 compile
cd web
npm install
npm run build
cd ..
rebar3 shell
```

The console build output goes to `apps/lg_web/priv/static`. Open `http://localhost:4000/console`.

Frontend development mode:

```sh
cd web
npm run dev
```

By default Vite proxies `/api` and `/v1` to `http://localhost:4000`; override this with `LITEGATE_URL`.

## Tests and checks

```sh
rebar3 eunit
rebar3 xref
rebar3 dialyzer
cd web
npm test
npm run lint
npm run build
```

The release script produces a self-contained release package that includes ERTS:

```sh
scripts/release.sh
```

## Project layout

| Path | Purpose |
|---|---|
| `apps/` | Erlang applications, one directory per subsystem |
| `config/` | `sys.config` and `vm.args` (shared by the release and `rebar3 shell`) |
| `web/` | React console |
| `docs/` | User, operations, architecture and development docs (English in `docs/en/`) |
| `deploy/` | systemd unit, environment variable template, Docker upgrade script `upgrade.sh` |
| `decision/` | Optional local classification services: `laya/` (Laya), `slm/` (llama-server small model), `vllm/` (vLLM deployment example) |
| `scripts/` | Release (`release.sh`) and compatibility test tooling (`compat/`) |
| `examples/` | Middleware examples (plugin and remote node) |
| `designs/`, `tasks/` | Design documents and task breakdowns; progress in `TASK.md` |

## Documentation conventions

Behavior changes must be reflected in the docs. Docs describe current behavior and its rationale, not implementation history or task status.
Add a new page only for a different audience or a standalone topic, and link it from `README.md`.
Docs and the changelog are maintained in both languages: when editing `docs/*.md`, `README.md` or `CHANGELOG.md`, update the matching file under `docs/en/`, `README.en.md` and `CHANGELOG.en.md` as well.

Console UI strings use the Chinese source text as the key: `t('原文')` / `tk('原文')`, with English translations in `web/src/i18n/en/*.ts`; `npm test` checks for unwrapped Chinese and missing translations (see the notes at the top of `web/src/i18n/index.ts`).
