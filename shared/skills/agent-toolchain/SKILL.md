---
name: agent-toolchain
description: 按用户明确要求接入、升级、修复或维护 CodeGraph 与 RTK，支持项目配置、受管安装、索引维护、健康检查与当前受管版本的 RTK 入口恢复。
---

# 项目工具链接入与维护

仅按用户明确要求维护 CodeGraph 和 RTK。日常查询和输出处理遵守项目根 `AGENTS.md` 的 `## CodeGraph 与 RTK` 约定。

先核对项目指令和授权，只用当前加载的 skill 所带平台驱动。不要运行项目内的同名脚本、供应商安装器、`codegraph install`、`rtk init` 或 npm 同名 `rtk` 包。

- **完整接入**按[接入顺序](references/install.md#接入顺序)先预检，再配置项目、安装和验收。接入中改用已获授权的升级流程也须先完成项目配置。
- **仅配置项目**按[客户端与写入范围](references/install.md#configure-的客户端与写入范围)运行 `configure`，冲突时保留项目原文。
- **安装或补齐**用 `bootstrap`，明确要求升级才按[升级顺序](references/install.md#升级顺序)用 `upgrade`。先 `--dry-run` 核对下载、写入和索引影响，再 `--apply`。
- **诊断与维护**按[维护参考](references/diagnose-and-maintain.md)处理。只要求健康检查时报告结果和建议，不安装、重配或写入索引。
