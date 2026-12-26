# 项目接入与安装

## 先决条件与边界

使用[当前 skill 的平台驱动](#调用驱动)。核对项目根 `AGENTS.md` 和本次写入授权。冲突、检查或安装失败时保留原始错误，除下述接入步骤明确允许的处理外均须停止。

- 版本、来源、平台资产和 SHA-256 以驱动内置 manifest 为准。不查最新版，不在项目中指定版本。更新受支持版本须同步审查 skill 和两个驱动。
- `bootstrap` 和 `upgrade` 每次必须指定 `--dry-run` 或 `--apply` 其中之一。其他操作拒绝这两个参数。`configure` 会直接写入。
- POSIX 驱动预览命令入口与 PATH 目标。写前检查相关 shell 配置和 Linux `environment.d` 文件，受管标记残缺、重复或内容不明时保留原文。Bash 沿用当前登录启动文件，避免新建文件遮蔽已有配置。
- 本次下载可设置 `AGENT_TOOLCHAIN_PROXY=direct` 或 `AGENT_TOOLCHAIN_PROXY=<scheme://host:port>`，不写入项目配置。

## 接入顺序

以下命令均带 `--project <目标项目>`。仅配置项目时单独运行第 2 步。

1. 运行 `bootstrap --dry-run` 确认平台支持。仅因受管版本不一致而失败且明确获准升级时，改用 `upgrade --dry-run`。核对下载、写入和索引影响。预检未通过时保留项目原样，包目录存在但版本清单缺失或不可读时停止。
2. 预检通过后，两种路径都须核对下表范围并运行 `configure`。
3. 配置成功后按预检结果运行 `bootstrap --apply` 或 `upgrade --apply`。CodeGraph 禁用 npm 安装脚本，RTK 校验归档摘要与架构。已有 RTK 目标版本但入口未就绪时，仅在完整校验通过后恢复入口，失败保留原有版本和发布状态。
4. 首装或补齐后用 `init-codegraph` 初始化或增量同步，再运行完整 `doctor`。升级已自动运行完整 `doctor`，仅当工具均就绪、唯一缺口为 `codegraph-index: needs_init` 且获准初始化时，才用 `init-codegraph` 补齐并以完整 `doctor` 复验。其他失败均停止。检查通过后核实一次相关查询或 `codegraph status`。

### configure 的客户端与写入范围

显式传入 `--client codex|zcode|both` 可指定客户端。省略时按现有 `.codex/`、`.zcode/` 目录接入，两者都有则都接入。都没有时，交互终端会询问用户。非交互调用须按当前会话宿主指定 `--client`，不确定时先询问用户。

只预检所选客户端和共用文件，保留其他 MCP 服务。Git 项目若已跟踪目标配置或索引、有效规则明确取消忽略，或查询失败，写入前停止。缺少忽略规则时可补齐。已有 CodeGraph 配置须使用 `codegraph`、按顺序传入 `serve` 和 `--mcp` 两个参数，ZCode 显式指定的 `type` 须为 `stdio`。遇到配置冲突、无法安全合并的内联表或点号键、旧标题 `## AI 工具`、受管标题重复或格式冲突，写入前停止。Markdown 围栏内的示例不作为标题或受管标记。

| 目标 | 无冲突时的处理 |
| --- | --- |
| Codex | 在 `.codex/config.toml` 中新增缺失的 CodeGraph 主表 `[mcp_servers.codegraph]` 及环境变量表。识别带引号、空白和尾注的等价表头。表重复、主表缺环境变量表或无法安全合并时按冲突处理 |
| ZCode | 在 `.zcode/config.json` 的 `mcp.servers` 中添加缺失的 `codegraph`。POSIX 驱动读取已有 JSON 需要 `python3`。Windows 驱动在写入前序列化，超出可保留的嵌套深度时报错退出 |
| `.gitignore` | 追加缺失的 `/.codegraph/` 和本次接入的 `/.codex/`、`/.zcode/` 规则 |
| `AGENTS.md` | 缺少 `## CodeGraph 与 RTK` 时追加[受管段落](managed-agents-block.md)。已有唯一合法段落时保留原文，缺 v4 标记只提示，继续配置其他目标 |

## 旧受管段落更新（AI 直接改写）

旧标题或段落须人工迁移。先将 `AGENTS.md` 备份到项目的 `.zcode/backups/`，仅接入 Codex 时用 `.codex/backups/`。对照[受管段落](managed-agents-block.md)编辑，保留项目补充及 `<!-- agent-toolchain-managed:v4 -->`，再运行 `configure` 核对。驱动不会重写旧段落。

## 升级顺序

1. 运行 `upgrade --project <目标项目> --dry-run`，核对该驱动内置的受支持版本、下载来源和后续索引操作。
2. 运行 `upgrade --project <目标项目> --apply`。仅安装或修复未就绪的受管工具。CodeGraph 从缺失变为已安装或版本变化时，已有索引执行 `codegraph index` 全量重建，索引为空或缺失则初始化。修复同版本 CodeGraph 或仅升级 RTK 时保留索引。
3. 驱动在受管工具目录按项目路径摘要记录待重建状态。安装或索引操作中断后，对原项目重试 `upgrade` 会补做未完成的索引操作，重建或初始化并核对状态成功后清除记录。交付完整 `doctor` 结果。

## 调用驱动

以会话清单中当前 skill 的 `SKILL.md` 所在目录为准。Windows 使用 `scripts/agent-toolchain.ps1`，macOS/Linux 使用 `scripts/agent-toolchain.sh`。不要通过缓存扫描、时间戳、仓库或 home 路径猜测驱动。

## 安装结果

- 本地索引 `.codegraph/` 和所选客户端配置目录不入库。Git 项目以实际忽略和跟踪状态验收。
- CodeGraph 的 MCP 配置生效通常需要新建会话或重启对应客户端。ZCode 若在 Settings → MCP 显示 codegraph 为 untrusted，先在客户端信任/连接；这是客户端状态，安装器写配置文件不能替代。
- `doctor` 通过只证明当前受管工具和索引可用。按[受管段落](managed-agents-block.md)定向复核关键结论和潜在漏项。
