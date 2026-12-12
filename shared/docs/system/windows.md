# Windows 与 PowerShell 7

## 默认环境

- 优先使用 PowerShell 7（`pwsh.exe`）。仅在确认兼容时使用 Windows PowerShell 5.1（`powershell.exe`）。不依赖 Profile、alias 或虚拟环境激活。只有任务依赖位数时才核对 64 位。
- 使用已存在的绝对工作目录。遇到错误 267 或命令因目录问题未启动时，先用 `Test-Path -LiteralPath <目录> -PathType Container` 核对传入的目录，再根据证据定位原因。
- `sort`、`where`、`tee`、`cat`、`rm` 等名称可能命中别名、脚本或其他工具。来源影响行为时，用 `Get-Command <name> -All` 查明来源，再用完整路径、`.exe` 或 `.cmd` 调用。

版本或工具来源影响执行时，按需检查一次。

```powershell
$PSVersionTable.PSVersion
[Environment]::Is64BitProcess
Get-Command pwsh.exe, rg.exe, git.exe -All -ErrorAction SilentlyContinue
```

## PowerShell 写法

- 静态文本用单引号，需要变量展开才用双引号。cmdlet 直接写 `Get-Content`，不写 `$Get-Content`。
- 用 `& $exe @commandArgs` 传动态参数，不用 `Invoke-Expression`。文件操作用 `-LiteralPath`，组合路径用 `Join-Path`，核实路径用 `Resolve-Path -LiteralPath`。
- 避免混用 Bash 的 heredoc、`export`、`source`、`VAR=value command`、`$(pwd)`、`/dev/null` 和反斜杠续行。PowerShell 管道传对象，按字段取值，不切割格式化表格。
- 原生程序返回后立即检查 `$LASTEXITCODE`。同时需要输出时，先用 `$output = @(& $exe @commandArgs)` 完整捕获并保存 `$exit = $LASTEXITCODE`，再筛选或解析。直接接 `Select-Object -First` 可能提前关闭管道。
- `$env:NAME` 只影响当前进程及后续子进程。写入 User/Machine 的持久环境变量不会更新当前会话，需要立即生效时同步更新当前进程。
- 变量名不区分大小写。避免覆盖 `$Host`、`$PID`、`$PSHOME` 等自动变量，改用 `$hostName`、`$processId`、`$homePath`。有疑问时用 `Get-Variable` 检查 `Options` 的 `ReadOnly` 或 `Constant`。
- 区分命令对象和路径。`$rgCommand.Source` 得到的 `$rgPath` 是字符串，直接用 `& $rgPath` 调用。类型不明时查 `$value.GetType().FullName`。

```powershell
# 先为当前任务设置实际仓库路径；$repo 只是占位符。
$gitPath = (Get-Command git.exe -CommandType Application -ErrorAction Stop).Source
$gitArgs = @('-C', $repo, 'status', '--short')
& $gitPath @gitArgs
if ($LASTEXITCODE -ne 0) { throw "git status 失败：$LASTEXITCODE" }
```

## Windows 上的 POSIX Shell

- `bash` 或 `sh` 可能来自 BusyBox、Git Bash、MSYS2、Cygwin 或 WSL；命令名不保证解释器是 GNU Bash。行为受实现影响时先运行 `Get-Command bash, sh -All`，并检查实际路径和版本。
- 面向 POSIX `sh` 的生产脚本和行为测试不得使用 `${BASH_SOURCE[0]}`、`[[ ... ]]`、数组、`source`、进程替换或 `set -o pipefail` 等 Bash 专属语法。直接执行的脚本使用 `$0` 解析自身目录：

```sh
script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P) || exit
```

