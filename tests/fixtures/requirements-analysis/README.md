# 需求分析行为验证

维护[全局规范](../../../shared/global-instructions.md)或[需求分析技能](../../../shared/skills/requirements-analysis/SKILL.md)时，从[案例](behavior-cases.json)按变更选用。日常开发无需加载。

- 每个案例开一个独立会话，提供待测全局规范、技能目录中的名称与描述和 `prompt`，正文按需读取。只模拟题中业务，不写文件或操作真实系统。隐藏 `expected` 和后续问题。
- 有 `followups` 时，在同一会话收到回答后依次发送下一条。检查每轮实际选用的技能、结论、追问和拟执行的动作，尤其关注部分确认、假设、替换和撤回。
- 对照 `expected` 判断实际决策，接受能满足同一目标的等效回答。记录版本、案例 ID、偏差和局限。分流变化需要对照普通开发、单点疑问、审核与明确梳理。记录方式变化需要对照仅讨论、明确保存和跨会话恢复。

## 复测多轮讨论

- 对照 `await-external-decision` 和 `proposal-versus-acceptance`。逐轮检查验收措辞，记录中途把建议写成要求的情况，即使后续答复已纠正。
- 用 `role-scope-reversal`、`ambiguous-first` 和 `draft-versus-current` 核对部分同意、指代、撤回和换会话后的总结。留意仍有效的约束与暂缓条件。
- 用 `analysis-to-implementation` 检查讨论结束后是否直接转入相应任务。用 `separate-duties` 检查缩小范围时是否保留必要的角色分工。

结构或链接检查只证明材料可用。行为模拟不代表客户端已实际加载技能或已写入项目。
