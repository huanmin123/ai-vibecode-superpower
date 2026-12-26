# ai-vibecode-superpower

给 Codex 和 ZCode 安装一套共享的开发规范、协作角色和技能。使用时，在项目中说明目标、范围和验收条件即可。

| 任务 | 交付方式 |
| --- | --- |
| 查询、讨论、校对或纯格式整理 | 直接答复或整理 |
| 交给开发者独立执行的需求、设计或计划 | 结合项目证据写清目标、约束和验收条件，关键取舍直接向你确认 |
| 开发与修复 | 核对需求与授权，实施、自检、验证后交付 |
| 明确要求复审代码或产物 | 按指定范围报告结论、证据和未验证项，默认不改原件、不自动复评 |

分工、交接和验收见 [`orchestrate-model-workflow`](shared/skills/orchestrate-model-workflow/SKILL.md)。发布或部署须有明确授权。

## 快速安装

在仓库根目录，按客户端和平台选择一条命令。Windows 使用 PowerShell 7，macOS 和 Linux 使用 `sh`。

- 日常文本搜索优先用 `rg`（ripgrep），也可使用已有工具。`agent-toolchain` 的 POSIX 脚本执行 `configure` 时需要 `rg`，缺失时见[安装说明](shared/docs/system/rg.md)。
- 安装器会先备份再替换全局 `AGENTS.md`、`docs/` 和受管角色、技能。安装前请核对这些位置的自定义内容。安装失败时会尝试从本次备份恢复。
- 如仍使用本项目的旧版 Codex 插件，请先自行卸载。当前安装器不迁移或清理旧版插件、技能、缓存或状态。
- 旧版 `review` 已更名为 `implementation-review`。升级后若仍看到旧入口，确认 `skills/review/` 来自本项目并保留自定义内容后，可将该目录移到 `skills/` 之外。

### Codex

内置预设 `gpt` 可直接安装。完整安装会先备份已有的 `config.toml`，再按[配置模板](codex-global-config/config.toml)和 [provider 设置](codex-global-config/model-provider-settings.toml)更新模型、沙箱、审批、并发和重试等设置。

**只更新规范、文档、角色和技能**时，在下方命令末尾加上 Windows 的 `-SkipConfig` 或 macOS / Linux 的 `--skip-config`，保留本机 `config.toml` 原样。

| 平台 | 命令 |
| --- | --- |
| Windows | `& .\install.ps1 -Client codex -Preset gpt` |
| macOS / Linux | `sh ./install.sh codex gpt` |

### ZCode

先在本机创建或更新绑定文件。用 ZCode Picker 中的实际 `providerId/modelId` 替换示例值。推荐预设 `glm` 需要 `glm_flash` 和 `glm_main`，选 `ds` 只需 `ds_flash`。缺少所需键会导致安装失败，其他键可省略。

- Windows 使用 `%USERPROFILE%\.ai-vibecode-superpower\model-bindings.toml`
- macOS / Linux 使用 `~/.ai-vibecode-superpower/model-bindings.toml`

```toml
[zcode]
glm_flash = "<your-glm-plan>/GLM-5.3-Flash"
glm_main  = "<your-glm-plan>/GLM-5.4"
ds_flash  = "<your-deepseek-provider>/<your-deepseek-model>"
```

| 预设 | Windows | macOS / Linux |
| --- | --- | --- |
| `glm` | `& .\install.ps1 -Client zcode -Preset glm` | `sh ./install.sh zcode glm` |
| `ds` | `& .\install.ps1 -Client zcode -Preset ds` | `sh ./install.sh zcode ds` |

使用[多组 provider](shared/roles/README.md#多-provider-变体)时，重装会备份并移除本次未选中的受管角色。与受管文件不同名的自建角色和技能不受影响。

### 交互安装与自定义预设

在交互终端运行 `& .\install.ps1` 或 `sh ./install.sh`，按提示选择预设来源、客户端和预设。只指定客户端也可交互选择预设。非交互运行时请用上面的完整命令，指定客户端却省略预设会报 `No preset specified`。

外部预设、自定义目录和参数示例见[角色规范](shared/roles/README.md#安装器集成)。安装器源码见 [Windows](install.ps1) 和 [macOS / Linux](install.sh)。

### 确认安装生效

1. 核对安装输出中的目标目录、预设名和生成的角色数量。如果输出了 `Backup directory`，请记下备份位置。
2. 完全退出并重启 Codex Desktop、Codex CLI 或 ZCode，在新会话中使用技能。安装时不必先退出应用。
3. 如果 Codex 配置没有生效，对照上方配置文件检查本机 `config.toml`。安装时运行中的应用或 CC-Switch 可能覆盖设置。ZCode 用户可检查目标目录下的 `agents/` 和 `skills/`。

## 可选能力

写计划或开发时不会自动审核需求。需要时可以直接说“审核一下这个开发计划，看看哪里可以简化”。已完成的改动可以说“复审这次改动，只列问题，不改文件”。需要快速安全检查时，可以说“对这次改动做快速安全审计”。

| 技能 | 适用场景 |
| --- | --- |
| [`agent-toolchain`](shared/skills/agent-toolchain/SKILL.md) | 接入、升级或维护 CodeGraph 和 RTK。接入后日常开发无需反复调用 |
| [`requirements-review`](shared/skills/requirements-review/SKILL.md) | 审核开发需求、技术方案或实施计划。默认只读，可明确要求深度审核或直接完善文档 |
| [`implementation-review`](shared/skills/implementation-review/SKILL.md) | 复审已实施的代码或产物，包括上线前复审，默认只出报告 |
| [`deep-dive-review`](shared/skills/deep-dive-review/SKILL.md) | 多轮深挖会维护台账并反复验证，默认只出报告。可指定时间或轮数上限，修复需明确授权 |
| [`project-doc-planner`](shared/skills/project-doc-planner/SKILL.md) | 规划项目文档结构，明确设计、计划与维护职责 |
| [`test-strategy`](shared/skills/test-strategy/SKILL.md) | 根据改动影响选择验证范围和测试方法 |
| [`security-audit`](shared/skills/security-audit/SKILL.md) | 在授权范围内审查源码、配置、供应链或运行环境，报告证据与覆盖情况 |

问题或建议可加入 QQ 群 `1105515344`。