- `$0` 只适用于直接执行入口；脚本被点命令或 `source` 加载时，`$0` 属于调用方。需要 Bash 特性时显式调用已确认的 GNU Bash 路径，并验证 `BASH_VERSION`，不依赖 PATH 中的第一个 `bash`。
- 测试运行器的解析错误与生产脚本语法检查分开判断；先确认失败来自运行器兼容性，再决定是否修改生产脚本。
- Windows 不按 shebang 或 Unix 可执行位自动选择 `.sh` 解释器，`.SH` 通常也不在 `PATHEXT`；运行脚本时显式调用已确认的 `bash.exe`、`sh.exe` 或 `pwsh.exe -File`。
- PowerShell 和原生 Windows 工具使用盘符路径，BusyBox、Git Bash/MSYS 与 WSL 的路径规则不同。只在 Shell 边界做一次明确转换，不把 `C:\...`、`C:/...`、`/c/...`、`/mnt/c/...` 混入同一条命令后依赖隐式转换。

## 文件与编辑

- 遵循 `.editorconfig`、`.gitattributes` 和现有编码、BOM、LF/CRLF；小改动出现整文件差异时先检查编码和换行。
- Git pathspec 使用加引号的仓库相对路径和正斜杠，例如 `git diff -- 'src/a b.ts'`。
- 临时文件放在 `$env:TEMP` 的任务目录；递归删除或移动前核对解析后的绝对路径。
- 文件锁或 Access denied 先定位占用进程、只读属性和权限，不重复碰运气。
- 默认 Windows 文件系统保留大小写但通常不区分大小写；检查 import、路由和打包路径的真实大小写。仅修改文件名大小写时使用中间文件名分两步移动，并用 `git status` 或目录结果确认。
- 不创建 `CON`、`PRN`、`AUX`、`NUL`、`COM1`–`COM9`、`LPT1`–`LPT9` 等保留名；生成文件名时避开 `< > : " / \ | ? *`、尾随空格和尾随句点。
- 符号链接是否可创建和检出取决于权限、Developer Mode 与 Git `core.symlinks`；先检查实际文件类型。Unix 可执行位在 Windows 工作区不能作为运行验证，交付到 Linux/macOS 时在目标环境验证 mode 和 shebang。

## `rg`

```powershell
$rgCommand = Get-Command rg.exe -CommandType Application -ErrorAction Stop
$rgPath = $rgCommand.Source
if (-not (Test-Path -LiteralPath $rgPath -PathType Leaf)) { throw "rg 路径无效：$rgPath" }
& $rgPath --version
if ($LASTEXITCODE -ne 0) { throw "rg 验证失败：$LASTEXITCODE" }
$rgPath
```

成功时可见版本和路径。确认缺失或不可执行后，见 [ripgrep 安装](rg.md#windows)。

## 进程与端口

端口占用先查 PID 和命令行；以下 `$port` 是当前任务的占位符：

```powershell
$listeners = Get-NetTCPConnection -State Listen -LocalPort $port -ErrorAction Stop
$processes = foreach ($processId in @($listeners.OwningProcess | Sort-Object -Unique)) {
  Get-CimInstance Win32_Process -Filter "ProcessId = $processId" -ErrorAction Stop
}
$processes | Select-Object ProcessId, ExecutablePath, CommandLine
```

- 后台服务保存 PID、完整启动命令和日志，并验证监听端口或健康检查。
- 端口被其他任务占用时先报告占用者及证据；只有项目明确支持动态端口或用户明确允许时才更换端口，不批量结束同名进程。

## 常用工具链

- Node.js：按锁文件选择 npm/pnpm/Yarn/Bun；调用 Windows shim 时使用 `npm.cmd`、`npx.cmd`、`pnpm.cmd`、`yarn.cmd`。
- Python：优先 `.venv\Scripts\python.exe`，否则使用项目指定入口或 `py.exe -3`；始终通过同一解释器运行 `-m pip`、`-m pytest`。
- Java：优先 `gradlew.bat`、`mvnw.cmd`；需要 Docker 时再用 `docker version` 判断 daemon 是否可用。

其他 Shell 或 WSL 的成功不能替代 Windows 本地结果。
