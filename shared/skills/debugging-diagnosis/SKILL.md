---
name: debugging-diagnosis
description: 用户明确要求疑难诊断，或已发生的故障经定向核查仍原因不明、关键证据冲突或修复反复失效且无法解释时使用。普通 Bug 能定位就直接处理。
---

# 疑难问题诊断

按不确定性和影响查明故障机制，不因偶发、跨模块或涉及并发就逐项排查。已在专项性能排查中核实的慢请求和超时，复用证据，只追查剩余疑点。

沿用原任务授权。只问原因就只排查，已要求修复则在依据充分后继续修复和验证。聚焦同一故障及直接相关路径，不自动扩大为全面复审、性能排查或安全审计。

## 按疑点选读

- 不知从何查起时，用[现场与对照](references/diagnostic-methods.md)寻找最早偏差。有多个解释或调查停滞时，看[假设与证伪](references/hypothesis-and-evidence.md)。
- 难以复现或测试不稳定时，看[复现与隔离](references/reproduction.md)。以前正常时查[版本与变更](references/regression.md)。缺少观测时选[诊断工具](references/diagnostic-tools.md)。
- 按故障路径选读[并发与状态](references/concurrency-and-state.md)、[业务数据与分布式调用](references/data-and-distributed.md)、[环境与构建](references/environment-and-build.md)、[运行时与资源](references/runtime-and-resources.md)、[前端与客户端](references/frontend-and-client.md)或 [AI 应用](references/ai-applications.md)。
- 修复失效、验证受阻或需要确认修复时，查[失败分辨与修复验证](references/repair-verification.md)。

## 何时改、何时停

区分事实与推断，优先做能区分主要解释的最小检查。明确实验要验证什么及如何判读，实验改动不直接作为修复交付。正式修复要有证据解释触发条件、故障机制和改动为何有效，不强求稳定复现。

修后仍失败，先核实新代码是否生效、验证是否有效、是否仍为原故障。证据不再支持原判断时换方向，不靠叠加补丁碰运气。

结论先说根因或定位进度、实际改动和验证结果。止损、根治与未验证项分开说。授权范围内已无有效取证途径时，说明已排除的方向、剩余疑点及能推进判断的最小证据。
