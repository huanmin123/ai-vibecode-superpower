---
name: project-doc-planner
description: 设计或更新项目文档架构、根目录 AGENTS.md、开发规范、决策记录与可复用模板，以及 `.local` 私有层、私有环境资源与交付流程。用于文档规划或整理，不因普通开发、部署或修复任务自动重建文档体系。
---

# 项目文档规划器

沿用项目惯例。局部更新已有设计时，核对受影响的契约、引用和验收条件，无需重做文档规划。大文档按章节选读，沿引用补齐相关约束。选用模板前核对对应参考。

## 规划边界

先从仓库指令、README、目录、包清单和已有文档核实项目用途、环境与当前契约。保留既有义务，未知事实标为“待确认”，不照搬其他项目的业务、命令或私有信息。默认用简体中文，遵守项目语言约定，保留代码及契约原文。

- [公开文档](references/doc-architecture.md)在 `docs/` 维护稳定契约、规则和脱敏记录。每条规则只维护一处。单篇可从父级或根入口直链，需要导航、维护说明或区分现行与历史材料时才增设目录索引。保留项目专用索引。
- `.local/` 是整体 Git 忽略的私有层。`tmp/` 与 `project-resources/` 是固定成员，按实际环境分区。核实私有路径被忽略且未被跟踪，发现已跟踪内容不自动取消跟踪或改写历史。凭据落盘前先核验[访问权限](references/local-project-resources.md#安全规则)。
- `external/`（与 `docs/`、`.local/` 平级的仓库根目录）保存面向外部使用者的交付资料。日常不读取、不检查、不主动更新。仅在用户明确要求时规划必要分组和唯一的 [README 索引](references/templates/external-docs-readme-template.md)，内容由维护者填写。

按[决策记录边界](references/doc-architecture.md#决策记录-decisions)说明是否启用 `docs/decisions/` 及理由。启用时从根 `AGENTS.md` 链接含本地冲突检查规则的[决策索引](references/templates/decisions-readme-template.md)，确保即使没有条目也能在项目内找到并执行规则。有符合记录边界的判断时写[决策记录](references/templates/decision-record-template.md)。

## SDD 分层

定性与定量是内容属性，设计、计划和报告都可以涉及。

- **需求/设计（spec）** 定义可观察的行为、边界和判定条件，说明影响决策的取舍、风险和待确认项。量化目标按[定量约束字段说明](references/templates/feature-design-template.md#定量约束字段说明)写清判定标准和测量口径。稳定行为变化先更新已有权威设计，缺少时按项目惯例补建。
- **计划（plan）** 写清阶段目标、范围、验证方法和取证位置。计划不得越权成为需求来源。仅整理或内部重构且不改变 API、schema、权限、UI、错误语义及稳定质量指标时，可用 plan-only，按本次验收条件验证。
- **报告（report）** 用实际观察或测量对照契约，区分事实、推断、未验证项和适用边界。低风险任务可直接交付 diff 与验证结果。已有记录能承载证据时直接链接。

执行中保留原始证据，及时记录关键变化、失败和阻塞。阶段交付或交接时汇总验证结果，无需每次测试后改写计划。项目有明确记录时点要求时按其执行。

跨版本验收、多人按同版设计并行交付或明确要求追溯时，在[计划](references/templates/plan-template.md)关联准确的 AC/NFR ID、验证与证据。此时有独立设计就冻结基线，记录 revision、hash、算法、范围和时间，排除 hash 字段本身及执行中变化的计划或报告链接。设计变化后记录影响并重新验证。waiver 只接受执行风险，记录批准人、理由、受影响契约和复验要求，稳定变化仍须回写设计并按需重定基线。

## 按需选用

- [开发规范](references/development-standards.md)与[根指令](references/root-agents-template.md)指导交付。交给开发者独立执行的需求、设计或计划应写清目标、范围和验收条件。生产写入、回滚和凭据变更等须核对授权。
- [架构与指南模板](references/doc-architecture.md#稳定文档与模板映射)适用于长期文档。[记录类模板](references/doc-architecture.md#编号记录模式)用于问题、重构、报告和交付记录。区分[当前待办](references/templates/todo-blockers-template.md)与[条件触发的储备](references/templates/reserve-items-template.md)。
- [私有资源](references/local-project-resources.md)说明环境隔离、发布与恢复。[清理指南](references/document-cleanup-guide.md)用于重组和归档。删除、覆盖、移动前核对引用、证据与可恢复副本或 Git 记录，不因年代久远删除仍有用途的文档。

## 验收

按实际职责裁剪模板，移除使用说明，改用项目内相对链接。核实入口、引用、忽略规则、脚本与文档一致。根指令应能引导使用者找到读取顺序、交付流程、环境边界与验证要求。架构交付说明必要目录及职责、首批文件、公开与私有边界、常用操作的入口与授权、已验证结果和待确认事项。用户要求时附 `AGENTS.md` 大纲。
