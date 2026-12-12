# ripgrep 安装

只在确认 `rg` 缺失或不可执行时使用本页。先看通用说明，再选当前平台。

- **预检**　Windows 用 `Get-Command rg.exe -CommandType Application`，macOS/Linux 用 `command -v rg`。找到路径后若运行报错，先保留原始错误并诊断，不直接安装另一个副本。
- **安装**　在授权范围内修改系统包、用户目录或持久化 `PATH`。未获授权时只报告缺失和影响。优先用已有包管理器。
- **直接下载**　按架构选择[官方 Release](https://github.com/BurntSushi/ripgrep/releases/latest)，解压前验证上游提供的可信摘要或签名。上游未提供时记录仅靠 HTTPS 下载的完整性风险。下列脚本依赖 `.sha256` 文件，获取或校验失败即停止。
- **复验**　确认 `rg --version` 成功并核对实际解析路径。macOS/Linux 安装到 `$HOME/.local/bin` 后若新会话找不到 `rg`，在持久写入授权范围内将 `export PATH="$HOME/.local/bin:$PATH"` 加入实际登录 Shell 配置一次，再开新会话复验。

## Windows

只执行第一个匹配的包管理器分支。

```powershell
$ErrorActionPreference = 'Stop'
if (Get-Command winget.exe -ErrorAction SilentlyContinue) {
  & winget.exe install BurntSushi.ripgrep.MSVC --exact --accept-package-agreements --accept-source-agreements --disable-interactivity
} elseif (Get-Command scoop -ErrorAction SilentlyContinue) {
  & scoop install ripgrep
} elseif (Get-Command choco.exe -ErrorAction SilentlyContinue) {
  & choco.exe install ripgrep -y
} else {
  throw '未找到包管理器；在获准安装时读取下方官方 Release 流程'
}
if ($LASTEXITCODE -ne 0) { throw "ripgrep 安装失败：$LASTEXITCODE" }
```

成功后按 [Windows 复验](windows.md#rg)核对版本和路径。新 `PATH` 尚未生效时，换新会话复验，不要重复安装。

没有包管理器时，将官方 Release 安装到用户目录。

```powershell
$ErrorActionPreference = 'Stop'
$latest = Invoke-WebRequest -Uri 'https://github.com/BurntSushi/ripgrep/releases/latest' -TimeoutSec 30
$version = Split-Path -Leaf $latest.BaseResponse.RequestMessage.RequestUri.AbsolutePath
$target = switch ([Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString()) {
  'X64' { 'x86_64-pc-windows-msvc' }
  'Arm64' { 'aarch64-pc-windows-msvc' }
  default { throw '不支持的 Windows 架构' }
}
$asset = "ripgrep-$version-$target.zip"
$temp = Join-Path $env:TEMP ('ripgrep-' + [System.Guid]::NewGuid().ToString('N'))
$archive = Join-Path $temp $asset
$checksumAsset = "$asset.sha256"
$checksumFile = Join-Path $temp $checksumAsset
$expanded = Join-Path $temp 'expanded'
try {
  New-Item -ItemType Directory -Path $temp -Force | Out-Null
  Invoke-WebRequest -Uri "https://github.com/BurntSushi/ripgrep/releases/download/$version/$asset" -OutFile $archive -TimeoutSec 60
  Invoke-WebRequest -Uri "https://github.com/BurntSushi/ripgrep/releases/download/$version/$checksumAsset" -OutFile $checksumFile -TimeoutSec 60
  $checksumLine = Get-Content -LiteralPath $checksumFile -Raw
  $checksumPattern = '(?m)^([0-9A-Fa-f]{64})\s+\*?' + [regex]::Escape($asset) + '\s*$'
  $expectedHash = [regex]::Match($checksumLine, $checksumPattern)
  if (-not $expectedHash.Success) { throw "校验和文件中没有 $asset 的有效 SHA-256" }
  $actualHash = (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash
  if (-not [StringComparer]::OrdinalIgnoreCase.Equals($actualHash, $expectedHash.Groups[1].Value)) {
    throw "ripgrep 下载包 SHA-256 校验失败：期望 $($expectedHash.Groups[1].Value)，实际 $actualHash"
  }
  Expand-Archive -LiteralPath $archive -DestinationPath $expanded -Force
  $source = Join-Path $expanded "ripgrep-$version-$target\rg.exe"
  if (-not (Test-Path -LiteralPath $source -PathType Leaf)) { throw '发布包中没有预期的 rg.exe' }
  $bin = Join-Path $env:LOCALAPPDATA 'Programs\ripgrep\bin'
  $rgPath = Join-Path $bin 'rg.exe'
  New-Item -ItemType Directory -Path $bin -Force | Out-Null
  Copy-Item -LiteralPath $source -Destination $rgPath -Force
  $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
  $entries = @($userPath -split [IO.Path]::PathSeparator | Where-Object { $_ })
  if ($entries -notcontains $bin) {
    [Environment]::SetEnvironmentVariable('Path', (($entries + $bin) -join [IO.Path]::PathSeparator), 'User')
  }
  $env:Path = "$bin$([IO.Path]::PathSeparator)$env:Path"
  & $rgPath --version
  if ($LASTEXITCODE -ne 0) { throw "ripgrep 版本检查失败：$LASTEXITCODE" }
  (Get-Command rg.exe -CommandType Application -ErrorAction Stop).Source
} finally {
  if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Recurse -Force }
}
```

## macOS

有 Homebrew 时，安装并复验。

```sh
brew install ripgrep && rg --version && command -v rg
```

没有 Homebrew 时，将官方 Release 安装到用户目录。

```sh
set -eu
release_url=$(curl -fsSL -o /dev/null -w '%{url_effective}' 'https://github.com/BurntSushi/ripgrep/releases/latest')
version=$(basename "$release_url")
case "$(uname -m)" in
  arm64) target='aarch64-apple-darwin' ;;
  x86_64) target='x86_64-apple-darwin' ;;
  *) printf '%s\n' '不支持的 macOS 架构' >&2; exit 1 ;;
esac
asset="ripgrep-$version-$target.tar.gz"
temp=$(mktemp -d "${TMPDIR:-/tmp}/ripgrep.XXXXXX")
trap 'rm -rf "$temp"' EXIT
curl -fL -o "$temp/$asset" "https://github.com/BurntSushi/ripgrep/releases/download/$version/$asset"
checksum_asset="$asset.sha256"
curl -fL -o "$temp/$checksum_asset" "https://github.com/BurntSushi/ripgrep/releases/download/$version/$checksum_asset"
expected_hash=$(awk -v file="$asset" 'NF >= 2 && length($1) == 64 && $1 ~ /^[[:xdigit:]]+$/ { name=$2; sub(/^\*/, "", name); if (name == file) { print tolower($1); found=1; exit }} END { if (!found) exit 1 }' "$temp/$checksum_asset") || { printf '%s\n' "校验和文件中没有 $asset 的有效 SHA-256" >&2; exit 1; }
command -v shasum >/dev/null 2>&1 || { printf '%s\n' '未找到 shasum，无法验证 SHA-256' >&2; exit 1; }
actual_line=$(shasum -a 256 "$temp/$asset")
actual_hash=${actual_line%% *}
case "$actual_hash" in
  ("$expected_hash") : ;;
  (*) printf '%s\n' "ripgrep 下载包 SHA-256 校验失败：期望 ${expected_hash}，实际 ${actual_hash}" >&2; exit 1 ;;
esac
tar -xzf "$temp/$asset" -C "$temp"
rg_bin=$(find "$temp" -type f -name rg -perm -111 -print -quit)
test -n "$rg_bin"
mkdir -p "$HOME/.local/bin"
install -m 0755 "$rg_bin" "$HOME/.local/bin/rg"
export PATH="$HOME/.local/bin:$PATH"
rg --version
command -v rg
```

## Linux

根据 `/etc/os-release` 选择一个匹配的包管理器，获准安装后只执行对应命令。

| 系统 | 安装并复验 |
| --- | --- |
| Debian / Ubuntu | `sudo apt-get update && sudo apt-get install -y ripgrep && rg --version && command -v rg` |
| Fedora / RHEL 系 | `sudo dnf install -y ripgrep && rg --version && command -v rg` |
| Arch Linux | `sudo pacman -S --needed --noconfirm ripgrep && rg --version && command -v rg` |
| Alpine Linux（root shell） | `apk add ripgrep && rg --version && command -v rg` |
| openSUSE | `sudo zypper --non-interactive install ripgrep && rg --version && command -v rg` |

没有 root/sudo 或没有匹配的包管理器时，安装官方静态 Release。

```sh
set -eu
release_url=$(curl -fsSL -o /dev/null -w '%{url_effective}' 'https://github.com/BurntSushi/ripgrep/releases/latest')
version=$(basename "$release_url")
case "$(uname -m)" in
  x86_64) target='x86_64-unknown-linux-musl' ;;
  aarch64|arm64) target='aarch64-unknown-linux-musl' ;;
  *) printf '%s\n' '不支持的 Linux 架构' >&2; exit 1 ;;
esac
asset="ripgrep-$version-$target.tar.gz"
temp=$(mktemp -d "${TMPDIR:-/tmp}/ripgrep.XXXXXX")
trap 'rm -rf "$temp"' EXIT
curl -fL -o "$temp/$asset" "https://github.com/BurntSushi/ripgrep/releases/download/$version/$asset"
checksum_asset="$asset.sha256"
curl -fL -o "$temp/$checksum_asset" "https://github.com/BurntSushi/ripgrep/releases/download/$version/$checksum_asset"
expected_hash=$(awk -v file="$asset" 'NF >= 2 && length($1) == 64 && $1 ~ /^[[:xdigit:]]+$/ { name=$2; sub(/^\*/, "", name); if (name == file) { print tolower($1); found=1; exit }} END { if (!found) exit 1 }' "$temp/$checksum_asset") || { printf '%s\n' "校验和文件中没有 $asset 的有效 SHA-256" >&2; exit 1; }
if checksum_tool=$(command -v sha256sum); then
  actual_line=$("$checksum_tool" "$temp/$asset")
elif checksum_tool=$(command -v shasum); then
  actual_line=$("$checksum_tool" -a 256 "$temp/$asset")
else
  printf '%s\n' '未找到 sha256sum 或 shasum，无法验证 SHA-256' >&2
  exit 1
fi
actual_hash=${actual_line%% *}
case "$actual_hash" in
  ("$expected_hash") : ;;
  (*) printf '%s\n' "ripgrep 下载包 SHA-256 校验失败：期望 ${expected_hash}，实际 ${actual_hash}" >&2; exit 1 ;;
esac
tar -xzf "$temp/$asset" -C "$temp"
rg_bin=$(find "$temp" -type f -name rg -perm -111 -print -quit)
test -n "$rg_bin"
mkdir -p "$HOME/.local/bin"
install -m 0755 "$rg_bin" "$HOME/.local/bin/rg"
export PATH="$HOME/.local/bin:$PATH"
rg --version
command -v rg
```
