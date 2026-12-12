# 项目接入与安装

适用于明确要求的项目接入、配置修复、首次安装、升级或补齐缺失工具。日常开发遵守项目根 `AGENTS.md` 的 `## CodeGraph 与 RTK` 段落。

## 先决条件与边界

- 先读取目标项目根 `AGENTS.md`，并确认项目允许写入要接入客户端的配置目录（Codex 为 `.codex/`，ZCode 为 `.zcode/`）、`.gitignore` 和 `AGENTS.md`。
- 只有本 skill 的 `scripts/agent-toolchain.ps1` 或 `scripts/agent-toolchain.sh` 可以执行接入与安装；不得运行供应商 installer、`codegraph install`、`rtk init`、项目内同名脚本或 npm 上同名 `rtk` 包。
- 升级使用 `upgrade --dry-run` 后再使用 `upgrade --apply`。它只会将当前受管安装推进到驱动内置 manifest 的当前受支持版本，不查询 GitHub/npm 的最新版本，也不接受目标版本参数。CodeGraph 发生版本变化时，`--apply` 会全量重建 `.codegraph/`，随后运行完整 `doctor`；RTK 单独升级不重建索引。
- 首次安装或修复缺失安装使用 `bootstrap --dry-run`，确认预期写入、下载和平台支持，再运行 `--apply`。冲突、摘要校验失败、网络失败或权限不足时保留原始错误并停止；不得覆盖已有配置或猜测替代来源。
- CodeGraph 和 RTK 的固定版本、官方来源、平台资产与 SHA-256 都以驱动内置 manifest 为唯一来源。升级只能修改并审查 skill 与两个驱动，不能在目标项目中临时替换版本。
- 网络代理异常时，可用 `AGENT_TOOLCHAIN_PROXY=direct` 强制直连；显式代理用 `AGENT_TOOLCHAIN_PROXY=<scheme://host:port>`。该设置只影响本次下载，不写入项目配置。

## 接入顺序

1. 先核对下文的客户端和写入范围，再运行 `configure --project <目标项目>`。若只修复项目配置，核对结果后无需安装工具。
2. 运行 `bootstrap --project <目标项目> --dry-run`，核对受管工具、下载和写入。
3. 确认后运行 `bootstrap --project <目标项目> --apply`。CodeGraph 使用固定 npm 包并禁用安装脚本。RTK 使用固定官方 release 归档，校验摘要与二进制架构。
4. 运行 `init-codegraph --project <目标项目>`，新建索引或增量同步已有索引。
5. 运行完整 `doctor --project <目标项目>`，再执行一次与当前任务相关的 CodeGraph 查询或 `codegraph status`。

### configure 的客户端与写入范围

显式传入 `--client codex|zcode|both` 可指定客户端。省略时按现有 `.codex/`、`.zcode/` 目录接入，两者都有则都接入。都没有时，交互终端会询问用户。非交互调用须按当前会话宿主指定 `--client`，不确定时先询问用户。

驱动先检查配置和标题，再写入项目，保留其他 MCP 服务。检测到 CodeGraph 配置冲突、旧标题 `## AI 工具` 或受管标题重复、格式冲突时，报错退出，项目文件保持原样。

| 目标 | 无冲突时的处理 |
| --- | --- |
| Codex | 在 `.codex/config.toml` 中新增缺失的 CodeGraph 主表 `[mcp_servers.codegraph]` 及环境变量表。已有主表缺环境变量表时按冲突处理 |
| ZCode | 在 `.zcode/config.json` 的 `mcp.servers` 中添加缺失的 `codegraph`。POSIX 驱动读取已有 JSON 需要 `python3` |
| `.gitignore` | 追加缺失的 `/.codegraph/` 和本次接入的 `/.codex/`、`/.zcode/` 规则 |
| `AGENTS.md` | 缺少 `## CodeGraph 与 RTK` 时追加[受管段落](managed-agents-block.md)。已有唯一合法段落时保留原文，缺 v4 标记只提示，继续配置其他目标 |

## 旧受管段落更新（AI 直接改写）

需要更新旧段落时，由 AI 直接编辑。驱动不比较段落全文，也不覆盖项目补充。

1. 读取[受管段落模板](managed-agents-block.md)。
2. 读取目标 `AGENTS.md` 的当前段落和项目特定补充。
3. 先把 `AGENTS.md` 备份到 `<项目>/.zcode/backups/`；仅接入 Codex 时备份到 `.codex/backups/`。
4. 用编辑工具重写该段，保留项目特定内容和 `<!-- agent-toolchain-managed:v4 -->` 标记。
5. 重新运行 `configure`；缺标记时它只提示，不会替换内容。

旧版 `## AI 工具` 标题仍由 AI 人工迁移；不要用脚本硬替换受管段落。

## 升级顺序

1. 运行 `upgrade --project <目标项目> --dry-run`，核对该驱动内置的受支持版本、下载来源和后续索引操作。
2. 运行 `upgrade --project <目标项目> --apply`。它会仅在当前受管工具不满足内置版本时安装；CodeGraph 有版本变化时执行 `codegraph index` 全量重建，没有变化时保留索引。
3. 将命令输出中的完整 `doctor` 结果交付给用户；失败时保留原始错误，停止而不以手工替代安装器继续。

## 调用驱动

从当前已加载 skill 的绝对 `SKILL.md` 路径定位驱动：把末尾 `SKILL.md` 替换为 `scripts/agent-toolchain.ps1`（Windows）或 `scripts/agent-toolchain.sh`（macOS/Linux）。该绝对 skill 路径由当前会话的 skill 清单提供。不得扫描 `plugins/cache`、按时间挑选版本、使用开发仓库路径，或自行展开 home 环境变量。

## 安装结果

- 日常工具使用和维护入口以项目根 `AGENTS.md` 的受管段落为准，参见[受管段落模板](managed-agents-block.md)。
- 本地索引 `.codegraph/` 和客户端配置目录不入库，核对项目 `.gitignore` 中对应规则。
- CodeGraph 的 MCP 配置生效通常需要新建会话或重启对应客户端。ZCode 若在 Settings → MCP 显示 codegraph 为 untrusted，先在客户端信任/连接；这是客户端状态，安装器写配置文件不能替代。
- `doctor` 通过只证明当前受管工具和索引可用；后续每次实际使用仍须以当前源文件、`rg`、未跟踪文件和刚修改文件复核结果。
