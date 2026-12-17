---
name: project-doc-planner
description: 设计或更新项目文档架构、根目录 AGENTS.md、开发规范、决策记录与可复用模板，以及 `.local` 私有层、私有环境资源与交付流程。用于文档规划或整理，不因普通开发、部署或修复任务自动重建文档体系。
---

# 项目文档规划器

只创建项目真正需要的文档结构。本 skill 只定义路由与质量约束；详细目录树和模板放在参考文件中，仅在任务命中时加载。

## 先确定范围

1. 提出结构前，阅读仓库的 `AGENTS.md`、`README*`、包清单、顶层目录和现有 `docs/`。
2. 识别项目类型、源码边界、用户、环境、部署需求和既有文档惯例。未知事实标记为 `待确认`，不得编造产品细节、主机、凭据、数据库名或命令。
3. 区分稳定公开规则、临时计划或复审记录，以及私有运行事实。小型配置包或范围狭窄的仓库不应生成完整文档骨架。
4. 保留已有项目义务；否则以当前 schema、API 契约和 UI 流程为准，不为旧结构引入长期运行时兼容路径。
5. 定位与本次工作有关的现行契约和设计理由，确认对应的维护入口。

## 核心边界

- `docs/` 保存可提交的稳定契约、规则、模板和脱敏的计划/问题/重构记录；`.local/` 是整体 Git 忽略的私有层，存放凭据、私有环境事实、发布产物、原始运行记录和任务暂存：`tmp/` 必备，dev/test/prod 环境事实在 `project-resources/`，其余子目录按使用场景裁剪。私密凭据保存前的访问检查见 [local-project-resources.md](references/local-project-resources.md#安全规则)。
- `external/`（与 `docs/`、`.local/` 平级的仓库根目录）保存面向外部使用者的交付资料（演示、外部对接文档、模板、工具等），由维护者手工维护：AI 日常开发中不读取、不检查、不主动更新，仅在用户明确要求维护对外资料时操作；目录以 `README.md` 作为唯一资源索引。
- 规划决策记录时，按[决策记录的启用条件与职责](references/doc-architecture.md#决策记录-decisions)判断哪些长期取舍需要单独留档。
- 普通文档目录需要说明阅读顺序、维护规则或区分现行与历史材料时，才单设 `README.md`。单篇文档可由父级或项目根入口直链。沿用项目已有的专用索引。
- 默认用简体中文编写项目文档。代码、命令、路径、配置键、协议字段和有契约意义的原文保持不变；项目明确采用其他语言时遵从项目约定。
- 设计按实际需要写明目标、可观察行为、关键取舍、重要风险和待解决问题，非目标在需要界定范围时说明。稳定行为契约保留在设计中。日常低风险任务可用 diff 与验证结果交付；确需持久记录时，本次测试项、验收和实际证据记在计划或对应问题/重构/部署记录中，关联记录用链接复用证据。只有影响决策、风险、回滚或用户明确要求时才展开实现细节。
- 将高频用户意图映射为含输入、预检、执行、成功证据、失败处理和记录位置的流程。交给开发者独立执行的需求、设计或计划，即使与实施一并交付也须独立需求评审。评审通过不自动授权实施。已授权的开发及内部计划按 `orchestrate-model-workflow` 分级，满足开工条件后执行开发和本地验证。生产写入、回滚、凭据变更和其他高影响动作保留其授权门槛。
- 不得复制参考仓库的产品专属模块、API、供应商、主机、账号、密钥或历史记录。

### 定性与定量的职责分工

遵循 SDD 分层。定性与定量是内容属性，三类文档都可涉及。定性要求须能观察和判定，避免只写“体验良好”或“性能正常”。

| 内容 | 需求/设计（spec） | 计划（plan） | 报告（report） |
| --- | --- | --- | --- |
| 职责 | 定义长期语义和约束 | 安排本次实现、验证和取证 | 区分已证实结果、推断和未验证项 |
| 定性 | 定义可观察行为、状态、错误、不变量和边界 | 指定场景、步骤、预期信号和取证方法 | 记录观察结果和适用范围 |
| 定量 | 定义指标、单位、运算符、目标或阈值、基线或对照、条件和测量方法 | 明确本次环境、样本、负载和命令，记录实测值、状态和证据路径 | 记录环境、样本、实测值、对照原阈值的判定、证据路径和外推边界 |

计划不得越权成为需求来源。稳定语义或阈值变化时，先更新项目已有的权威设计。缺少契约时按项目惯例新建，可选用 `functions/`。单次实测结果不能改写契约。

- 仅文档整理、机械性整理或内部重构，且不改变 API、schema、权限、UI、错误语义和稳定质量指标时，可用 plan-only。无独立设计时按计划中的验收条件验证，不计算设计快照。
- 临时例外须在计划中记录 waiver、批准人、理由、受影响契约和重新验证要求。waiver 只接受执行风险，稳定变化仍须在交付前回写 spec，必要时重新冻结基线。

### 设计基线

跨版本验收、多人基于同版设计并行交付或明确要求追溯时，用稳定的 AC/NFR ID 逐项关联验收、验证和证据。已有设计时，在计划中记录 revision、hash 和精确引用的 ID 集合。设计变更须追加记录，说明对既有计划的影响并重新验证。

快照应能复算。仅对明确的 spec 范围计算，排除 hash 字段本身及执行期间变化的计划或报告链接。记录算法、范围和快照时间。其他任务按需记录范围、验收、验证和结果，已有问题或重构记录足够时无需另建计划。

## 按需加载参考

| 需要 | 读取参考 |
| --- | --- |
| 完整公开文档树、目录职责或文档大纲 | [doc-architecture.md](references/doc-architecture.md) |
| 决策记录、取舍历史、冲突检查与取代 | [架构参考中的决策记录](references/doc-architecture.md#决策记录-decisions)、[项目决策索引模板](references/templates/decisions-readme-template.md)、[单条决策模板](references/templates/decision-record-template.md) |
| 文档生命周期、归档、合并、废弃和清理 | [document-cleanup-guide.md](references/document-cleanup-guide.md) |
| 开发规范、架构、前后端边界、安全或验证 | [development-standards.md](references/development-standards.md) |
| `.local` 私有层、dev/test/prod 上下文、tmp 暂存、部署、发布、回滚或环境隔离 | [local-project-resources.md](references/local-project-resources.md) |
| 可复用的项目根目录指令文件 | [root-agents-template.md](references/root-agents-template.md) |
| `docs/` 及子目录 `README.md` 格式 | [dir-readme-template.md](references/templates/dir-readme-template.md)；项目根 README 保留使用手册定位 |
| 架构总览格式 | [architecture-overview-template.md](references/templates/architecture-overview-template.md) |
| 长期测试与验证说明格式 | [verification-guide-template.md](references/templates/verification-guide-template.md) |
| 压测、验收、审计或专项分析报告格式 | [report-template.md](references/templates/report-template.md) |
| 安装、运行、构建、部署、回滚或 runbook 格式 | [operation-guide-template.md](references/templates/operation-guide-template.md) |
| 长期需求与行为契约格式 | [feature-design-template.md](references/templates/feature-design-template.md) |
| 单次交付计划与证据格式 | [plan-template.md](references/templates/plan-template.md) |
| 跨会话未完成事项清单（阻塞、待确认、待办、观察项）格式 | [todo-blockers-template.md](references/templates/todo-blockers-template.md) |
| 未来优化与条件触发事项（当前不做、储备登记）格式 | [reserve-items-template.md](references/templates/reserve-items-template.md) |
| 对外资料目录定位、资源索引与维护边界 | [external-docs-readme-template.md](references/templates/external-docs-readme-template.md) |
| 问题（bug）记录格式 | [bug-template.md](references/templates/bug-template.md) |
| 重构记录格式 | [refactor-template.md](references/templates/refactor-template.md) |
| 部署记录格式 | [deploy-record-template.md](references/templates/deploy-record-template.md) |
| 发布材料（release / rollback / checksums）格式 | [release-materials-template.md](references/templates/release-materials-template.md) |
| 私有环境 README 格式 | [env-readme-template.md](references/templates/env-readme-template.md) |

任务选择了哪个参考，就完整阅读哪个。填写模板时也读取对应架构、开发规范或私有资源参考中的相关约束，不能仅凭模板补全政策；不要因文件存在而加载全部参考。模板中的路径和章节是待裁剪的候选，成品只保留实际存在的相对链接和适用内容。

## 规划与产出

1. 提出最小可用结构，并说明每个保留目录的必要性；同时明确是否启用 `docs/decisions/`，启用的理由或不启用的判断。
2. 默认创建或规划被 `.gitignore` 保护的 `.local/` 私有层：`tmp/` 与 `project-resources/` 是固定成员；dev/test/prod 分区仅在确有对应环境时建立。
3. 用户明确要求规划对外资料时，只在 `external/` 创建资源索引骨架和必要的分组目录，演示、对接或工具细节由维护者填写。
4. 让根 `AGENTS.md` 链接项目读取顺序、交付流程、环境边界和验证预期；持久政策只保留一个权威位置。
5. 使用相对 Markdown 链接创建或更新文件。模板保持通用、占位符清晰；复制后删去 skill 使用说明，改写指向 skill 的链接，只保留目标项目适用的内容。
6. 清理或重组前按[清理指南](references/document-cleanup-guide.md)核对职责、引用、基线、证据和恢复途径，再决定保留、合并、归档、废弃或删除。不能仅因长期未更新就删除仍承担契约、审计或历史证据职责的文档。删除、覆盖或移动前须有可恢复副本或 Git 记录。
7. 验证目录入口、模板覆盖、链接目标、忽略规则，以及交付流程、脚本、环境规则和验证说明的一致性。Git 忽略须同时核对目标路径被忽略且未被跟踪；已跟踪的私有文件不能仅靠新增忽略规则宣称安全，不自动取消跟踪或改写历史。

启用 `docs/decisions/` 时，用索引模板生成含本地冲突检查规则的 `README.md`，从根 `AGENTS.md` 链接该入口。验收时核对即使没有条目也能在项目内找到并执行规则。

## 必须交付

文档架构任务应返回或创建：

- 建议目录树及每个保留目录的简要职责；
- 启用决策记录时的 `decisions/` 索引与冲突检查入口；有符合记录边界的判断时含首条记录；
- 公开/私有边界及适用时的 Git 忽略证据；
- 交付流程映射和相关操作的授权边界；
- 首批需创建或更新的文件、验收证据和未解决假设；
- 用户要求时提供清晰可读的 `AGENTS.md` 大纲。

报告具体改动文件、已执行验证、重要限制和下一项可执行决策。不得仅因生成了目录树就宣称文档结构完成。
