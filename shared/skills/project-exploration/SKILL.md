---
name: project-exploration
description: 仅在用户明确要求了解现有项目、梳理模块关系或业务链路、追溯设计原因或单独分析变更影响时使用。普通开发、修复、简单定位及需求或实施中的常规影响分析不触发。
---

# 项目理解与遗留系统接手

先确定用户想弄清的问题和范围。优先复用仍适用的探索结论，只补查变化、矛盾和关键缺口。证据足以回答就停止，无需从仓库根目录重新扫描或逐篇读取参考。

探索默认只读，不自动启动服务、安装依赖、维护索引或写入文件。发现问题可说明依据和影响，不自行转入修复、重构或专项评审。用户同时要求实施时，沿用已有授权和正常开发流程。

## 按需选读

- 接手项目或理解模块，见[项目概览](references/project-overview.md)、[模块边界](references/modules-and-boundaries.md)、[运行与配置](references/runtime-and-configuration.md)。
- 还原业务，见[业务链路](references/business-flows.md)、[隐式依赖](references/implicit-dependencies.md)、[数据与状态](references/data-and-state.md)、[外部集成](references/external-integrations.md)。
- 解释原因或评估改动，见[历史设计](references/history-and-decisions.md)、[变更影响](references/change-impact.md)、[测试与验证](references/testing-and-verification.md)。
- 判断旧结论能否沿用、如何补证，见[证据与复用](references/evidence-and-reuse.md)、[探索工具](references/tools.md)。

## 交付

先回答问题，给出关键依据和适用范围。区分已确认事实、条件成立时的行为、推断和未知，指出会改变判断的缺口。按需提供[项目理解报告和关系图](references/reports-and-diagrams.md)，简单问题直接说明。
