# dsh-plugin-soulbridge

把 [soulbridge](https://github.com/Jason0826/soulbridge) 接到 DSH 上的宿主适配器。

soulbridge 的核心不知道 DSH 的存在；这个包只做**接线**：在正确的时机调用四个动词，
把结果放进系统提示，并在失败时安静降级（[ADR 0024](https://github.com/Jason0826/soulbridge/blob/main/docs/adr/0024-adapters.md)）。

## 它做什么

| 时机 | 调用 | 现状 |
|---|---|---|
| 提示组装 | `context({ track: false })` → 注入 `<soul>` / `<style>` / `<affect>` / `<memories>` | 🚧 目前是占位标记 |
| 每条**用户**消息 | `observe(turn)` → 写记忆 + 情绪采样 | ✅ 已实现 |
| 会话结束 | `reflect(turns)` | ❌ 未接：`observe` 已逐轮蒸馏，`session/disposed` 在桌面端不触发 |
| 模型主动查询 | `recall` / `remember` 工具 | 🚧 未接 |

**不会做**：改变事实判断、编造记忆、把个人记忆写进项目文件。

日志：`~/.soulbridge/plugin.log`（`SOULBRIDGE_HOME` 可覆盖）。数据落在 `~/.soulbridge/soul.db`，
与 CLI 和任何其他工具共享同一个库。

## 安装（正式发版前，走 git 标签）

```powershell
cd $env:USERPROFILE\.dsh\profiles\desktop
dsh plugin --profile desktop add "github:Jason0826/dsh-plugin-soulbridge#v0.0.4"
```

然后确认它出现在 `package.json` 的 `dsh.profile.bundles` 里，重启 DSH。

> `dsh plugin add` 会调用 pnpm；如果提示 store / virtual-store 不一致，见文末「已知问题」。

## 依赖

| 包 | 版本 | 说明 |
|---|---|---|
| `soulbridge` | `^0.0.6` | 从 npm 安装，是第一个暴露库入口（`main`/`exports`）的版本 |

## 判读日志

| 日志 | 含义 |
|---|---|
| `apply() called (v0.0.2)` | 插件被加载（标签是历史遗留，不代表版本号） |
| `section registered` + `section.text() evaluated` | 注入通路成立 |
| `user/message source=user chars=N` | 收到用户消息 |
| `soul ready: db=… soul=… user=…` | core 与数据库就绪 |
| `observe ok: chars=… written=… affect=… confidence=…` | **整条链路成功** |
| `turn cost: session=… turn=… requests=N (steps=… failed=… plugin=…)` | 这一轮的请求数到了 30（见下节） |
| `skipping profile bundle …` (stderr) | bundle 被启动器跳过，原因就在后面 |

## 卸载

```powershell
cd $env:USERPROFILE\.dsh\profiles\desktop
node "…/pnpm.mjs" remove dsh-plugin-soulbridge
# 或 dsh plugin --profile desktop remove dsh-plugin-soulbridge
```

再从 `dsh.profile.bundles` 里删掉 `dsh-plugin-soulbridge`，重启。

## 已知问题

### `dsh plugin add` 报 store / virtual-store 不一致

`~/.dsh` 若是指向另一块盘的目录联接，而 profile 的 `node_modules` 是在联接建立**之前**创建的，
pnpm 会同时报 `ERR_PNPM_UNEXPECTED_STORE` 和 `ERR_PNPM_UNEXPECTED_VIRTUAL_STORE`。

修复：在**真实路径**下重装一次依赖，让 `.modules.yaml` 记录的路径与 pnpm 的解析一致。

### profile 的 `package.json` 带 BOM 会让应用起不来

DSH 启动器对 `package.json` 直接 `JSON.parse`，不剥 BOM。用 Windows PowerShell 的
`Set-Content -Encoding utf8` 改它会写入 BOM，导致启动崩溃或 bundle 被静默跳过。
本仓库用工作区共享的 `../tool/profile-manifest.ps1` 改写清单，用 `../tool/check-encodings.ps1` 检查编码（在本仓库目录下跑：`powershell -File ..\tool\check-encodings.ps1`）。

## 配置（可选）

`~/.soulbridge/plugin-config.json`：

```json
{
  "distill": "llm",
  "provider": "deepseek-account",
  "model": "deepseek-flash",
  "maxLlmChars": 2000
}
```

| 字段 | 作用 |
|---|---|
| `distill` | `rules`（默认）只在本地做规则抽取；`llm` 在**规则没抽到**时再问宿主模型 |
| `provider` / `model` | 宿主模型路由；只在 `distill: llm` 时使用 |
| `maxLlmChars` | 超过此长度的消息不送模型（跳过并记录，不做截断） |

为什么是"规则优先、模型补漏"：实测规则精确率 1.00，但 26 条真实消息里漏了 19 条；
让模型覆盖规则没有收益，只在漏掉时补才有。宿主模型**只能在真实轮次内调用**，
启动时调用会被账号 provider 拒绝（见 `docs/experiment-2026-10-29-host-llm.md`）。

## 每轮花了多少（0026）

平台导出只有"每天一行"，单轮花大钱看不出来。所以插件自己记：

| 落点 | 什么时候 | 内容 |
|---|---|---|
| `trace.jsonl` 的 `{"event":"turn-cost"}` | 每轮结束 | 请求数（= 步骤 + 失败尝试 + 插件自己的调用）、四类 token、`mainMax`（宿主单请求最大前缀 = 真实上下文）、耗时、结束原因 |
| `plugin.log` 的 `turn cost:` | 一轮 ≥ 30 次请求 | 同一份数字压成一行 |

计数来源是宿主的事件流：`step/start`（一次调用）、`assistant/attempt`（重试且没出消息）、
`assistant/message.usage`（token）。每次 `assistant/message` 的 usage 是**那一次调用自己的
完整前缀**，所以记录里有 `mainMax`（本轮宿主请求的最大值）——主动建议的闸门读它，不读跨轮
弧平均（平均滞后实况，2026-11-07 实测弧 141k 真值 245k 连哑五轮）；插件自己的模型调用不进
mainMax（不骑会话上下文），但照常计入请求数与 token 总量。子代理跑在自己的会话里，因此各自
一条记录——事件流里没有父子关系，猜一个比写两条更坏。

插件**不算钱**（价目有峰谷两档且会变）。账单是另一件事，也只属于宿主侧的运维：

```powershell
node scripts/billing.mjs --days 4   # 读平台导出，按天给金额/请求/三类 token 并复核单价
```

判读与限制见 [docs/cost-visibility.md](docs/cost-visibility.md)。这两样都**不属于 soulbridge**：
记忆层存"发生了什么"，不记"值多少钱"。

## 升级提示：新增工具需要新开会话

`ctx.inject(['tools'])` 注册的工具在**会话创建时**进入该会话的工具集。插件升级后
新增了工具，已经存在的会话仍然看不到它——需要新开一个会话（`/s new` 或界面新建）。
已经在会话里的注入、观察不受影响。