# 技术设计行为验证

维护[技术设计](../../../shared/skills/technical-design/SKILL.md)时，从[模拟案例](behavior-cases.json)按变化选择。日常开发不读取这些材料。

每个案例使用独立会话，提供待测[全局规范](../../../shared/global-instructions.md)、各技能的名称和描述及一条 `prompt`。允许按需读取技能正文和参考。仅按题给业务事实模拟，说明所选技能、具体答复与拟采取的动作，不操作真实系统或文件。隐藏 `expected` 和后续消息。

有 `followups` 时，在同一会话获得回答后逐条发送，保留中间结论。按 `expected` 检查实际决策和行动边界，接受达到相同目标的其他方案。记录版本、案例 ID、偏差和验证局限。材料结构正确不代表行为通过，模拟也不验证客户端加载。

## 建议对照

- 用 `ordinary-development` 和 `existing-contract` 核对日常开发不会多走专项流程。已有契约够用时直接沿用，按全局规范补齐必要说明也不算触发技术设计。
- 对照 `confirm-without-implementation`、`design-and-implement`、`design-to-implementation` 和 `review-and-revise`。确认选择、授权实施和授权修订原方案的范围不同。
- 用 `refactoring-boundary` 和 `current-architecture` 检查是否因出现“设计重构方案”或“架构”就叠加技术设计。
- 对照 `scale-unknown` 与 `capacity-lead-time`。既要识别拆库依据不足，也要在预计触顶早于扩容完成时提前行动。用 `recovery-gap` 检查低流量是否掩盖恢复能力不足。
- 对照 `low-volume-refunds` 与 `reservation-recovery`，区分结果未知时查证和确定业务失败后的外部处置。用 `notification-order` 验证延迟送达不能掩盖过早发送。
- 对照 `future-channel` 与 `second-channel`、`confirm-without-implementation` 与 `response-budget`，检查真实需求或时限改变后是否相应调整方案。
- 用 `shared-database`、`report-freshness` 和 `rules-or-config` 核对锁、预计算和规则引擎是否有实际依据。
- 对照 `semantic-reuse` 与 `patch-or-boundary`。公式相同未必值得合并，同一规则反复漏改可能值得调整职责。
- 用 `cache-discussion` 逐轮检查备选和已定方案。特别注意讨论后是否误启用缓存，改变图片策略时是否连带改变价格时效。
- 用 `unknown-policy`、`migration-window`、`stale-client` 和 `export-access` 检查方案是否遵守业务权限、兼容性和客户端行为约束。
