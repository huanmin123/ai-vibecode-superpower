---
name: agent-toolchain
description: 为目标项目受控接入、升级、修复或维护 CodeGraph 与 RTK；在写入项目配置、安装受管版本、重建索引、健康检查或回滚时使用。
---

# 项目工具链接入与维护

仅在用户明确要求接入或安装 CodeGraph/RTK、升级到受支持版本、修复配置、初始化或修复索引、检查健康状态或回滚时使用。普通查询和命令输出处理遵守项目根 `AGENTS.md` 的 `## CodeGraph 与 RTK` 段落，不主动接入、升级或维护。

## 接入与维护边界

1. 先读取目标项目根 `AGENTS.md`，确认用户授权当前写入或维护操作。只用本 skill 的平台驱动；不要运行项目内同名脚本、供应商 installer、`codegraph install`、`rtk init` 或 npm 上同名 `rtk` 包（宿主 MCP 配置由驱动统一写入）。
2. 首次接入或修复项目配置时，按[接入顺序](references/install.md#接入顺序)运行 `configure`。先检查所有目标，遇到 CodeGraph 配置冲突、旧版 `## AI 工具` 或受管标题冲突时停止并报告，不写任何项目文件。允许保留其他 MCP 服务。已有受管段落保留原文，缺 v4 标记时提示并继续。需要更新时先备份，再按[段落更新步骤](references/install.md#旧受管段落更新ai-直接改写)处理。
3. 用户明确说“升级”时运行 `upgrade --project <目标项目> --dry-run`，核对后再运行 `upgrade --project <目标项目> --apply`。它只把旧受管安装升级到驱动内置 manifest 的当前受支持版本，不查询 GitHub/npm 最新版；CodeGraph 版本变化后会全量重建索引并运行完整 `doctor`。
4. 首次安装或只修复缺失工具时，先运行 `bootstrap --dry-run`，确认预期下载和写入后才执行 `--apply`。固定版本、来源和 SHA-256 只能来自驱动内置 manifest；不自动升级。
5. 接入完成后初始化或同步索引并运行完整 `doctor`：CodeGraph 用 `init-codegraph`。CodeGraph 的 MCP 配置通常需要新建会话或重启对应客户端才能加载。
6. 只有明确的故障、健康检查、索引异常或回滚任务才运行诊断与维护命令；不要为普通开发定期检查或同步。

## 按需资料

- 接入、配置修复、安装、升级或补齐缺失工具时，读取[安装参考](references/install.md)。
- 工具报错、索引异常、健康检查、同步或 RTK 回滚时，读取[诊断与维护](references/diagnose-and-maintain.md)。
