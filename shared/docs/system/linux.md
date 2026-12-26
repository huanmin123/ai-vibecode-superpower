# Linux

- 环境未知且影响操作时，用 `/etc/os-release` 的 `ID`、`ID_LIKE` 和 `uname -m` 确定发行版与架构。安装前核实权限、仓库和网络，只使用匹配的包管理器。
- `$SHELL` 是登录 Shell，`$0` 不保证是解释器路径。不能假定 `/bin/sh` 是 Bash，需要 Bash 特性时显式调用。
- 用 `ss -ltnp "sport = :$port"` 定位监听者，`ps -p "$pid" -o pid=,ppid=,user=,args=` 核对身份。权限不足时保留未知项。
- 按项目约定管理 systemd 或容器服务。用 `systemctl status "$unit" --no-pager` 查状态，使用 Docker 前用 `docker version` 确认服务端可用。只操作获准的项目资源。
