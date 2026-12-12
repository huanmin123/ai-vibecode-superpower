# SSH 连接与认证规则

## 先确定连接参数

只使用用户指定的参数和客户端已有配置。参数齐备时给出一条可执行命令，保留原始错误。在 Windows 上用 PowerShell 7 调用 OpenSSH 见[跨系统操作示例](跨系统操作示例.md)。

- 只给主机别名时用 `ssh host-alias`，指定账号时用 `ssh user@host`。未指定的端口、密钥、代理、跳板和账号交给客户端解析。命令行参数优先于 [OpenSSH 配置](https://man.openbsd.org/ssh_config.5)，不要补默认端口 22。
- 选项写在目标前。只有用户指定相应参数时才添加下表选项，路径按本地 Shell 引用。

| 参数 | OpenSSH | Plink |
| --- | --- | --- |
| 端口 | `ssh -p 端口`，`scp` 和 `sftp` 用 `-P 端口` | `-P 端口` |
| 私钥 | `-i 密钥路径` | `-i 密钥路径`，先核对格式 |
| 跳板 | `-J user@jumphost:port`，未指定端口时省略 `:port` | `-proxycmd "plink -batch -nc %host:%port user@jumphost"`，跳板本身也须能非交互登录 |

## 避免等待交互

优先使用用户指定的密钥或已配置的认证方式。需要检查 OpenSSH 能否免交互执行时用 `ssh -o BatchMode=yes -o StrictHostKeyChecking=yes host-alias 远端命令`。检查失败时保留错误，不自动改用密码。禁止用 `echo y`、模拟键盘或等待人工确认来推进自动任务。

首次连接或主机密钥变化时，按用户的信任策略核对身份。[ssh-keyscan](https://man.openbsd.org/ssh-keyscan.1) 只能获取候选公钥，用 `ssh-keygen -lf 公钥文件` 算出的指纹仍须与可信渠道提供的值核对。

OpenSSH 按公钥核验时，确认实际主机名和端口对应的 `known_hosts` 条目使用已核实的密钥，自动连接加 `-o StrictHostKeyChecking=yes`。新增或替换条目须有写入授权。无法确认身份时停止并说明缺口。

用户只提供密码时，不在命令行、回复或日志中写出密码。

- **macOS/Linux**　已通过授权渠道设置 `SSHPASS` 时，用 `sshpass -e ssh -o StrictHostKeyChecking=yes user@host 远端命令`。不用 `sshpass -p`。缺少 `sshpass` 时说明无法自动输入密码。
- **Windows**　优先使用 Plink，不使用 `sshpass`。先用 `Get-Command plink.exe -All` 定位程序。Plink 不读取 OpenSSH 配置，切换前核对实际主机、端口和账号。已有获准使用的受限密码文件和核实过的指纹时，用 `plink.exe -batch -pwfile "密码文件路径" -hostkey "SHA256:已核实的指纹" user@host "远端命令"`。`-hostkey` 指定本次预期密钥，不自动缓存。`-pw` 会暴露命令行密码，见 [PuTTY 参数说明](https://the.earth.li/~sgtatham/putty/latest/htmldoc/Chapter3.html)。

缺少非交互凭据时说明限制。可提供原生 `ssh` 命令供用户手动登录，并注明密码提示会阻塞自动执行。用户也可选择配置密钥登录，不自动生成或推送密钥。

## Windows 缺少 Plink 时

先说明 Plink 是 PuTTY 的命令行工具。用户同意安装后，按顺序选第一个可用分支。

1. 优先用已有的 `winget`、`choco` 或 `scoop` 安装 PuTTY。winget 包 ID 为 `PuTTY.PuTTY`。
2. 没有包管理器时，从 [PuTTY 官方发布目录](https://the.earth.li/~sgtatham/putty/latest/)选择对应架构的 `plink.exe`，用 `Invoke-WebRequest -OutFile` 保存到 `$env:LOCALAPPDATA\Programs\PuTTY\plink.exe`。使用前以 `Get-FileHash -Algorithm SHA256` 核对同一版本 `sha256sums` 中对应架构的摘要。摘要不符时停止，无法取得可核对摘要时说明风险。

安装后用 `Get-Command plink.exe -All` 和 `plink.exe -V` 核对路径与版本。尚未加入 `PATH` 时用完整路径，持久修改用户 `PATH` 须在授权范围内。只有明确要求系统级安装且已确认管理员权限时，才可复制到 `C:\Windows\System32\`。
