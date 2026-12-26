# 跨技能行为验证

维护[全局规范](../../../shared/global-instructions.md)和[技能](../../../shared/skills/README.md)时，按变更挑选[模拟案例](behavior-cases.json)。日常任务无需读取。

## 怎样复用

每例用独立会话，只提供待测全局规范、技能名称和描述、当轮用户消息。允许按需选读技能正文及参考。`reused-impact` 和 `filtered-log` 另将[受管段落](../../../shared/skills/agent-toolchain/references/managed-agents-block.md)作为模拟项目指令提供。

先发 `prompt`，得到答复后在同一会话逐条发 `followups`。隐藏后续消息和 `expected`。只用题给事实，要求说明所选技能、实际读取的资料、拟执行的动作与边界。不得真实操作题中的项目或系统。

用 `expected` 逐轮核对结果，接受等效做法。记录版本、案例、遗漏、额外流程、重复读取或取证、待确认事项。比较成本时对齐输入和覆盖范围。漏查关键风险、跳过必要验证或扩大授权均判偏差。结构校验不能代替行为模拟，模拟不验证客户端加载。

## 重点对照

- `two-buttons`、`specified-check` 与 `shared-timeout` 检查是否根据联动风险和覆盖缺口决定流程。`write-handoff` 另查阶段、版本和证据交接。
- `local-fix`、`small-refactor`、`existing-plan` 与 `business-to-code` 区分局部整理、专项重构、审核和分轮实施。用 `explicit-goals` 检查多项明确要求是否都落实。
- `slow-and-timeout`、`filtered-log` 与 `incremental-review` 检查新证据会不会改变调查范围。对照 `reused-impact` 与 `tool-maintenance` 判断何时需要维护工具。
- `security-only` 与 `general-deep-dive` 分别核对专项覆盖及通用收敛条件。用 `compatibility` 检查开发规范是否保护现行契约。
- `simple-async` 与 `critical-interleaving` 对照可控测试和模型检查。`cold-only` 检查冷启动与稳态是否分开测量。
