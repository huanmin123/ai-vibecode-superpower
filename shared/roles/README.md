# 角色预设与翻译器规范

在[预设目录](presets/)维护角色定义。安装器读取目标宿主的小节，为 ZCode 生成 Markdown agent，为 Codex 生成 TOML role。重装会替换受管角色文件，需长期保留的改动请写入预设。

## 目标与非目标

内置和外部预设共用一套 schema。可以复制预设或从头编写，新增模型方案无需改安装器。两个宿主可以共用角色正文，机器相关的模型 ID 放在[本地绑定文件](#本地模型绑定)。

角色集合在安装时确定。安装器检查声明和绑定格式；ZCode 在显式绑定缺失时只按预设声明的 modelId 匹配本机配置，不调用 provider、不验证模型是否可用；Codex 不读取本机模型配置。也不在运行时增删角色。

## 预设目录结构

每个预设目录都包含安装所需的角色正文，可以单独复制到外部预设目录修改。本机模型绑定由安装环境提供。

```
shared/roles/presets/<preset-name>/
  preset.toml        # 元数据 + 按宿主分节的角色绑定（不含正文）
  roles/<id>.md      # 每个角色的正文，id 与角色块对应
```

正文不含 frontmatter，可用 `{{role:<id>}}` [引用其他角色](#互引解析)。默认读取 `roles/<id>.md`，角色块的 `body` 可指定相对 `roles/` 的其他文件。两个宿主小节可用同一 `id` 共用默认正文。

共享正文只在 [bodies/](bodies/) 编辑。[更新 manifest](#manifest) 时，安装器用其中的同名文件覆盖 [targets.txt](bodies/targets.txt) 所列的 `presets/` 相对路径，再更新校验值。外部预设直接编辑自己的正文。

## preset.toml schema

```toml
description = "ZCode 单角色示例，绑定 GLM-5.3-Flash。"

[zcode]
# 宿主角色默认 model；local:<key> 在安装时解析。
model = "local:glm_flash"

# 可选：显式绑定缺失时，按 modelId 从 ZCode 本机配置自动匹配。
# 键须被 [zcode] 的 local:<key> 引用；值为 modelId，或按优先顺序尝试的 modelId 列表。
[zcode.bindings]
glm_flash = "GLM-5.3-Flash"

[[zcode.role]]
# id 在当前宿主小节内唯一，对应 roles/flash_low.md，并用于角色互引。
id = "flash_low"
# 完整角色名会作为安装后的 md 文件名基底或 toml role name。
name = "glm_5.3_flash_low"
# 保持为单行描述。
description = "只读常规取证与实施后预审。"
# basic、deep、max 映射为宿主档位。也可用下方对应宿主的原生字段替代 effort，不能同时设置。
effort = "basic"
# ZCode 原生档位字段示例，使用时注释或删除上面的 effort。
# thoughtLevel = "low"
# true 表示只读角色。
readonly = true
# 可选：覆盖宿主默认 model。
# model = "local:glm_main"
# 可选：正文文件，缺省为 roles/<id>.md。
# body = "flash_low.md"
# 可选：仅 ZCode 消费，缺省按翻译规则推导。
# color = "cyan"
# 可选：仅 ZCode 消费，须保持 readonly = true。
# tools = ["Read", "Bash"]
# 可选：仅 Codex 消费。
# sandbox_mode = "read-only"
# 可选：写入 SKILL.md 角色清单的描述，缺省使用 description。
# skill_desc = "常规跨文件取证与预审，只读。"
```

### 字段规则

- 顶层和每个角色都须提供 `description`。安装菜单显示顶层描述。至少声明一个宿主小节 `[zcode]` 或 `[codex]`，安装时只翻译目标小节。
- 先取角色块的 `model`，未指定时用宿主小节的默认值。两者都缺失时报错。具体值原样写入，须非空。
- `local:` 是保留前缀。以它开头的值一律按[本地绑定](#本地模型绑定)解析，`<key>` 须匹配 `^[A-Za-z][A-Za-z0-9_-]*$`。
- 可选的 `[zcode.bindings]` 仅用于 ZCode 自动匹配：键须被 `[zcode]` 中的某个 `local:<key>` 引用，每个键映射到一个 `modelId` 或非空 `modelId` 列表；重复键、空列表、空目标或非字符串目标报错。列表按顺序尝试，前一目标无匹配才尝试下一目标；匹配整个 `modelId`，不区分 ASCII 大小写。Codex 不支持自动匹配。
- 同一宿主小节内，`id` 和 `name` 均必填且各自唯一。`id` 匹配 `^[A-Za-z0-9][A-Za-z0-9_-]*$`，`name` 匹配 `^[A-Za-z0-9][A-Za-z0-9._-]*$`。推荐按 `模型_版本_类型_思考档` 命名，如 `glm_5.3_flash_low`。仅[多组安装](#多-provider-变体)会追加后缀。
- `effort`（`basic`、`deep`、`max`）和目标宿主原生档位字段（ZCode 的 `thoughtLevel`、Codex 的 `model_reasoning_effort`）必须且只能提供一个。
- `readonly` 为布尔值，默认 `true`，表明角色负有只读职责。设为 `false` 时继承宿主工具，写入范围由角色正文约束。实际隔离能力见[翻译规则](#翻译规则)。
- ZCode 的 `tools` 只能用于只读角色，必须是数组，如 `["Read", "Bash"]`。标量或为可写角色指定该字段都会报错。

## 本地模型绑定

ZCode 中的模型值取自本机 Picker。只在所选宿主实际引用 `local:<key>` 时读取以下文件，内置和外部预设均适用。绑定文件是可选覆盖：文件缺失或缺少所需键时，ZCode 按预设的 `[zcode.bindings]` 自动匹配；Codex 仍要求文件提供全部键。

- macOS / Linux 使用 `~/.ai-vibecode-superpower/model-bindings.toml`
- Windows 使用 `%USERPROFILE%\.ai-vibecode-superpower\model-bindings.toml`

文件支持 `[zcode]`、`[codex]` 小节、双引号字符串值、整行 `#` 注释和空行。两个小节都检查结构，重复小节或同一小节内重复键报错。只用目标宿主的小节解析模型。

```toml
[zcode]
ds_flash   = "<provider-a>/<your-deepseek-model>"
# 可选：第二个 provider 的同模型变体
ds_flash_b = "<provider-b>/<your-deepseek-model>"
glm_flash  = "<your-glm-plan>/GLM-5.3-Flash"
glm_main   = "<your-glm-plan>/GLM-5.4"
```

1. **显式键优先。** 绑定文件中存在同名键 `<key>` 时直接采用；即使自动匹配也能命中其他 provider，显式值仍优先。缺失的键进入 ZCode 自动匹配；自动匹配后仍缺失的键一次汇总报错。
2. **再查选中的值。** 绑定值须非空，不得以 `local:` 开头或包含控制字符。ZCode 还要求 `providerId/modelId`，按第一个 `/` 分隔，两部分均非空且不含空白，须替换安装示例里的占位符。自动解析得到的值同样按此校验。未使用的值不做模型格式校验。
3. **修改后重装。** 账号、套餐、provider 或模型 ID 变化时，更新本机绑定或 ZCode 配置后重跑安装即可。绑定文件由用户维护，安装器不会改写；自动解析结果只用于本次安装，不写回文件。绑定文件不提交、不参与 manifest 校验。

多组安装会把绑定值写入角色描述和工作流清单。清单还会在模型标注前写明所选组，例如 `（group: b）（model: provider-b/GLM-5.4）`。避免在值中使用 `{{` 或 `<ZCODE_HOME>`、`<CODEX_HOME>`、`<GLOBAL_HOME>`、`$(ZCODE_HOME)` 等占位符，以免渲染时被拒绝或改写。

### 自动匹配（ZCode）

只在 ZCode 预设引用了 `local:<key>`，且绑定文件未提供该键时执行。按预设 `[zcode.bindings]` 的目标顺序匹配本机配置：

- 先查 `<ZCODE_HOME>/v2/provider_config.json`：读取 `config.providerConfigRules.providerRules[]` 中每个 provider 的 `config.modelOrder`，其后 `config.personalModelIds`；规则未列出任何模型时，回退 `config.modelConfigRules.providerModelRules[]` 中同 `providerId` 且未禁用的模型。
- 上述来源无匹配时再查 `<ZCODE_HOME>/v2/config.json` 的 `provider.<providerId>.models.<modelId>`，跳过 `enabled = false` 或带 `systemDisabledReason` 的 provider。
- 每个目标命中多个候选时去重列出。唯一候选直接采用，并在安装输出中打印 `Auto-resolved model bindings:`；多个候选时，交互终端列出编号并要求选择（空输入取消），非交互报错并列出候选及设置显式绑定的文件路径；没有匹配时汇总未解析的键和目标 modelId。
- 在同一来源内，目标按 `[zcode.bindings]` 顺序逐个尝试，命中即停止；该来源无匹配时才查下一个来源。配置文件无法解析时直接报错，不改用猜测。自动匹配只填充缺失的精确键，不生成 `_<label>` 变体组，也不验证模型是否可用。

`<ZCODE_HOME>` 默认是 `~/.zcode`（Windows 为 `%USERPROFILE%\.zcode`），可由环境变量覆盖。

### 多 provider 变体

只有 ZCode 展开变体。精确键 `<key>` 属于 `default` 组，后缀键 `<key>_<label>` 声明额外组。上例中的 `ds_flash_b` 给 `ds` 预设增加了 b 组。切换已安装的组无需重装。

**如何选择**

- 用 `--variants`（PowerShell 用 `-Variants`）指定组名或菜单编号，多个值用逗号或空格分隔并作为一个参数传入。组名优先于编号。未知组报错，`all` 不能与其他选择混用。
- 省略参数且检测到后缀组时，交互终端列出各组及绑定值，空输入选全部。非交互默认选全部。Codex 只使用精确键，参数仅接受 `all` 或 `default`。
- 例如，运行 `sh ./install.sh zcode ds --variants b` 只选 b 组。运行 `& .\install.ps1 -Client zcode -Preset ds -Variants 'default,b'` 同时选默认组和 b 组。

**如何校验**

`label` 须匹配 `^[a-z0-9][a-z0-9_-]*$`，保留名 `default`、`all` 不可用。安装器只枚举文件中显式声明的组。当前预设显式引用的精确键优先。在多个预设间共用文件时，避免让不同逻辑键互为前缀，如 `glm` 和 `glm_flash`，否则其他预设的键可能被识别为后缀组。

每个选中组都须覆盖预设引用的全部逻辑键。同一逻辑键的绑定值只在选中组之间查重，完全相同则报错。未选中的后缀组仍检查文件结构和标签格式。

多组安装时，若某个选中组的 `local:` 绑定来自不同 `providerId`，安装器会逐组警告并继续安装。[运行时路由](#运行时路由约定)禁止跨 provider 派发分组角色，当前会话可能无法使用同组的部分角色。建议统一组内的 `providerId`，或只安装该组。

| 选择 | 对每个逻辑键取值并校验 | `local:` 角色的 `name` 和 `id` | 模型标注 |
| --- | --- | --- | --- |
| `default` | `<key>` | 原名 | 无 |
| `b` | `<key>_b`，仍须存在 `<key>` | 原名 | 无 |
| `default,b` | `<key>` 与 `<key>_b` | 默认组原名，b 组加 `_b` | 两组都有 |
| `b,c` | `<key>_b` 与 `<key>_c`，仍须存在 `<key>` | 分别加 `_b`、`_c` | 两组都有 |

单组选用原名。多组时只生成选中组，各后缀组在原名后追加 `_<label>`。固定具体模型的角色只生成一份，保留原名、不加标注。另见[互引解析](#互引解析)、[运行时路由](#运行时路由约定)和[重装清理](#安装器集成)。

## 翻译规则

安装器先解析绑定、展开所选变体并处理互引，再将解析后的 `model` 原样写入宿主文件。两个宿主都把 `effort` 的 `basic`、`deep`、`max` 分别映射为 `low`、`high`、`max`。直接填写宿主原生档位时跳过映射。

### ZCode md agent（安装到 `<ZCODE_HOME>/agents/<name>.md`，顶层平铺）

```markdown
---
name: <name>
description: "<description>"
model: "<model>"
thoughtLevel: <effort 映射>
color: <color>
tools: [Read, Bash, WebFetch, WebSearch, TodoWrite]   # 仅 readonly = true 时生成
---

<正文，互引已解析>
```

- 省略 `color` 时，可写角色用 `green`，只读角色在 `max` 档用 `orange`，其余用 `cyan`。
- `readonly = false` 时不生成 `tools` 行（继承宿主默认全工具）。

### Codex toml role（安装到 `<CODEX_HOME>/agents/ai-vibecode-superpower/<name>.toml`）

```toml
name = "<name>"
description = "<description>"
developer_instructions = """
<正文，互引已解析>
"""
model = "<model>"
model_reasoning_effort = "<effort 映射>"
sandbox_mode = "<readonly 推导或显式值>"
```

- `sandbox_mode` 缺省规则：`readonly = true` → `read-only`；`readonly = false` → `danger-full-access`。当前 Codex 的 custom agent 配置不会用该字段覆盖父会话的 `sandbox_mode` 或 `approval_policy`，因此生成此字段本身不能建立角色级只读沙箱；实际权限由宿主支持的权限边界决定。需要强制隔离时，应采用并验证当前宿主实际支持的权限设置，详见 [Codex 子代理权限说明](https://learn.chatgpt.com/docs/agent-configuration/subagents#custom-agent-file-schema)。
- `tools`、`color` 在 Codex 侧无对应字段，被忽略。角色正文表达职责要求；这些文本要求不构成工具层的写入隔离。

### 互引解析

正文中的 `{{role:<id>}}` 替换为当前宿主小节内目标角色的 `name`。引用不存在的 `id` 会报错。

多组安装时，变体之间引用同组角色。引用固定模型角色时使用其原名。固定模型角色按原始 `id` 引用变体角色时，必须选中 `default`，否则安装报错。单独选一个后缀组时全部保留原名，不受这一限制。

### 降级与警告

- 字段被目标宿主忽略（如 Codex 忽略 `tools`）时，安装器在报告中列出，不静默丢弃。
- 除上述显式规则外，翻译器不做任何值变换；解析失败、字段缺失、格式非法一律报错终止安装。

### SKILL.md 渲染

[工作流源文件](../skills/orchestrate-model-workflow/SKILL.md)保留 `<!-- preset-roles -->`。安装器仅在安装副本中替换该标记，每个实际生成的角色占一行。描述优先采用 `skill_desc`，省略时用 `description`。

```markdown
- `<name>`：<描述>
```

[需标注的角色](#多-provider-变体)在角色 `description` 和清单行末尾都追加 `（model: <providerId>/<modelId>）`。

## 安装器集成

交互终端无参数运行时，依次选择来源、客户端和预设。菜单只列出支持该客户端的预设，可输入编号、名称或自定义目录。内置推荐项为 Codex 的 `gpt` 和 ZCode 的 `glm`。非交互调用须写明客户端和预设，否则分别报 `No client specified` 或 `No preset specified`。

| 来源 | Windows（PowerShell 7） | macOS / Linux |
| --- | --- | --- |
| 内置预设 | `& .\install.ps1 -Client zcode -Preset glm` | `sh ./install.sh zcode glm` |
| 外部预设 | `& .\install.ps1 -Client zcode -Preset zcode-ds -External` | `sh ./install.sh zcode --external zcode-ds` |
| 指定目录 | `& .\install.ps1 -Client zcode -Preset D:\my-presets\deepseek` | `sh ./install.sh zcode ./my-presets/deepseek` |

Codex 顶层 `model_provider` 未设置或为 `openai` 时，内置 OpenAI 沿用客户端默认值，安装器不为它写入重试和超时设置。已有自定义 API 提供商表按[配置模板](../../codex-global-config/model-provider-settings.toml)更新，请求和流式重试上限均为 100 次。仅当指定了其他提供商且没有任何自定义提供商表时，才提示已跳过这些设置。

Codex 使用 `-SkipConfig` 或 `--skip-config` 时，`config.toml` 不参与安装和备份，原先不存在时也不创建。其他安装目标照常更新。

外部来源使用 `~/.ai-vibecode-superpower/presets/`。目录不存在时会创建并打印路径。交互选择时若没有可用预设，安装器会给出复制内置预设的示例命令并退出。

仅内置预设目录内的预设执行 [manifest 校验](#manifest)，包括直接指定目录的情况。外部预设跳过这一步。所有预设都必须含目标宿主小节，并通过角色名、模型等结构检查。渲染前解析[本地绑定](#本地模型绑定)和[选中的组](#多-provider-变体)，生成后按实际角色文件数校验。

重装时，ZCode 根据 `agents/.ai-vibecode-superpower.managed` 把本次不再生成的受管角色备份到 `backups/` 后移除，包括未选中的变体。清单外与本次生成文件不同名的自建角色保留。Codex 整体替换受管角色子目录。

### Manifest

- `shared/roles/presets.sha256` 记录全部预设**源文件**（preset.toml 与 roles/*.md）的规范化 SHA-256，静态提交进仓库，安装前校验一次；翻译产物不再做 hash 校验（产物是本机生成的编译物），改为结构校验：ZCode 校验 frontmatter 完整性、必填键与 `name == 文件名`；Codex 校验 6 个必填键各恰好出现一次。provider 变体是翻译产物，不进入 manifest。
- 修改共享正文、同步目标或内置预设后，在仓库根目录执行 `& .\install.ps1 -UpdateRoleManifest` 或 `sh ./install.sh --update-role-manifest`，将更新后的预设正文和 `presets.sha256` 一起提交。

## 内置预设

| 预设 | 目标宿主 | 单组角色数 | 模型与职责 |
| --- | --- | ---: | --- |
| [`gpt`](presets/gpt/preset.toml) | Codex | 10 | Sol 搜索取证、Astra 写入各用 low、medium、high 三档。Astra 另设一个复审修复角色和三个只读审核角色。无需本地绑定 |
| [`glm`](presets/glm/preset.toml) | ZCode | 7 | GLM-5.3-Flash 承担取证、预审和写入。常规写入默认 high，复杂或受保护写入使用 max。GLM-5.4 承担复审与修复、独立验收 |
| [`ds`](presets/ds/preset.toml) | ZCode | 7 | 共用 `ds_flash`。取证与预审、写入、只读复审各两档，另设一个复审修复角色。常规写入和复审默认 high，复杂写入、深度复审和终审使用 max |

每个内置预设只含表中宿主小节。新增模型方案时添加 `presets/<name>/` 并[更新 manifest](#manifest)，在预设描述中列出所需绑定键，需要 ZCode 自动匹配时同时声明 `[zcode.bindings]`。若只增加同一逻辑模型的 provider，按[变体规则](#多-provider-变体)更新本地绑定即可。

内置 ZCode 预设的自动匹配目标：`glm` 的 `glm_flash` 匹配 `GLM-5.3-Flash`，`glm_main` 依次尝试 `GLM-5.4`、`GLM-5.3`；`ds` 的 `ds_flash` 匹配 `deepseek-v4.1-flash`。显式绑定优先于这些目标。

ZCode 内置只读角色可运行只读检索命令，写入和复审修复角色继承宿主工具。Codex 的只读角色声明 `read-only`。实际权限取决于宿主，见[翻译规则](#翻译规则)。

## 运行时路由约定

派发时按工作流的[角色选择](../skills/orchestrate-model-workflow/SKILL.md#角色选择)核对已安装的清单和角色文件。取证和预审只能提供证据。正式复审、终审分别核对职责、独立性和实际覆盖版本，见[交付要求](../skills/implementation-review/SKILL.md#复评与交付)。

例如，多组安装 `glm` 时，若会话的完整模型标识只匹配 b 组，且该组的 Flash 和 Main 归属同一 `providerId`，则两种会话都能用 b 组的 Flash 取证、实施，用 b 组的 Main 评审。组名不能证明 provider 身份。不同逻辑键可能使同一完整标识出现在多个组，这时不能自动选组。只安装 b 组时没有标注，仍按职责选择。

## 迁移

- 旧目录 `zcode-global-config/agents/ai-vibecode-superpower/`、`codex-global-config/agents/ai-vibecode-superpower/` 及其 `.sha256` manifest 删除；预设是唯一事实源。
- 已安装用户重新运行安装器即获得新机制；安装器负责备份与回滚（沿用既有 targets 机制）。
