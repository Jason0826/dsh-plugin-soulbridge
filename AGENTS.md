# AGENTS.md — dsh-plugin-soulbridge

> 本文件是本仓库的 steering file：任何 agent 进这个仓库，先读它。
> 产品说明见 [README.md](README.md)；现状与工具清单见 [docs/state.md](docs/state.md)。

## 工具契约（工作区共享，2026-12-01 起）

- 新增或修改工具脚本，头部必须写 `@tool name` / `@tool desc` / `@tool when`（可选 `cmd` / `kind`），格式见 `../tool/CONTRACT.md`。
- 写完跑 `node ../tool/generate-tool-index.mjs --write`，刷新 `docs/state.md` 的工具清单；提交前跑 `--check`。
- 工具清单是生成块（`<!-- BEGIN: tools (generated) -->`），**别手改**。
- 一次性 / 试验脚本放工作区根 `_tmp_tool/`，用完删；不要留在 `scripts/`。
- 跨项目通用的工具放工作区根 `tool/`，不要每个项目抄一份。
