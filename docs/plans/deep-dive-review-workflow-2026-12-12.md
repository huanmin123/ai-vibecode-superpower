# 工作流与文档专项审查

## 后续处理结果

2026-12-12，四个专项已在工作区完成修订，尚未部署。下方初审记录保留当时的判断、候选稿和复现证据。

| 专项 | 已处理 |
| --- | --- |
| [工作流](../../shared/skills/orchestrate-model-workflow/SKILL.md) | 明确授权范围、共享写入顺序和独立复审需要的证据。命中具体阻塞条件时优先阻塞交付。 |
| [使用手册](../../README.md)与[角色规范](../../shared/roles/README.md) | 使用手册保留首次安装路径，模型绑定和宿主差异集中到角色规范。 |
| [其他技能](../../shared/skills/) | 修复 POSIX 接入遇到冲突时提前改写 ZCode 配置的问题。区分首次确认与已登记的待裁决项，整理其余四个技能。 |
| [系统命令](../../shared/docs/system/README.md) | SSH 和 SCP 示例默认沿用配置端口，严格核对主机密钥。安装失败时停止，成功后复验版本与路径，摘要不匹配时显示期望值和实际值。 |

相对初审基线，使用手册、全局规范、角色规范、技能与系统命令共 23 份文档从 85,577 减至 74,012 个字符，减少 13.5%。统计不含角色正文及其预设副本、测试、脚本和审查记录。

第四专项通过 3 项定向测试和 8 段 Shell 语法检查。40 个本地场景覆盖包管理器、下载地址解析、摘要校验和远端探测命令。按两套宿主目录核对了本地链接。未在 Windows 上执行 PowerShell，未连接远端或安装软件。

## 初审基线

2026-12-12，`master`，基线 `d8596d5`。本次按用户要求先查工作流，再分专题检查文档是否准确、容易执行、有无重复。仅出报告（report-only），正文、预设、安装器和测试保持原样。详细证据和改写示例见[问题记录](deep-dive-review-workflow-2026-12-12-issues.md)。

## 建议顺序

**保留五阶段工作流，先消除会让执行者做出相反决定的规则，再压缩重复内容。** 本次还复现了一处配置写入缺陷。审查已完成，缺陷尚未修复。

