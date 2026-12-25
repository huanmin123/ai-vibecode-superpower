# ai-vibecode-superpower

给 Codex 和 ZCode 安装一套共享的开发规范、协作角色和技能。使用时，在项目中说明目标、范围和验收条件即可。

| 任务 | 交付方式 |
| --- | --- |
| 查询、讨论、校对或纯格式整理 | 直接答复或整理 |
| 交给开发者独立执行的需求、设计或计划 | 结合项目取证；正常审核由两名评审员并行独立评审，实质分歧交独立裁决员定案，列出缺口和补齐办法 |
| 开发与修复 | 主代理说明分级依据。自动免审直接执行，触及强制底线直接正常审核，其余按推荐和可选项选一次，已指定不重问。各级都要验证和验收。常规实施后复审由复审者在授权内修复阻断问题，改后由另一代理独立验收 |
| 只做评审 | 保留原件，报告结论、证据和未验证项。发现阻塞问题时标明被审对象未通过 |

分工、交接和验收见 [`orchestrate-model-workflow`](shared/skills/orchestrate-model-workflow/SKILL.md)。发布或部署须有明确授权。

## 快速安装

在仓库根目录，按客户端和平台选择一条命令。Windows 使用 PowerShell 7，macOS 和 Linux 使用 `sh`。

- 两个客户端运行时都需要 `rg`（ripgrep）。安装器不检查这项依赖，可用 `rg --version` 核对，缺失时见[安装说明](shared/docs/system/rg.md)。
- 安装器会先备份再替换全局 `AGENTS.md`、`docs/` 和受管角色、技能。安装前请核对这些位置的自定义内容。安装失败时会尝试从本次备份恢复。
- 如仍使用本项目的旧版 Codex 插件，请先自行卸载。当前安装器不迁移或清理旧版插件、技能、缓存或状态。

### Codex

内置预设 `gpt` 可直接安装。安装器会写入 `config.toml`，已有文件会先备份再更新。安装前可查看 [Codex 配置模板](codex-global-config/config.toml)。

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

需要指定技能时，可以直接说“用 `deep-dive-review` 复审这个模块，只出报告”。

| 技能 | 适用场景 |
| --- | --- |
| [`agent-toolchain`](shared/skills/agent-toolchain/SKILL.md) | 接入、升级或维护 CodeGraph 和 RTK。接入后日常开发无需反复调用 |
| [`deep-dive-review`](shared/skills/deep-dive-review/SKILL.md) | 多轮核查已交付或即将交付的改动，默认只出报告，修复需明确授权 |
| [`project-doc-planner`](shared/skills/project-doc-planner/SKILL.md) | 规划项目文档结构，明确设计、计划与维护职责 |
| [`test-strategy`](shared/skills/test-strategy/SKILL.md) | 根据改动影响选择验证范围和测试方法 |
| [`security-audit`](shared/skills/security-audit/SKILL.md) | 在授权范围内审查源码、配置、供应链或运行环境，报告证据与覆盖情况 |

问题或建议可加入 QQ 群 `1105515344`。
