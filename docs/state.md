# dsh-plugin-soulbridge — 状态与工具清单

> 本文件由项目维护；工具清单一节由生成器维护。

<!-- BEGIN: tools (generated) sha256=308a659e3f484303c7a4ab6024805737b4a367761e79675983cd9d5bf9ad643d -->
## 工具清单（自动生成）

> 由 `tool/generate-tool-index.mjs` 生成，**别手改**。新增 / 修改 / 移动工具后，在工作区根 `E:\git-workspace\repos` 跑：
> `node tool/generate-tool-index.mjs --write`，再跑 `--check` 对账。
> 契约：工具脚本头部必须有 `@tool name` / `@tool desc` / `@tool when`（可选 `@tool cmd` / `@tool kind`），见 `tool/CONTRACT.md`。
> 临时脚本放工作区根 `_tmp_tool/`（以 `_` 开头的目录不进清单），用完即删。

### 本项目工具（5）

| 类别 | 工具 | 描述 | 何时用 | 命令 |
|---|---|---|---|---|
| 门禁 | `scripts/check-diff-artifacts.mjs` | 拦截暂存区里被字符串替换弄坏的改动（转义丢失、行首缺字） | 提交前；或怀疑某次替换把代码改坏了时 | `node scripts/check-diff-artifacts.mjs` |
| 探针 | `scripts/billing.mjs` | 读平台用量导出，重算每日花费并指出与单价表对不上的行 | 想知道每天花了多少钱，或怀疑账单与用量对不上时 | `node scripts/billing.mjs [--days 7] [--json]` |
| 探针 | `scripts/trace-stats.mjs` | 汇总 trace.jsonl：一次回复由哪些块组成、多大、调了哪些工具 | 排查回复结构、体积或工具调用异常时 | `node scripts/trace-stats.mjs [--last 20]` |
| 部署 | `scripts/install-hooks.mjs` | 给当前克隆设置 core.hooksPath，让产物检查成为提交门禁 | 新克隆仓库后，或提交前确认钩子真的装上了 | `node scripts/install-hooks.mjs [--check]` |
| 数据 | `scripts/requeue-history.mjs` | 从历史对话补提事实，走唯一写入器、最老优先、可断点续跑 | 早期对话没产出事实、需要回填时 | `node scripts/requeue-history.mjs 40` |

### 共享工具（工作区根 `tool/`，23）

> 共享工具在工作区根运行；相对本项目路径是 `../tool/`。