| 顺序 | 专项 | 结论与处理建议 |
| --- | --- | --- |
| 1 | [工作流](deep-dive-review-workflow-2026-12-12-issues.md#一工作流) | 先澄清界面数据权限、已授权共享写入和复审判级顺序。补齐新实例获取证据的要求。候选稿把 Critique 从 1,173 字符压到 868，减少约 26%。旧测试对措辞敏感，不能直接替换。 |
| 2 | [使用手册与角色规范](deep-dive-review-workflow-2026-12-12-issues.md#二使用手册角色规范与全局指令) | README 开头按任务类型给出三种结果，接着写首次安装。模型绑定规则集中在角色规范，保留单组和多组的差别。 |
| 3 | [其他技能](deep-dive-review-workflow-2026-12-12-issues.md#三其他六个技能) | POSIX 版 agent-toolchain 会在检查旧标题冲突前写入现有 ZCode 配置，建议优先修复。另明确深挖复审中首次确认 C 类和已有 C 类待裁决的区别。其余入口以去重为主。 |
| 4 | [系统命令](deep-dive-review-workflow-2026-12-12-issues.md#四宿主与系统命令文档) | 统一默认连接参数与安装复验的失败处理。保留各平台可执行的完整示例。 |

**建议先定复审判级顺序。** 某个需求外的重复函数尚未接入，既不改变行为又命中明确阻塞条件。建议优先判定具体 blocker，其余不改行为的越界整理交用户决定。六个案例各用两版文字独立试读一次，只有这个案例的判读不同。这项取舍只写入候选稿。

## 复核范围

第一项以[工作流](../../shared/skills/orchestrate-model-workflow/SKILL.md)为中心，核对全局入口、角色、安装渲染和契约测试。以 [AGENTS.md](../../AGENTS.md) 指定的各自权威来源为准。工作区已有 `install.sh` 模式变更与未跟踪的 `.openidea/`，均保留。只新增本报告与问题记录，不安装、不发布、不改配置。

工作流专项预算八轮。下表 W 指工作流正文，T 指 [工作流契约测试](../../tests/standalone_workflow_contract.test.mjs)。其他文档按主题分别评估，单独说明核查深度。

| 轮次与视角 | 核查结果 |
| --- | --- |
| R1 规则与边界 | 分五路查入口、判级、选角、角色交接和测试，三组独立复核。六条行动建议见问题记录 W1–W6。证据同时指向复审材料缺口的两条线索合并为 W5。 |
| R2 用户场景 | 两路复查 12 个场景，无新增。W:16、44、50 允许独立工作继续，共享部分排序，副作用先核授权。W:68、70、72、76、78 覆盖无界面脚本、普通越界整理、返工重审、报告交付和验证过期。W:21–22、82–92 区分拒绝、超时、无法独立验收、其他会话和旧执行者未停止。 |
| R3 跨文件交互 | 两路复查 10 组交互，无新增。GPT 的 terra_max 与 luna_max 第 1 行保留叶节点，DS flash_max 第 1、5 行分离写审。GLM review_high 第 3 行缺清单须补，界面复审正文第 32–34 行自带清单并保留缺图状态。W:32、86–88 区分职责和模型。T:49–62、200–202、438–448、548–557 与阶段、无代理及界面分工一致。W:28 的占位符由 install.sh:2114–2140 和 install.ps1:1185–1192 替换。 |
| R4 终态核对 | 独立核对 W1–W6、GLM 例子、T:409–493 和 W:52–72。原件无新增发现。候选稿补回环境、场景和其他配套检查，复核后重算字符。 |

工作流专项以约定的文档与契约接口为限，R2–R4 连续三个不同视角无新增确认项，核查到此收口。W1、W2、W4、W5 是文案澄清建议，W3 是判级取舍，W6 是测试缺口。没有执行修复，因此没有修复批或回归结论。其他专项按入口和关键引用抽查，未对每份参考文档逐句深挖。

### 已排除的误判

- W:12、16、48、54、76 不支持“小任务必须并行”或“只读即可免独立复审”。W:48 允许约定产物，W:14 明示仅界面设计的出口。没有证据说明非界面设计方案无法交付，可在 Promote 补一句说明。
- W:56–57、70 并未禁止为满足需求更新旧断言。验证证据可来自有针对性的测试或调用关系核查，不能由此推导出全量测试授权，见 [test-strategy 第 8–15 行](../../shared/skills/test-strategy/SKILL.md#L8)。
- 多组 GLM 匹配是现行规则的结果。单组选 b 不触发同样过滤，所选组缺键会报错，见 install.sh:990–1007、install.ps1:308–339。T:1475–1504 验证安装结果，不能证明运行时派发。W:30 也未承诺角色配置能强制隔离工具权限。

### 验证记录

Node.js v24.14.0 下运行以下定向检查，退出码 0，通过 14，失败 0，跳过 0，耗时 46.24 ms。另在内存把本机已装工作流的角色列表换回占位符，正文与仓库源一致。没有执行安装器、修改角色或更新 manifest。

```sh
node --test --test-name-pattern='^(standalone workflow skill|shared workflow skill|skill skeletons require|workflow |every review role|design proposal and review roles|glm preset keeps|ds preset keeps|terra write tiers)' tests/standalone_workflow_contract.test.mjs
```

其余文档与驱动分两组定向验证，退出码均为 0。第一组通过 3 项（108.25 ms），第二组通过 7 项（43.54 ms），均无失败或跳过。三组合计 24 项均通过。

```sh
node --test --test-name-pattern='^configure (accepts an AI-rewritten v4 block|warns but proceeds|still refuses the legacy)' tests/agent-toolchain-configure.test.mjs
node --test --test-name-pattern='^(project doc planner defines the SDD|document cleanup guidance|external-facing resources directory|direct ripgrep release examples|deep dive review defaults|test strategy skill references|security audit skill is guidance)' tests/project_doc_planner_contract.test.mjs tests/standalone_workflow_contract.test.mjs
```

另做两例隔离验证，以“报错后不留写入”为判断条件，一例符合，一例不符合，检查进程退出 1。样例均已清理，输入、错误和写入位置见[问题记录第三节](deep-dive-review-workflow-2026-12-12-issues.md#三其他六个技能)。未运行 Windows 驱动、远程命令、安装部署或 ZCode 真实派发。字符数衡量文本长度，不能换算成模型准确率、token、时延或费用。后续若采纳改写，建议逐组比较同一批任务的选角、停止条件、验收结论和证据完整性。
