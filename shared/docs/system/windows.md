# Windows 与 PowerShell 7

## 默认环境

- 优先用 PowerShell 7。依赖具体程序或版本时，用 `Get-Command <名称> -All` 区分别名、脚本和可执行文件，必要时指定完整路径或 `.exe`、`.cmd`。
- 错误 `267` 或命令因目录问题未启动时，先用 `Test-Path -LiteralPath $workdir -PathType Container` 核实传入的绝对工作目录，再查命令本身。
- 持久修改用户或系统 `PATH` 不会刷新当前进程。新会话核对实际命令路径，避免重复安装。

## PowerShell 调用

- 用 `& $exe @commandArgs` 传参，文件操作用 `-LiteralPath`。不要把命令和路径拼成字符串求值。变量名不区分大小写，避免覆盖 `$Host`、`$PID`、`$PSHOME`。
- 原生程序返回后立即检查 `$LASTEXITCODE`。需要筛选输出时先完整捕获，直接接 `Select-Object -First` 可能提前关闭管道。

```powershell
$ErrorActionPreference = 'Stop'
$output = @(& git.exe status --short)
$exitCode = $LASTEXITCODE
if ($exitCode -ne 0) { throw "git status 失败，退出码 $exitCode" }
$output | Select-Object -First 10
```

## Windows 上的 POSIX Shell

- 用 `Get-Command bash, sh -All` 核对实际解释器。BusyBox、Git Bash、MSYS2、Cygwin 和 WSL 的路径与语法有差异。在 Windows 上运行 `.sh` 时显式调用解释器，不依赖 shebang 或 Unix 可执行位。
- 在 Shell 边界只转换一次路径，区分盘符、`/c/...` 与 `/mnt/c/...`。PowerShell 中不套用 Bash 的 heredoc、环境变量前缀或反斜杠续行。
- 面向 POSIX `sh` 的脚本和测试避免 `[[ ... ]]`、数组和 `BASH_SOURCE` 等 Bash 专属语法。直接执行时可用 `$0` 定位脚本，用 `.` 加载时它指向调用方。需要 Bash 时确认 `BASH_VERSION`。先区分运行器不兼容和生产脚本错误。

## 文件与进程

- 小改动出现整文件差异时，检查 `.gitattributes`、`.editorconfig`、BOM 和 LF/CRLF。核对路径大小写，仅改大小写时经中间文件名移动。跨平台交付另验符号链接、可执行位和 shebang。
- 生成文件名时避开 `CON`、`NUL` 等保留名、尾随空格和句点。符号链接异常时检查实际文件类型、权限和 Git 的 `core.symlinks`。
- 递归移动或删除前核对解析后的绝对路径。遇到文件锁或拒绝访问先查占用和权限。
- 端口占用可用 `Get-NetTCPConnection -State Listen -LocalPort $port` 查 `OwningProcess`，再用 `Get-CimInstance Win32_Process -Filter "ProcessId = $processId"` 核对路径与命令行。仅项目支持动态端口或用户允许时换端口。
- 后台任务保留 PID、启动命令和日志。其他 Shell 或 WSL 的结果不能代替 Windows 本地验证。
