# 私有层与项目资源参考

当项目需要规划 `.local/` 私有层、私有环境事实或交付流程时，使用本参考。只抽象目录结构、同步规则、安全边界和模板，不复制参考项目的真实域名、IP、账号、数据库名、密钥、连接串、业务命令或上线记录。

项目沿用其他私有目录名时，保持相同边界，并在 `AGENTS.md` 标明入口与读取范围。私密交付物按[安全规则](#安全规则)处理。

## `.local/` 私有层布局

`.local/` 整体从 Git 排除（推荐忽略规则 `/.local/`，新增子目录自动覆盖），内部全部是私有内容。`tmp/` 与 `project-resources/` 是固定成员；其余目录是按场景裁剪的候选，不为凑齐结构创建。

```text
.local/
├── tmp/                     # 固定：任务暂存与中间产物，随时可清空
├── project-resources/       # 固定：dev/test/prod 环境运行事实（结构见下节）
├── test-reports/            # 候选：与 docs/reports/ 报告互证的原始机器产物（JSON、log、profile）
├── document-archive/        # 候选：文档清理、重构、覆盖前的原文快照（可恢复材料）
├── recovery/                # 候选：高危变更前的回退与恢复材料
└── log/                     # 候选：本地运行与任务日志
```

- `tmp/` 在建立私有层时创建，不需要 README 和生命周期管理；只放可再生成或丢弃后不影响交付的产物（约定无唯一副本），可随时清空，怀疑含唯一副本时先移出再清空。
- 唯一副本、凭据、环境事实和需要与报告互证的材料不放 `tmp/`，按归属放入 `project-resources/` 或对应场景目录。
- 场景目录按项目实际使用场景取舍；保留时配一页 README 说明用途、保留期限和清空条件，格式遵循 [dir-readme-template.md](templates/dir-readme-template.md)。
- 场景目录与 `project-resources/` 子目录职责重叠时按归属裁决：运行与事故记录归环境分区的 `<env>/logs/`，`.local/log/` 只放不归属任何环境的本机与任务日志；发布备份与回滚材料随当次 `prod/releases/<版本>/` 归档，`.local/recovery/` 只放不属于任何 release 或环境目录的恢复材料。

## 推荐目录

在 `.local/project-resources/` 下只保留实际存在的环境与资源类别。仅需本地开发事实时可直接写一个 `dev/README.md`。环境入口使用 [env-readme-template.md](templates/env-readme-template.md)，资源子目录按下表职责与 [dir-readme-template.md](templates/dir-readme-template.md) 编写，具体操作使用 [operation-guide-template.md](templates/operation-guide-template.md)。

发布时按需使用[部署记录](templates/deploy-record-template.md)和[发布材料](templates/release-materials-template.md)。

## 文件职责

| 位置 | 职责 |
| --- | --- |
| `README.md` | 私有资源总入口、环境分区、安全规则、AGENTS 读取约定 |
| `dev/README.md` | 开发环境当前事实、默认 Agent 上下文、隔离边界 |
| `test/README.md` | 测试环境事实；无独立测试环境时声明复用 dev 和未来拆分条件 |
| `prod/README.md` | 生产事实入口、操作门禁、部署/运维/发版/回滚入口 |
| `env/README.md` | 当前有效 env 文件、加载方式、变量来源、禁止复制规则 |
| `accounts/README.md` | 账号文件索引、用途、交付记录；避免在 README 中堆叠明文密钥 |
| `database/README.md` | 数据库、缓存、队列、备份、恢复、离线迁移和禁止误连边界 |
| `deploy/README.md` | 真实服务器、域名、路径、反代、守护进程、上线步骤和检查清单 |
| `logs/README.md` | 上线记录、事故日志和索引 |
| `issues/README.md` | 当前环境已知问题、影响、状态和关联文档 |
| `runbooks/README.md` | 常用运维命令、回滚、恢复、证书、排障 SOP |
| `releases/README.md` | 版本目录命名、当前版本指针、产物、校验和、回滚材料 |

## README 最小大纲

按[环境模板](templates/env-readme-template.md)说明用途、有效文件、使用入口、隔离边界和维护责任。dev/test 不得连接生产库或复用生产密钥。prod 访问须核对授权范围，生产高影响操作须有覆盖环境、目标、范围和副作用的明确授权，已覆盖时不重复询问。

`prod/README.md` 还应说明以下事项。

- 发布可用的恢复机制及何时需要额外备份。
- 每次发布创建 `releases/YYYY-MM-DD_NNN/`，保留 `release.md`、`checksums.txt`、`rollback.md`。
- 涉及旧数据保留时，引用项目既有迁移契约，保留在线迁移义务。没有既有契约且任务要求迁移时，按[开发规范](development-standards.md)说明离线步骤。

## 环境加载与交付

复用项目已有命令，在私有入口标明实际环境、脚本和记录位置。默认加载 dev。test 复用 dev 时在现有环境 README 和已有的加载脚本中写清映射。生产变更须显式指定目标、核对授权并记录结果。文档任务不授权创建部署工具或操作环境。

加载前的隔离检查和输出脱敏见[开发规范](development-standards.md#环境资源与上下文规范)。预检、发布验证、回滚和无人值守边界见[交付规范](development-standards.md#ai-交付流水线规范)。

## 公开文档同步规则

仅变更生产拓扑、数据库、缓存、队列或 namespace 等私有事实时，只更新对应环境的私有资源及受影响的脚本、runbook。发布、回滚与事故证据随环境归档。版本变更时按实际结果同步发布记录和当前版本指针。

通用规则或模板变化时才更新公开文档，按[维护矩阵](doc-architecture.md#维护矩阵)同步受影响的说明、脱敏示例和入口。真实值始终留在私有层。

## 安全规则

- `.local/` 整目录被 `.gitignore` 忽略（推荐规则 `/.local/`，新增子目录自动覆盖）；所有真实 env、账号、数据库备份、release 私有包必须位于其中或同等私有位置。
- 同时核对私有路径被忽略且未被 Git 跟踪；忽略规则不改变已跟踪文件。发现已提交秘密时报告位置和影响而不回显值，停止扩散；取消跟踪、历史处理与凭据轮换按各自授权执行。
- Git 忽略只防止无意纳入版本控制，不能证明访问权限安全。自动保存密码、token、密钥等私密交付物前，先确定允许访问的主体，默认为当前用户；仅在用户显式授权的共享范围内允许其他主体访问。
- 写入前核对已有目标文件及其父路径的所有权、权限和有效 ACL，包含继承的授权及符号链接实际指向；综合判断其他主体能否遍历、读取或修改目标，确认访问范围不超出授权。对新文件，在可信父目录内创建时以原子方式设置受限权限，并在写入明文前验证实际有效访问权限；不得先以宽松权限创建再收紧。已有文件也必须在写入前通过同样的有效访问检查，不能只检查新文件的创建模式。
- 检查失败或无法确认时停止，不将明文写入不安全的位置，包括临时文件、日志和索引；保留未完成状态并报告缺失条件，不回显秘密。安全条件满足后按归属保存并同步 README 索引；无对应环境分区时在 `project-resources/` 按用途命名并登记。项目已有密钥管理器时可只登记引用；后续任务复用已有资源，不要求用户重复提供。已有授权覆盖保存和共享范围时不重复请求授权。
- 公开 `docs/`、`AGENTS.md`、提交信息、PR 描述、聊天记录和发布包说明不写明文密钥或连接串。
- README 可以写文件路径、用途、生成时间、交付对象和脱敏示例；真实值放在私有 env、`.txt`、密钥管理系统或服务器本机文件。
- 生产发布包不应包含 `.local/`、`.env`、数据库文件、日志、账号文件或真实备份。
- 如果 AI 需要读取私有资源，只在当前任务需要的环境范围内读取；输出时只总结结构和状态，不回显秘密值。

## AGENTS.md 应包含

根目录 `AGENTS.md` 的章节结构与应包含内容统一见 [root-agents-template.md](root-agents-template.md)，不在此重复维护。
