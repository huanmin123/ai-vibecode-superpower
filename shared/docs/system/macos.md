# macOS

- 环境或架构影响操作时，用 `sw_vers` 和 `uname -m` 区分系统版本、Apple Silicon 和 Intel。用 `brew --prefix` 确认 Homebrew 路径，避免无关升级或清理。
- `$SHELL` 是登录 Shell，`$0` 不保证是解释器路径。非交互命令不依赖交互插件或别名。
- 用 `lsof -nP -iTCP:"$port" -sTCP:LISTEN` 定位监听者，`ps -p "$pid" -o pid=,ppid=,user=,command=` 核对身份。长驻任务沿用项目的 launchd、容器或进程管理入口。
