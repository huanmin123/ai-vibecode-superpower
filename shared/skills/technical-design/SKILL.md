---
name: technical-design
description: 仅在用户明确要求制定或继续讨论技术方案、设计架构或具体实现（如表结构、接口）、结合项目做技术选型时使用。普通开发、修复、执行既定方案、知识问答、梳理现状和单纯审核不触发。仅设计保持原行为的重构方案时用 refactoring，不叠加本技能。
---

# 技术设计与选型

围绕本次要做的技术决定，沿用已确认的业务规则和现有证据。仅要求实现时，即使强调合理设计、可扩展性或涉及多个模块，也直接按开发任务处理。

优先选择整体简单、可维护的做法。新增复杂度要能解释解决了什么问题、更简单的做法缺在哪里、收益是否值得长期成本。按出错后果保证关键行为，低频也不能省掉必要保障。技术选择不能擅自增加产品需求。

## 按需选读

- 判断要不要改、用什么，见[方案取舍](references/tradeoffs.md)、[技术选型](references/technology-selection.md)、[核实假设与工具](references/tools.md)。
- 确定职责与交互，见[架构与业务规则](references/architecture-and-rules.md)、[接口与契约](references/interfaces-and-contracts.md)、[客户端与库](references/clients-and-libraries.md)。
- 保护业务结果，见[数据与状态](references/data-and-state.md)、[并发与一致性](references/concurrency-and-consistency.md)、[异步与恢复](references/async-and-recovery.md)、[权限与数据边界](references/security-and-permissions.md)。
- 判断规模、变化和验证方式，见[容量与成本](references/capacity-and-cost.md)、[演进与迁移](references/evolution-and-migration.md)、[验证与观测](references/verification-and-observability.md)。

## 交付

[多轮讨论](references/decisions-and-delivery.md)沿用已定选择，探讨备选不代表采纳。先回答当前问题，单点决策说清依据和适用条件即可。需要落地的方案说明谁负责、关键行为如何实现和验证。可以建议维持现状，缺证时给出条件和待核实项。

只要求设计时默认在对话中交付，不自动建档、审核或实施。明确要求设计并实施时按已有授权继续，无需例行确认。