| 类别 | 工具 | 描述 | 何时用 | 命令 |
|---|---|---|---|---|
| 门禁 | `../tool/check-encodings.ps1` | Fail when a tracked text file starts with a UTF-8 BOM | Before commit, or after a Windows tool wrote files | `powershell -File tool\check-encodings.ps1 -Root <repo>` |
| 门禁 | `../tool/release-precheck.mjs` | 发版前检查依赖版本在 registry 可解析、lock 与 package.json 一致、本包版本未发布 | 打 vX.Y.Z tag 之前（任一红都不许 tag） | `node tool/release-precheck.mjs --dir soulbridge` |
| 门禁 | `../tool/loop.mjs` | 四段循环（shape/build/review/ship）的段位判定、出口校验与 grill 评审包 | 开工前定段；任何"做完了/可以交了"的自述之前；设计需要独立评审时 | `node tool/loop.mjs status` |
| 验收 | `../tool/check-web-token.ps1` | Check restart-web's token helpers on a live host and log | When restart-web starts or stops publishing a token URL | `powershell -File tool/check-web-token.ps1` |
| 探针 | `../tool/capture-window.ps1` | Capture a process main window to PNG | UI evidence capture on Windows | `powershell -File tool\capture-window.ps1 -OutFile x.png -ProcessName koi_ui` |
| 探针 | `../tool/opencode-service-watch.ps1` | Record how the OpenCode background server exits, with exit code and precise time | When the OpenCode service must not disappear silently again | `powershell -File tool/opencode-service-watch.ps1` |
| 部署 | `../tool/cutover-web-host.ps1` | One-shot cutover: orphan web host -> supervised host | When the web host still runs from a deleted or moved install | `powershell -File tool/cutover-web-host.ps1 -Port 3080` |
| 部署 | `../tool/repoint-workspace.ps1` | Move one DSH Workspace record to its real folder | When a session opens the wrong folder for an existing project | `powershell -File tool/repoint-workspace.ps1 -OldPath <path>` |
| 部署 | `../tool/rollback.ps1` | Undo a plugin install: junction, bundle entry, backup | When a plugin install broke the app and must be undone | `powershell -File tool/rollback.ps1` |
| 部署 | `../tool/upgrade-web.ps1` | Upgrade the DSH install that serves dsh web | When a new DSH build must be installed on the serving machine | `powershell -File tool/upgrade-web.ps1 -Installer <exe>` |
| 开发 | `../tool/profile-manifest.ps1` | BOM-safe add/remove of a bundle in a DSH profile manifest | When a profile package.json must change and stay parseable | `powershell -File tool/profile-manifest.ps1 check` |
| 开发 | `../tool/stage-hunks.py` | 只暂存一个文件里指定的几个 hunk | 想把一个文件的改动拆进多个提交 | `python tool/stage-hunks.py <path> 1 3` |
| 开发 | `../tool/generate-tool-index.mjs` | 扫描带 @tool 契约的工具脚本，生成清单并渲染进各项目 docs/state.md | 新增/修改/移动任何工具脚本后；提交前对账 | `node tool/generate-tool-index.mjs --write` |
| 运维 | `../tool/clean-tmp.mjs` | 列出并清理 _tmp_tool/ 里超过 N 小时的临时脚本 | 收尾/提交前；临时脚本用完 | `node tool/clean-tmp.mjs [--apply] [--older-than-hours 24]` |
| 运维 | `../tool/restart-dsh.ps1` | Restart the desktop app with crash detection and retries | When the desktop app must come back up unattended | `powershell -File tool/restart-dsh.ps1 -DelaySeconds 180` |
| 运维 | `../tool/restart-web.ps1` | Restart the web host and publish a verified token URL | After changing host code, when the browser link must keep working | `powershell -File tool/restart-web.ps1 -Port 3080` |
| 运维 | `../tool/start-web-fixed-port.ps1` | Switch the client to the CLI web profile on a fixed port | When the random-port desktop host keeps growing its cookie store | `powershell -File tool/start-web-fixed-port.ps1 -Port 3080` |
| 运维 | `../tool/stop-desktop.ps1` | Stop the desktop client so only one host writes state | After switching to the web profile, to avoid two writers | `powershell -File tool/stop-desktop.ps1` |
| 运维 | `../tool/web-host.cmd` | Launch the bundled dsh web host on the fixed port | Started by the supervisor; never run by hand | `tool/web-host.cmd` |
| 运维 | `../tool/web-host-heartbeat.ps1` | Start the host task again when nothing listens on the port | As the 5-minute scheduled task of last resort | `powershell -File tool/web-host-heartbeat.ps1` |
| 运维 | `../tool/web-host-supervisor.ps1` | Keep exactly one dsh web alive and republish its token URL | The DshWebHost task action, so the host survives a crash | `powershell -File tool/web-host-supervisor.ps1 -Port 3080` |
| 运维 | `../tool/opencode-service-heartbeat.ps1` | Restart the OpenCode background service when its port stops answering | As the 5-minute scheduled task that keeps remote OpenCode access alive | `powershell -File tool/opencode-service-heartbeat.ps1` |
| 历史 | `../tool/test-watchdog.ps1` | Kill the host once, time how fast the supervisor recovers | After changing the supervisor, to prove recovery really works | `powershell -File tool/test-watchdog.ps1` |
<!-- END: tools -->
