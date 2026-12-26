# SSH 与文件传输

## 连接与认证

- 只使用用户指定的参数和已有配置。给出别名时沿用别名。未指定的账号、端口、私钥、代理和跳板交给客户端解析，不能补默认端口 22 覆盖 [OpenSSH 配置](https://man.openbsd.org/ssh_config.5)。
- 选项放在目标前。指定端口时 `ssh` 用 `-p`，`scp`、`sftp` 和 Plink 用 `-P`。OpenSSH 私钥用 `-i`，跳板用 `-J`。
- 首次连接或主机密钥变化时，按用户的信任策略从可信渠道核对实际主机、端口和指纹。`ssh-keyscan` 只能取得候选公钥。身份不明时停止，写入或替换 `known_hosts` 条目须获授权。
- OpenSSH 自动连接启用 `StrictHostKeyChecking=yes`。使用已配置密钥时加 `BatchMode=yes` 避免等待交互。失败时保留错误，不自动改用密码，也不用模拟输入确认主机密钥。
- 按远端实际使用的操作系统和 Shell 构造命令。复杂逻辑用已授权的脚本或项目入口，避免多层转义。

## 仅有密码时

密码不得出现在命令行、回复或日志中。缺少非交互凭据时说明限制，不自动生成或推送密钥。

- macOS/Linux 已通过授权渠道设置 `SSHPASS` 时，可用 `sshpass -e ssh -o StrictHostKeyChecking=yes user@host 远端命令`，不用 `sshpass -p`。
- Windows 使用 Plink 前核对实际主机、端口、账号和密钥格式，它不读取 OpenSSH 配置。已有获准使用的受限密码文件和核实过的指纹时，用 `plink.exe -batch -pwfile "密码文件路径" -hostkey "SHA256:已核实的指纹" user@host "远端命令"`。不用 `-pw`。
- 缺少 Plink 时，经用户同意用已有包管理器安装 PuTTY，或从[官方目录](https://the.earth.li/~sgtatham/putty/latest/)下载匹配架构的程序到用户目录，使用前核对同版本 `sha256sums`。无法验证或摘要不符时停止。用 `Get-Command plink.exe -All` 和 `plink.exe -V` 复验。未加入 `PATH` 时用完整路径，不擅自写入系统目录。

## Windows 跨系统示例

以下示例从本地 [PowerShell 7](windows.md) 连接远端 [Linux](linux.md) 或 [macOS](macos.md) 的 POSIX Shell。替换目标，用已核实的主机密钥和现有密钥认证。仅在用户指定端口时将 `$null` 改为端口号。公共参数与所选操作在同一次调用中执行。

```powershell
$ErrorActionPreference = 'Stop'
$target = 'host-alias'
$port = $null
$commonOptions = @('-o', 'StrictHostKeyChecking=yes', '-o', 'BatchMode=yes')
$sshOptions = $commonOptions + @('-o', 'ConnectTimeout=10')
$scpOptions = $commonOptions
if ($null -ne $port) {
  $sshOptions += @('-p', "$port")
  $scpOptions += @('-P', "$port")
}
```

核对远端环境时，用单引号保留远端变量。

```powershell
$sshPath = @(Get-Command ssh.exe -CommandType Application -ErrorAction Stop)[0].Source
& $sshPath @sshOptions '--' $target 'uname -srm && printf "%s\n" "$SHELL" "$0"'
if ($LASTEXITCODE -ne 0) { throw "SSH 检查失败，退出码 $LASTEXITCODE" }
```

上传前确认写入授权、目标目录和同名文件处理方式，替换示例路径。完成后核对目标文件大小或摘要。

```powershell
$scpPath = @(Get-Command scp.exe -CommandType Application -ErrorAction Stop)[0].Source
$localFile = (Resolve-Path -LiteralPath 'D:\build\package.zip').Path
& $scpPath @scpOptions '--' $localFile "${target}:/tmp/package.zip"
if ($LASTEXITCODE -ne 0) { throw "SCP 上传失败，退出码 $LASTEXITCODE" }
```
