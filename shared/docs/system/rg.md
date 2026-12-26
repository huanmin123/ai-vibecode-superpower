# ripgrep 安装与排障

日常搜索缺少 `rg` 时可用已有检索工具。脚本明确依赖 `rg` 或用户要求安装时，先核实实际路径与版本。已有程序运行失败时保留原始错误，先查权限和 `PATH`，避免重复安装。

## 使用包管理器

安装和持久修改 `PATH` 须在授权范围内。缺少授权时说明受影响的步骤，仅暂停依赖该工具的操作。只选已有且适用的包管理器。安装失败即停，不能用后续命令的成功覆盖失败。

- Windows 可用 `winget.exe install BurntSushi.ripgrep.MSVC --exact`、`scoop install ripgrep` 或 `choco.exe install ripgrep`。原生程序返回后先检查 `$LASTEXITCODE`。
- macOS 使用 Homebrew 时执行 `brew install ripgrep && rg --version && command -v rg`。
- Linux 按[发行版](linux.md)选择软件源。例如已获授权的 Debian 或 Ubuntu 环境可用 `sudo apt-get update && sudo apt-get install -y ripgrep && rg --version && command -v rg`。

## 直接下载

没有适用包管理器时，按以下顺序核验[官方 Release](https://github.com/BurntSushi/ripgrep/releases/latest)。

1. 确认操作系统和架构，下载同一版本的压缩包和对应的 `.sha256` 文件。逐步检查退出码，解析版本前先确认请求成功。下载失败即停。
2. 在校验文件中按完整包名匹配 64 位十六进制 SHA-256 摘要。Windows 用 `Get-FileHash -LiteralPath $archive -Algorithm SHA256`，macOS 用 `shasum -a 256 "$archive"`，Linux 用 `sha256sum "$archive"` 或 `shasum -a 256 "$archive"`。
3. 校验工具不可用、摘要缺失、格式无效或不一致时停止。仅校验一致后才解压，将可执行文件安装到获准目录。用户级安装可选 Windows 的 `$env:LOCALAPPDATA\Programs\ripgrep\bin` 或 macOS/Linux 的 `$HOME/.local/bin`。

## 复验

Windows 用 PowerShell 核对实际解析的程序。

```powershell
$ErrorActionPreference = 'Stop'
$rgPath = @(Get-Command rg.exe -CommandType Application -ErrorAction Stop)[0].Source
& $rgPath --version
if ($LASTEXITCODE -ne 0) { throw "rg 版本检查失败，退出码 $LASTEXITCODE" }
$rgPath
```

macOS/Linux 用 `command -v rg && rg --version`。路径符合预期且版本命令成功才算可用。持久修改 `PATH` 后在新会话复验。
