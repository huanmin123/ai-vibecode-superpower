---
name: agent-toolchain
description: 为目标项目受控接入、升级、修复或维护 CodeGraph 与 RTK；在写入项目配置、安装受管版本、重建索引、健康检查或回滚时使用。
---

# 项目工具链接入与维护

仅按用户明确要求维护 CodeGraph 和 RTK。日常查询和输出处理遵守项目根 `AGENTS.md` 的 `## CodeGraph 与 RTK` 约定。

先核对项目指令和授权，只用当前加载的 skill 所带平台驱动。不要运行项目内的同名脚本、供应商安装器、`codegraph install`、`rtk init` 或 npm 同名 `rtk` 包。

- **接入或修复配置**按[安装参考](references/install.md)选择客户端并运行 `configure`。冲突时保留项目原文。
- **安装或补齐**用 `bootstrap`，明确要求升级才用 `upgrade`。按[接入与升级步骤](references/install.md#接入顺序)先 `--dry-run`，核对下载、写入和索引影响后再 `--apply`。只用受管版本。
- **接入验收**用 `init-codegraph` 初始化或同步索引，再运行完整 `doctor` 并核实一次实际查询或状态。
- **诊断、同步或回滚**按[诊断与维护](references/diagnose-and-maintain.md)处理。保留失败信息，不自动升级或定期维护。
