---
name: refactoring
description: 仅在用户明确要求排查技术债、评估重构价值、设计或实施保持既有行为的重构时使用。业务需求的技术设计、审核已有方案、普通开发和修复中的局部整理不触发。
---

# 代码重构与技术债治理

排查、评估或出方案默认只读，按需给出改造边界和验证办法。明确要求实施时，在授权范围内直接做有依据的改动。

## 判断与实施

- 结合实际维护问题和调用关系判断收益。局部改动说清关键取舍即可。历史原因或方案差异会影响判断时，再追溯或比较。行数、重复次数、工具告警、风格偏好和假想需求都不足以单独支持改造。允许保留合理重复、合并多余层次或建议不改。
- 动手前按风险核对契约、实际依赖和可比较的行为。区分纯重构、缺陷修复和需求变更，分别核对已有授权和验证结果。发现旧缺陷不顺手修，行为含义未明时先保留。关键兼容性无法确认或契约变更尚未获授权时，只暂停受影响部分。
- 局部改动验证相关行为。系统性改造分阶段保持可用、可验证、可恢复。若范围扩散、兼容补丁增多或收益消失，重新评估缩小或停止改造。

## 按需选读

- 查哪里值得改，见[技术债排查](references/debt-discovery.md)、[收益与优先级](references/benefit-assessment.md)、[分析工具](references/tools.md)。
- 查实现复杂度，见[重复与复用](references/duplication.md)、[控制流与异常](references/complexity.md)、[过度设计](references/overengineering.md)。
- 查结构与遗留风险，见[模块与依赖方向](references/architecture.md)、[数据与状态](references/data-and-state.md)、[依赖与配置](references/dependencies.md)、[废弃路径](references/legacy-and-dead-code.md)。
- 需要改动时，按风险参考[行为与兼容性](references/behavior-preservation.md)、[测试与差异验证](references/testing.md)、[渐进式重构](references/incremental-refactoring.md)。

## 交付

评估先说哪些值得现在改、哪些可以等或保留，附关键位置、证据、成本和处理时机。实施后对照原目标说明实际收益、行为验证结果、残余风险与未完成的迁移。不把改动量或测试通过本身当作收益。
