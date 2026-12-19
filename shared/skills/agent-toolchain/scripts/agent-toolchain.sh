#!/bin/sh
set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
readonly TOOLCHAIN_HOME="${AGENT_TOOLCHAIN_HOME:-$HOME/.local/share/agent-toolchain}"
readonly TOOLCHAIN_BIN="${AGENT_TOOLCHAIN_BIN:-$HOME/.local/bin}"

die() { printf '%s\n' "agent-toolchain: $*" >&2; exit 1; }
note() { printf '%s\n' "agent-toolchain: $*"; }

usage() {
  cat <<'EOF'
Usage:
  agent-toolchain.sh configure --project PATH [--client codex|zcode|both]
  agent-toolchain.sh doctor --project PATH [--quick]
  agent-toolchain.sh bootstrap --project PATH --dry-run|--apply
  agent-toolchain.sh upgrade --project PATH --dry-run|--apply
  agent-toolchain.sh init-codegraph --project PATH
  agent-toolchain.sh maintain --project PATH [--sync]
  agent-toolchain.sh rollback rtk VERSION
EOF
}

command_name() {
  case "$1" in
    codegraph|rtk) printf '%s\n' "$1" ;;
    *) die "不支持的工具：$1" ;;
  esac
}

parse_args() {
  ACTION=${1:-}; shift || true
  PROJECT=
  APPLY=0
  DRY_RUN=0
  QUICK=0
  SYNC=0
  CLIENT=
  ROLLBACK_TOOL=
  ROLLBACK_VERSION=
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --project) [ "$#" -ge 2 ] || die "--project 缺少路径"; PROJECT=$2; shift 2 ;;
      --client) [ "$#" -ge 2 ] || die "--client 缺少取值"; CLIENT=$2; shift 2 ;;
      --apply) APPLY=1; shift ;;
      --dry-run) DRY_RUN=1; shift ;;
      --quick) QUICK=1; shift ;;
      --sync) SYNC=1; shift ;;
      codegraph|rtk) [ "$ACTION" = rollback ] || die "未知参数：$1"; ROLLBACK_TOOL=$1; shift ;;
      *)
        if [ "$ACTION" = rollback ] && [ -z "$ROLLBACK_VERSION" ]; then
          ROLLBACK_VERSION=$1; shift
        else
          die "未知参数：$1"
        fi
        ;;
    esac
  done
  case "$ACTION" in
    bootstrap|upgrade) ;;
    *) [ "$DRY_RUN" -eq 0 ] && [ "$APPLY" -eq 0 ] || die "--dry-run 和 --apply 仅适用于 bootstrap 或 upgrade" ;;
  esac
  [ "$QUICK" -eq 0 ] || [ "$ACTION" = doctor ] || die "--quick 仅适用于 doctor"
  if [ -n "$CLIENT" ]; then
    case "$CLIENT" in
      codex|zcode|both) ;;
      *) die "未知 --client 取值：$CLIENT（可用：codex|zcode|both）" ;;
    esac
    [ "$ACTION" = configure ] || die '--client 仅适用于 configure'
  fi
}

detect_platform() {
  case "$(uname -s)" in
    Darwin) PLATFORM_OS=darwin ;;
    Linux) PLATFORM_OS=linux ;;
    *) die "不支持的操作系统：$(uname -s)；仅支持 macOS、Linux 和 Windows PowerShell 7" ;;
  esac
  case "$(uname -m)" in
    arm64|aarch64) PLATFORM_ARCH=arm64 ;;
    x86_64|amd64) PLATFORM_ARCH=x64 ;;
    *) die "不支持的 CPU 架构：$(uname -m)；仅支持 arm64 和 x64" ;;
  esac
  PLATFORM="$PLATFORM_OS-$PLATFORM_ARCH"
  case "$PLATFORM" in
    darwin-arm64|darwin-x64|linux-arm64|linux-x64) ;;
    *) die "不支持的 POSIX 平台：$PLATFORM" ;;
  esac
  command -v curl >/dev/null 2>&1 || die "缺少 curl，无法下载受信任资产"
  command -v file >/dev/null 2>&1 || die "缺少 file，无法验证二进制架构"
  if [ "$PLATFORM_OS" = darwin ]; then
    command -v shasum >/dev/null 2>&1 || die "缺少 shasum，无法验证 SHA-256"
  else
    command -v sha256sum >/dev/null 2>&1 || die "缺少 sha256sum，无法验证 SHA-256"
    command -v cp >/dev/null 2>&1 || die "缺少 cp，无法安装受信任资产"
  fi
}

sha256_file() {
  if [ "$PLATFORM_OS" = darwin ]; then
    shasum -a 256 "$1" | awk '{print $1}'
  else
    sha256sum "$1" | awk '{print $1}'
  fi
}

assert_binary_architecture() {
  arch_binary=$1
  arch_description=$2
  arch_file_info=$(file -b "$arch_binary")
  case "$PLATFORM" in
    darwin-arm64) case "$arch_file_info" in Mach-O*arm64*) ;; *) die "$arch_description 不是 Mach-O arm64：$arch_file_info" ;; esac ;;
    darwin-x64) case "$arch_file_info" in Mach-O*x86_64*) ;; *) die "$arch_description 不是 Mach-O x64：$arch_file_info" ;; esac ;;
    linux-arm64) case "$arch_file_info" in ELF*ARM*aarch64*) ;; *) die "$arch_description 不是 ELF arm64：$arch_file_info" ;; esac ;;
    linux-x64) case "$arch_file_info" in ELF*x86-64*) ;; *) die "$arch_description 不是 ELF x64：$arch_file_info" ;; esac ;;
  esac
}

check_project() {
  [ -n "$PROJECT" ] || die "必须指定 --project"
  [ -d "$PROJECT" ] || die "项目目录不存在：$PROJECT"
  PROJECT=$(CDPATH= cd -- "$PROJECT" && pwd)
}

assert_plain_file_or_absent() {
  path=$1
  [ ! -e "$path" ] && [ ! -L "$path" ] && return 0
  [ -f "$path" ] && [ ! -L "$path" ] || die "$path 必须是普通文件"
}

append_project_text() {
  path=$1
  content=$2
  assert_plain_file_or_absent "$path"
  if [ -s "$path" ]; then
    printf '\n' >> "$path"
  fi
  printf '%s\n' "$content" >> "$path"
}

# 只识别受管表的键路径，原配置中的引号、注释和无关表保持原样。
codegraph_toml_state() {
  awk '
    # 仅在字符串和数组之外识别表头，忽略注释和字符串内的括号。
    function scan_line(line,    inside, delim, i, c) {
      inside = (multiline != "")
      if (line !~ /"""|\047\047\047|[][]/) return inside
      delim = multiline
      for (i = 1; i <= length(line); i++) {
        c = substr(line, i, 1)
        if (delim == "") {
          if (c == "#") break
          if (c == "[") depth++
          if (c == "]") depth--
          if (c != "\"" && c != "\047") continue
          delim = c
          if (substr(line, i, 3) == c c c) { delim = c c c; i += 2 }
        } else if (substr(delim, 1, 1) == "\"" && c == "\\") {
          i++
        } else if (substr(line, i, length(delim)) == delim) {
          if (length(delim) == 3) while (substr(line, i + 1, 1) == c) i++
          delim = ""
        }
      }
      multiline = (length(delim) == 3 ? delim : "")
      return inside || multiline != ""
    }
    function take_key(    token, decoded, hex, high, low) {
      if (!match(rest, /^([A-Za-z0-9_-]+|\047[^\047]*\047|"([^"\\]|\\.)*")/)) return ""
      token = substr(rest, 1, RLENGTH)
      rest = substr(rest, RLENGTH + 1)
      sub(/^[ \t]*/, "", rest)
      if (substr(token, 1, 1) == "\047") return substr(token, 2, length(token)-2)
      if (substr(token, 1, 1) != "\"") return token
      # 目标键仅含 ASCII。双引号键可用 Unicode 转义表示同一字符。
      token = substr(token, 2, length(token)-2)
      if (token ~ /\\\\/) return ""
      while (match(token, /\\(u00|U000000)[0-7][[:xdigit:]]/)) {
        hex = tolower(substr(token, RSTART + RLENGTH - 2, 2))
        high = substr(hex, 1, 1) + 0
        low = index("0123456789abcdef", substr(hex, 2, 1)) - 1
        decoded = decoded substr(token, 1, RSTART - 1) sprintf("%c", high * 16 + low)
        token = substr(token, RSTART + RLENGTH)
      }
      return decoded token
    }
    { sub(/\r$/, ""); inside_array = (depth > 0) }
    # 已由内联表或点号键定义的目标不能再通过追加表来合并。
    !inside_array && !multiline && (!in_table || active == "servers") && /=/ {
      rest = $0
      sub(/^[ \t]*/, "", rest)
      key = take_key()
      if (!in_table && key == "mcp_servers") {
        if (rest ~ /^=/) invalid = 1
        if (sub(/^\.[ \t]*/, "", rest) && take_key() == "codegraph" && rest ~ /^[.=]/) invalid = 1
      }
      if (active == "servers" && key == "codegraph" && rest ~ /^[.=]/) invalid = 1
    }
    scan_line($0) {
      if (reading_args) invalid = 1
      next
    }
    !inside_array && /^[ \t]*\[/ {
      in_table = 1
      active = ""
      rest = $0
      sub(/^[ \t]*\[\[?[ \t]*/, "", rest)
      if (take_key() != "mcp_servers") next
      if (rest ~ /^\]/) {
        if ($0 ~ /^[ \t]*\[\[/) invalid = 1
        active = "servers"
        next
      }
      if (!sub(/^\.[ \t]*/, "", rest) || take_key() != "codegraph") next
      found = 1
      if ($0 ~ /^[ \t]*\[\[/) invalid = 1
      if (rest ~ /^\][ \t]*(#.*)?$/) active = "main"
      else if (sub(/^\.[ \t]*/, "", rest)) {
        if (take_key() != "env") next
        if (rest ~ /^\][ \t]*(#.*)?$/) active = "env"
        else if (rest !~ /^\./) invalid = 1
      } else invalid = 1
      if (active && ++count[active] > 1) invalid = 1
      next
    }
    active == "main" || active == "env" { sub(/#.*/, "") }
    active == "main" {
      if (/^[ \t]*command[ \t]*=[ \t]*("codegraph"|\047codegraph\047)[ \t]*$/) command = 1
      if (/^[ \t]*(args|"args"|\047args\047)[ \t]*=/) {
        if (reading_args || args) invalid = 1
        reading_args = 1
        sub(/^[^=]*=/, "")
      }
      if (reading_args) {
        args = args " " $0
        if (index($0, "]")) reading_args = 0
      }
    }
    active == "env" {
      if (/^CODEGRAPH_TELEMETRY[ \t]*=[ \t]*"0"[ \t]*$/) telemetry = 1
      if (/^CODEGRAPH_NO_UPDATE_CHECK[ \t]*=[ \t]*"1"[ \t]*$/) updates = 1
      if (/^DO_NOT_TRACK[ \t]*=[ \t]*"1"[ \t]*$/) tracking = 1
    }
    END {
      if (invalid || multiline != "" || depth != 0) exit 1
      if (!found) print "missing"
      else if (!command || !telemetry || !updates || !tracking) exit 1
      else if (args !~ /^[ \t]*\[[ \t]*("serve"|\047serve\047)[ \t]*,[ \t]*("--mcp"|\047--mcp\047)[ \t]*,?[ \t]*\][ \t]*$/) exit 1
      else print "ready"
    }
  ' "$1"
}

agents_section_state() {
  awk -v heading="$2" -v marker="$3" '
    function normalize_title(value) {
      gsub(/[ \t]+/, " ", value)
      sub(/^ /, "", value)
      sub(/ $/, "", value)
      return tolower(value)
    }
    function is_atx_h2(value) { return value ~ "^[ ]?[ ]?[ ]?##[ \t]+" }
    function atx_title(value) {
      sub(/^[ ]?[ ]?[ ]?##[ \t]+/, "", value)
      sub(/[ \t]+#+[ \t]*$/, "", value)
      return normalize_title(value)
    }
    function is_setext_underline(value) { return value ~ "^[ ]?[ ]?[ ]?-+[ \t]*$" }
    function is_h2(line_no) {
      if (is_atx_h2(lines[line_no])) return 1
      return (line_no < NR && lines[line_no] ~ "^[ ]?[ ]?[ ]?[^[:space:]].*$" && is_setext_underline(lines[line_no + 1]))
    }
    {
      sub(/\r$/, "")
      if (fence != "") {
        if ($0 ~ /^[ ]?[ ]?[ ]?([`]+|~+)[ \t]*$/) {
          close_line = $0
          sub(/^ */, "", close_line)
          if (index(close_line, fence) == 1) fence = ""
        }
        next
      }
      if (match($0, /^[ ]?[ ]?[ ]?(````*|~~~~*)/)) {
        run = substr($0, 1, RLENGTH)
        sub(/^ */, "", run)
        if (substr(run, 1, 1) != "`" || !index(substr($0, RLENGTH+1), "`")) {
          fence = run
          next
        }
      }
      lines[NR] = $0
    }
    END {
      title = normalize_title(substr(heading, 4))
      for (i = 1; i <= NR; i++) {
        if (is_h2(i)) {
          active = 0
          name = is_atx_h2(lines[i]) ? atx_title(lines[i]) : normalize_title(lines[i])
          if (name == "ai 工具") { print "legacy"; exit }
          if (name == title) {
            if (found || lines[i] != heading) exit 2
            found = active = 1
          }
        } else if (active && index(lines[i], marker)) marked = 1
      }
      if (!found && fence != "") print "unclosed"
      else if (!found) print "missing"
      else if (marked) print "ready"
      else print "unmarked"
    }
  ' "$1"
}

assert_git_targets() {
  # 非 Git 项目仍可接入。工作树的 .git 也可能是文件。
  git_dir=$PROJECT
  while [ ! -e "$git_dir/.git" ] && [ -z "${GIT_DIR:-}" ]; do
    parent=$(dirname "$git_dir") || die "无法确定项目父目录"
    [ "$git_dir" != "$parent" ] || return 0
    git_dir=$parent
  done
  tracked=$(git -C "$PROJECT" ls-files --cached -- "$@") || die "Git ls-files 失败（退出码 $?）"
  [ -z "$tracked" ] || die "Git 已跟踪接入目标：${tracked%%'
'*}"
  rules=$(git -C "$PROJECT" check-ignore --no-index --verbose --non-matching -- "$@") || {
    status=$?
    [ "$status" -eq 1 ] || die "Git check-ignore 失败（退出码 $status）"
  }
  # 按裸路径、目录、配置的查询顺序处理。只有目录无匹配时才参考裸路径的否定规则。
  negated_dir=
  while IFS="$(printf '\t')" read -r rule target; do
    case "$rule" in
      *:[0-9]*:!*) case "$target" in
        */*) die "Git 忽略规则冲突：$rule" ;;
        *) negated_dir=$target/ ;;
      esac ;;
      ::) case "$target" in
        .*/) [ "$target" != "$negated_dir" ] && ignore_rule_missing "$ignore" "^!?/?[.]${target#.}\\r?$" || die "Git 忽略规则未生效：$target" ;;
      esac ;;
    esac
  done <<EOF
$rules
EOF
}

ignore_rule_missing() {
  [ -f "$1" ] || return 0
  if rg -q "$2" "$1"; then return 1; else status=$?; fi
  [ "$status" -eq 1 ] || die "rg 检查 $1 失败（退出码 $status）"
}

managed_agents_block() {
  template="$SCRIPT_DIR/../references/managed-agents-block.md"
  [ -f "$template" ] || die "缺少受管段落模板：$template"
  [ ! -L "$template" ] || die "受管段落模板不能是 symlink：$template"
  block=$(cat "$template") || die "无法读取受管段落模板：$template"
  [ -n "$block" ] || die "受管段落模板为空：$template"
  printf '%s\n' "$block"
}

configure_project() {
  codex_dir="$PROJECT/.codex"
  codex_config="$codex_dir/config.toml"
  zcode_dir="$PROJECT/.zcode"
  zcode_config="$zcode_dir/config.json"
  agents="$PROJECT/AGENTS.md"
  ignore="$PROJECT/.gitignore"

  wire_codex=0
  wire_zcode=0
  if [ -n "$CLIENT" ]; then
    case "$CLIENT" in
      codex) wire_codex=1 ;;
      zcode) wire_zcode=1 ;;
      both) wire_codex=1; wire_zcode=1 ;;
    esac
  else
    [ -d "$codex_dir" ] && wire_codex=1
    [ -d "$zcode_dir" ] && wire_zcode=1
    if [ "$wire_codex" -eq 0 ] && [ "$wire_zcode" -eq 0 ]; then
      if [ -t 0 ]; then
        printf '%s\n' 'Select the client to onboard for this project:' '  1) Codex' '  2) ZCode' '  3) Both'
        printf 'Enter number or name (q to quit): '
        read -r client_choice
        case "$client_choice" in
          1|[cC]odex) wire_codex=1 ;;
          2|[zZ][cC]ode) wire_zcode=1 ;;
          3|[bB]oth) wire_codex=1; wire_zcode=1 ;;
          [qQ]) note 'Cancelled: no client selected; nothing was written.'; return 0 ;;
          *) die "Invalid selection: $client_choice" ;;
        esac
      else
        die '未检测到 .codex/ 或 .zcode/ 客户端目录；请用 --client codex|zcode|both 指定要接入的客户端'
      fi
    fi
  fi

  if [ "$wire_codex" -eq 1 ]; then
    [ ! -L "$codex_dir" ] || die ".codex 不能是 symlink"
    [ ! -e "$codex_dir" ] || [ -d "$codex_dir" ] || die ".codex 必须是目录"
  fi
  if [ "$wire_zcode" -eq 1 ]; then
    [ ! -L "$zcode_dir" ] || die ".zcode 不能是 symlink"
    [ ! -e "$zcode_dir" ] || [ -d "$zcode_dir" ] || die ".zcode 必须是目录"
  fi
  [ "$wire_codex" -eq 0 ] || assert_plain_file_or_absent "$codex_config"
  [ "$wire_zcode" -eq 0 ] || assert_plain_file_or_absent "$zcode_config"
  assert_plain_file_or_absent "$agents"
  assert_plain_file_or_absent "$ignore"

  codex_config_needs_write=0
  zcode_config_pending=''
  agents_needs_write=0
  ignore_needs_codegraph=0
  ignore_needs_codex=0
  ignore_needs_zcode=0
  agents_heading='## CodeGraph 与 RTK'
  managed_marker='<!-- agent-toolchain-managed:v4 -->'
  agents_block=$(managed_agents_block) || die '无法读取受管段落模板'

  if [ "$wire_codex" -eq 1 ]; then
    if [ -f "$codex_config" ]; then
      table_state=$(codegraph_toml_state "$codex_config") || die ".codex/config.toml 的 CodeGraph 表重复、缺失或配置冲突"
      [ "$table_state" = ready ] || codex_config_needs_write=1
    else
      codex_config_needs_write=1
    fi
  fi

  if [ "$wire_zcode" -eq 1 ]; then
    if [ -f "$zcode_config" ]; then
      command -v python3 >/dev/null 2>&1 || die '合并已存在的 .zcode/config.json 需要 python3；未写入任何文件'
      # 预检只生成待写内容。已有兼容配置时不输出，避免重写原文件。
      zcode_config_pending=$(python3 - "$zcode_config" <<'PYEOF'
import json
import sys

path = sys.argv[1]
with open(path, 'r', encoding='utf-8') as handle:
    data = json.load(handle)
if not isinstance(data, dict):
    raise SystemExit('.zcode/config.json 顶层必须是 JSON 对象')
mcp = data.setdefault('mcp', {})
if not isinstance(mcp, dict):
    raise SystemExit('.zcode/config.json 的 mcp 必须是对象')
servers = mcp.setdefault('servers', {})
if not isinstance(servers, dict):
    raise SystemExit('.zcode/config.json 的 mcp.servers 必须是对象')
if 'codegraph' in servers:
    server = servers['codegraph']
    env = server.get('env') if isinstance(server, dict) else None
    if (not isinstance(server, dict)
            or server.get('command') != 'codegraph'
            or server.get('type', 'stdio') != 'stdio'
            or server.get('args') != ['serve', '--mcp']
            or not isinstance(env, dict)
            or env.get('CODEGRAPH_TELEMETRY') != '0'
            or env.get('CODEGRAPH_NO_UPDATE_CHECK') != '1'
            or env.get('DO_NOT_TRACK') != '1'):
        raise SystemExit('.zcode/config.json 的 CodeGraph 配置冲突')
else:
    servers['codegraph'] = {
        'type': 'stdio',
        'command': 'codegraph',
        'args': ['serve', '--mcp'],
        'env': {
            'CODEGRAPH_TELEMETRY': '0',
            'CODEGRAPH_NO_UPDATE_CHECK': '1',
            'DO_NOT_TRACK': '1',
        },
    }
    sys.stdout.buffer.write(json.dumps(data, indent=2, ensure_ascii=False).encode('utf-8'))
PYEOF
      ) || return $?
    else
      zcode_config_pending='{
  "mcp": {
    "servers": {
      "codegraph": {
        "type": "stdio",
        "command": "codegraph",
        "args": ["serve", "--mcp"],
        "env": {
          "CODEGRAPH_TELEMETRY": "0",
          "CODEGRAPH_NO_UPDATE_CHECK": "1",
          "DO_NOT_TRACK": "1"
        }
      }
    }
  }
}'
    fi
  fi

  if [ -f "$agents" ]; then
    if [ "$(LC_ALL=C od -An -t x1 -N 3 "$agents" | tr -d ' \n')" = 'efbbbf' ]; then
      die 'AGENTS.md 包含 UTF-8 BOM；请人工迁移为当前 CodeGraph 与 RTK 受管标题'
    fi
    section=$(agents_section_state "$agents" "$agents_heading" "$managed_marker") || die 'AGENTS.md 的 CodeGraph 与 RTK 受管标题冲突或重复'
    case "$section" in
      legacy) die 'AGENTS.md 包含旧版 AI 工具注入标题；请人工迁移为当前 CodeGraph 与 RTK 受管标题' ;;
      unclosed) die 'AGENTS.md 代码围栏未闭合，无法追加受管段落' ;;
      missing) agents_needs_write=1 ;;
      unmarked) note "AGENTS.md 的受管段落没有 ${managed_marker}；请让 AI 读取 $SCRIPT_DIR/../references/managed-agents-block.md 并重写该段，保留项目特定补充。" ;;
      ready) ;;
      *) die '无法检查 AGENTS.md 受管标题' ;;
    esac
  else
    agents_needs_write=1
  fi
  set -- .codegraph .codegraph/
  if [ "$wire_codex" -eq 1 ]; then set -- "$@" .codex .codex/ .codex/config.toml; fi
  if [ "$wire_zcode" -eq 1 ]; then set -- "$@" .zcode .zcode/ .zcode/config.json; fi
  assert_git_targets "$@"

  if ignore_rule_missing "$ignore" '^/\.codegraph/\r?$'; then ignore_needs_codegraph=1; fi
  if [ "$wire_codex" -eq 1 ] && ignore_rule_missing "$ignore" '^/\.codex/\r?$'; then ignore_needs_codex=1; fi
  if [ "$wire_zcode" -eq 1 ] && ignore_rule_missing "$ignore" '^/\.zcode/\r?$'; then ignore_needs_zcode=1; fi

  if [ "$wire_codex" -eq 1 ]; then
    [ -e "$codex_dir" ] || mkdir "$codex_dir"
    [ "$codex_config_needs_write" -eq 0 ] || append_project_text "$codex_config" '[mcp_servers.codegraph]
command = "codegraph"
args = [
    "serve",
    "--mcp",
]

[mcp_servers.codegraph.env]
CODEGRAPH_TELEMETRY = "0"
CODEGRAPH_NO_UPDATE_CHECK = "1"
DO_NOT_TRACK = "1"'
  fi
  if [ "$wire_zcode" -eq 1 ]; then
    [ -e "$zcode_dir" ] || mkdir "$zcode_dir"
    if [ -n "$zcode_config_pending" ]; then
      printf '%s\n' "$zcode_config_pending" > "$zcode_config"
    fi
  fi
  [ "$agents_needs_write" -eq 0 ] || append_project_text "$agents" "$agents_block"
  ignore_write=''
  if [ "$ignore_needs_codegraph" -eq 1 ]; then
    ignore_write='/.codegraph/'
  fi
  if [ "$ignore_needs_codex" -eq 1 ]; then
    if [ -n "$ignore_write" ]; then
      ignore_write="$ignore_write
/.codex/"
    else
      ignore_write='/.codex/'
    fi
  fi
  if [ "$ignore_needs_zcode" -eq 1 ]; then
    if [ -n "$ignore_write" ]; then
      ignore_write="$ignore_write
/.zcode/"
    else
      ignore_write='/.zcode/'
    fi
  fi
  [ -z "$ignore_write" ] || append_project_text "$ignore" "$ignore_write"
  note "项目 CodeGraph、RTK 受管配置已就绪"
}

load_trusted_manifest() {
  CODEGRAPH_VERSION=1.6.2
  CODEGRAPH_NPM_PACKAGE='@colbymchenry/codegraph'
  RTK_VERSION=1.1.0
  RTK_DARWIN_ARM64_ASSET=rtk-aarch64-apple-darwin.tar.gz
  RTK_DARWIN_ARM64_SHA256=8da773b0954cf90b115ec95c4e4eb420f04c39de233c5db102246a6caf073ba7
  RTK_DARWIN_X64_ASSET=rtk-x86_64-apple-darwin.tar.gz
  RTK_DARWIN_X64_SHA256=1e23e8b9542b58428e6409c49b1c3fb92c4c0d5125da72e80f002a46086a6c20
  RTK_LINUX_ARM64_ASSET=rtk-aarch64-unknown-linux-gnu.tar.gz
  RTK_LINUX_ARM64_SHA256=a5c00c3ab0129884bcb757d348afc1a650efa0f4f0769da97c341f28f89719ed
  RTK_LINUX_X64_ASSET=rtk-x86_64-unknown-linux-musl.tar.gz
  RTK_LINUX_X64_SHA256=9454ad1b9489daa57ab0a9f4ebe2faaf4dc82b8a0f26c9e5135151abd7c9378d
  select_platform_assets
}

select_platform_assets() {
  case "$PLATFORM" in
    darwin-arm64) RTK_ASSET=$RTK_DARWIN_ARM64_ASSET; RTK_SHA256=$RTK_DARWIN_ARM64_SHA256 ;;
    darwin-x64) RTK_ASSET=$RTK_DARWIN_X64_ASSET; RTK_SHA256=$RTK_DARWIN_X64_SHA256 ;;
    linux-arm64) RTK_ASSET=$RTK_LINUX_ARM64_ASSET; RTK_SHA256=$RTK_LINUX_ARM64_SHA256 ;;
    linux-x64) RTK_ASSET=$RTK_LINUX_X64_ASSET; RTK_SHA256=$RTK_LINUX_X64_SHA256 ;;
    *) die "当前 POSIX 驱动不支持的平台：$PLATFORM" ;;
  esac
}

tool_value() {
  tool=$(command_name "$1")
  field=$2
  case "$tool:$field" in
    codegraph:version) printf '%s\n' "$CODEGRAPH_VERSION" ;;
    rtk:version) printf '%s\n' "$RTK_VERSION" ;;
    rtk:asset) printf '%s\n' "$RTK_ASSET" ;;
    rtk:sha) printf '%s\n' "$RTK_SHA256" ;;
    rtk:url) printf '%s\n' "https://github.com/rtk-ai/rtk/releases/download/v$RTK_VERSION/$RTK_ASSET" ;;
    *) die "未知工具字段：$tool:$field" ;;
  esac
}

binary_in_dir() {
  tool=$1
  directory=$2
  case "$tool" in
    rtk) printf '%s/%s\n' "$directory" "$tool" ;;
    *) die "不支持的工具：$tool" ;;
  esac
}

codegraph_npm_root() {
  command -v npm >/dev/null 2>&1 || return 1
  npm --prefix "$TOOLCHAIN_HOME/npm" root -g
}

codegraph_npm_binary() {
  printf '%s/npm/bin/codegraph\n' "$TOOLCHAIN_HOME"
}

package_version() {
  assert_plain_file_or_absent "$1"
  [ -f "$1" ] || return 0
  node -e '
    const file = process.argv[1];
    const value = JSON.parse(require("node:fs").readFileSync(file, "utf8"))?.version;
    if (typeof value !== "string" || !/^[0-9]+(?:\.[0-9]+)+(?:-rc[0-9]+)?$/.test(value)) {
      throw new Error(file + " 的 version 无效");
    }
    console.log(value);
  ' "$1"
}

codegraph_installed_version() {
  npm_root=$(codegraph_npm_root) || die "无法确定 npm 全局包目录"
  [ -n "$npm_root" ] || die "npm 全局包目录为空"
  package_dir="$npm_root/$CODEGRAPH_NPM_PACKAGE"
  [ -e "$package_dir" ] || [ -L "$package_dir" ] || return 0
  [ -f "$package_dir/package.json" ] || die "CodeGraph 包缺少版本清单：$package_dir/package.json"
  package_version "$package_dir/package.json"
}

codegraph_npm_ready() {
  npm_root=$(codegraph_npm_root 2>/dev/null) || return 1
  manifest="$npm_root/$CODEGRAPH_NPM_PACKAGE/package.json"
  binary=$(codegraph_npm_binary) || return 1
  [ -e "$binary" ] && [ -x "$binary" ] || return 1
  [ "$(package_version "$manifest")" = "$CODEGRAPH_VERSION" ] || return 1
  platform_package="$npm_root/$CODEGRAPH_NPM_PACKAGE/node_modules/@colbymchenry/codegraph-$PLATFORM/package.json"
  [ "$(package_version "$platform_package")" = "$CODEGRAPH_VERSION" ] || return 1
  public_binary="$TOOLCHAIN_BIN/codegraph"
  [ -f "$public_binary" ] && [ ! -L "$public_binary" ] && [ -x "$public_binary" ] || return 1
  codegraph_launcher_matches "$public_binary" || return 1
  version_matches codegraph "$binary" "$CODEGRAPH_VERSION" && version_matches codegraph "$public_binary" "$CODEGRAPH_VERSION"
}

managed_binary() {
  case "$1" in
    codegraph) codegraph_npm_binary || die "CodeGraph npm 全局入口不可用" ;;
    rtk) binary_in_dir "$1" "$TOOLCHAIN_HOME/$1/current" ;;
    *) die "不支持的工具：$1" ;;
  esac
}

codegraph_launcher_matches() {
  path=$1
  cat <<EOF | cmp -s "$path" -
#!/bin/sh
# agent-toolchain CodeGraph npm launcher
export CODEGRAPH_TELEMETRY=0
export CODEGRAPH_NO_UPDATE_CHECK=1
export DO_NOT_TRACK=1
export CODEGRAPH_NO_DOWNLOAD=1
exec "$TOOLCHAIN_HOME/npm/bin/codegraph" "\$@"
EOF
}

write_codegraph_launcher() {
  npm_binary=$(codegraph_npm_binary)
  path="$TOOLCHAIN_BIN/codegraph"
  [ "$path" = "$npm_binary" ] && return 0
  temporary="$TOOLCHAIN_BIN/.agent-toolchain-codegraph-$$"
  mkdir -p "$TOOLCHAIN_BIN"
  if [ -L "$path" ]; then
    [ "$(readlink "$path")" = "$TOOLCHAIN_HOME/codegraph/current/bin/codegraph" ] || die "$path 已被非受管理目标占用"
    rm -f "$path"
  elif [ -e "$path" ]; then
    [ -f "$path" ] && [ -x "$path" ] || die "$path 已被非受管理目标占用"
    if codegraph_launcher_matches "$path"; then
      return 0
    fi
    legacy_npm_binary="$(npm prefix -g 2>/dev/null || true)/bin/codegraph"
    cat <<EOF | cmp -s "$path" - || die "$path 已被非受管理目标占用"
#!/bin/sh
exec "$legacy_npm_binary" "\$@"
EOF
  fi
  cat <<EOF > "$temporary"
#!/bin/sh
# agent-toolchain CodeGraph npm launcher
export CODEGRAPH_TELEMETRY=0
export CODEGRAPH_NO_UPDATE_CHECK=1
export DO_NOT_TRACK=1
export CODEGRAPH_NO_DOWNLOAD=1
exec "$npm_binary" "\$@"
EOF
  chmod 755 "$temporary"
  atomic_replace "$temporary" "$path"
}

rtk_launcher_matches() {
  path=$1
  cat <<EOF | cmp -s "$path" -
#!/bin/sh
export RTK_TELEMETRY_DISABLED=1
exec "$TOOLCHAIN_HOME/rtk/current/rtk" "\$@"
EOF
}

check_rtk_launcher() {
  path="$TOOLCHAIN_BIN/rtk"
  if [ -e "$path" ] || [ -L "$path" ]; then
    [ -f "$path" ] && [ ! -L "$path" ] && [ -x "$path" ] && rtk_launcher_matches "$path" || die "$path 已被非受管理目标占用"
  fi
}

write_rtk_launcher() {
  check_rtk_launcher
  path="$TOOLCHAIN_BIN/rtk"
  if [ -e "$path" ]; then return 0; fi
  temporary="$TOOLCHAIN_BIN/.agent-toolchain-rtk-$$"
  cat <<EOF > "$temporary"
#!/bin/sh
export RTK_TELEMETRY_DISABLED=1
exec "$TOOLCHAIN_HOME/rtk/current/rtk" "\$@"
EOF
  chmod 755 "$temporary"
  atomic_replace "$temporary" "$path"
  INSTALL_PUBLIC_CREATED=1
}

run_tool_version() {
  tool=$1
  binary=$2
  case "$tool" in
    rtk) RTK_TELEMETRY_DISABLED=1 "$binary" --version ;;
    codegraph) CODEGRAPH_TELEMETRY=0 CODEGRAPH_NO_UPDATE_CHECK=1 DO_NOT_TRACK=1 CODEGRAPH_NO_DOWNLOAD=1 "$binary" --version ;;
    *) "$binary" --version ;;
  esac
}

run_codegraph() {
  CODEGRAPH_TELEMETRY=0 CODEGRAPH_NO_UPDATE_CHECK=1 DO_NOT_TRACK=1 CODEGRAPH_NO_DOWNLOAD=1 "$@"
}

version_matches() {
  tool=$1
  binary=$2
  expected=$3
  output=$(run_tool_version "$tool" "$binary" 2>/dev/null) || return 1
  case "$tool" in
    codegraph) [ "$output" = "$expected" ] ;;
    rtk) [ "$output" = "rtk $expected" ] ;;
    *) return 1 ;;
  esac
}

version_is_safe() {
  value=$1
  case "$value" in
    *[0-9]-rc) return 1 ;;
    *[0-9]-rc[0-9]*) value="${value%%-rc*}${value#*-rc}" ;;
  esac
  case "$value" in
    ''|*[!0-9.]*|.*|*..*|*.) return 1 ;;
    *) return 0 ;;
  esac
}

verify_failure() {
  note "安装验证失败：$*"
  return 1
}

# 无匹配返回 1。遍历失败时保留 find 的错误，不能当成目录安全或索引为空。
find_any() {
  first_match=$(find "$@" -print -quit) || die "无法检查目录：$1"
  [ -n "$first_match" ]
}

verify_version_dir() {
  tool=$1
  version=$2
  case "$tool" in rtk) ;; *) { verify_failure "只有 RTK 使用受管版本目录"; return 1; } ;; esac
  version_is_safe "$version" || { verify_failure "版本格式"; return 1; }
  tool_dir="$TOOLCHAIN_HOME/$tool"
  version_dir=${3:-"$tool_dir/$version"}
  binary=$(binary_in_dir "$tool" "$version_dir")
  receipt="$version_dir/receipt"
  [ -d "$tool_dir" ] && [ ! -L "$tool_dir" ] || { verify_failure "工具目录"; return 1; }
  [ -d "$version_dir" ] && [ ! -L "$version_dir" ] || { verify_failure "版本目录"; return 1; }
  if find_any "$version_dir" -type l; then
    verify_failure "版本目录包含符号链接"
    return 1
  fi
  [ -f "$binary" ] && [ ! -L "$binary" ] && [ -x "$binary" ] || { verify_failure "binary 权限或链接"; return 1; }
  [ -f "$receipt" ] && [ ! -L "$receipt" ] || { verify_failure "receipt"; return 1; }
  receipt_tool=$(awk -F= '$1 == "tool" { print $2 }' "$receipt")
  receipt_version=$(awk -F= '$1 == "version" { print $2 }' "$receipt")
  receipt_archive_sha=$(awk -F= '$1 == "archive_sha256" { print $2 }' "$receipt")
  receipt_binary_sha=$(awk -F= '$1 == "binary_sha256" { print $2 }' "$receipt")
  [ "$receipt_tool" = "$tool" ] && [ "$receipt_version" = "$version" ] || { verify_failure "receipt 工具或版本"; return 1; }
  [ "$receipt_archive_sha" = "$(tool_value "$tool" sha)" ] || { verify_failure "receipt archive SHA-256"; return 1; }
  actual_binary_sha=$(sha256_file "$binary")
  [ "$actual_binary_sha" = "$receipt_binary_sha" ] || { verify_failure "receipt binary SHA-256"; return 1; }
  assert_binary_architecture "$binary" "$tool"
  version_matches "$tool" "$binary" "$version" || { verify_failure "版本输出"; return 1; }
}

is_ready() {
  tool=$1
  if [ "$tool" = codegraph ]; then
    codegraph_npm_ready
    return
  fi
  version=$(tool_value "$tool" version)
  tool_dir="$TOOLCHAIN_HOME/$tool"
  [ -L "$tool_dir/current" ] || return 1
  [ "$(readlink "$tool_dir/current")" = "$tool_dir/$version" ] || return 1
  if [ "$tool" = rtk ]; then
    [ -f "$TOOLCHAIN_BIN/$tool" ] && [ ! -L "$TOOLCHAIN_BIN/$tool" ] && [ -x "$TOOLCHAIN_BIN/$tool" ] && rtk_launcher_matches "$TOOLCHAIN_BIN/$tool" || return 1
  fi
  verify_version_dir "$tool" "$version"
}

quick_verify_version_dir() {
  tool=$1
  version=$2
  version_is_safe "$version" || return 1
  tool_dir="$TOOLCHAIN_HOME/$tool"
  version_dir="$tool_dir/$version"
  binary=$(binary_in_dir "$tool" "$version_dir")
  receipt="$version_dir/receipt"
  [ -d "$tool_dir" ] && [ ! -L "$tool_dir" ] || return 1
  [ -d "$version_dir" ] && [ ! -L "$version_dir" ] || return 1
  if find_any "$version_dir" -type l; then
    return 1
  fi
  [ -f "$binary" ] && [ ! -L "$binary" ] && [ -x "$binary" ] || return 1
  [ -f "$receipt" ] && [ ! -L "$receipt" ] || return 1
  receipt_tool=$(awk -F= '$1 == "tool" { print $2 }' "$receipt")
  receipt_version=$(awk -F= '$1 == "version" { print $2 }' "$receipt")
  [ "$receipt_tool" = "$tool" ] && [ "$receipt_version" = "$version" ] || return 1
}

quick_is_ready() {
  tool=$1
  if [ "$tool" = codegraph ]; then
    codegraph_npm_ready
    return
  fi
  version=$(tool_value "$tool" version)
  tool_dir="$TOOLCHAIN_HOME/$tool"
  [ -L "$tool_dir/current" ] || return 1
  [ "$(readlink "$tool_dir/current")" = "$tool_dir/$version" ] || return 1
  if [ "$tool" = rtk ]; then
    [ -f "$TOOLCHAIN_BIN/$tool" ] && [ ! -L "$TOOLCHAIN_BIN/$tool" ] && [ -x "$TOOLCHAIN_BIN/$tool" ] && rtk_launcher_matches "$TOOLCHAIN_BIN/$tool" || return 1
  fi
  quick_verify_version_dir "$tool" "$version"
}

assert_codegraph_index_safe() {
  index="$PROJECT/.codegraph"
  [ ! -L "$index" ] || die ".codegraph 不能是 symlink"
  if [ -e "$index" ] && [ ! -d "$index" ]; then
    die ".codegraph 必须是目录"
  fi
  if [ -d "$index" ]; then
    if find_any "$index" \( -type l -o -type p -o -type b -o -type c \); then
      die ".codegraph 包含不安全的链接或特殊文件"
    fi
  fi
}

doctor() {
  doctor_failed=0
  if [ "$QUICK" -eq 1 ]; then
    for tool in codegraph rtk; do
      if quick_is_ready "$tool"; then
        note "$tool: ready ($(managed_binary "$tool"))"
      else
        note "$tool: missing"
        doctor_failed=1
      fi
    done
    note "codegraph-index: skipped (--quick)"
    [ "$doctor_failed" -eq 0 ] || return 1
    return 0
  fi
  assert_codegraph_index_safe
  for tool in codegraph rtk; do
    if is_ready "$tool"; then
      note "$tool: ready ($(managed_binary "$tool"))"
    else
      note "$tool: missing"
      doctor_failed=1
    fi
  done
  if is_ready codegraph; then
    if [ -d "$PROJECT/.codegraph" ] && find_any "$PROJECT/.codegraph" -mindepth 1 ! -name .gitignore; then
      (cd "$PROJECT" && run_codegraph "$(managed_binary codegraph)" status) || die "CodeGraph 索引状态异常"
    else
      note "codegraph-index: needs_init"
      doctor_failed=1
    fi
  fi
  [ "$doctor_failed" -eq 0 ] || return 1
}

safe_tar() {
  archive=$1
  tar -tzf "$archive" | awk '
    /^\// { exit 1 }
    /(^|\/)\.\.($|\/)/ { exit 1 }
    { count += 1 }
    END { if (count == 0) exit 1 }
  ' || die "归档包含危险路径或为空"
  tar -tvzf "$archive" | awk '
    substr($1, 1, 1) == "l" || substr($1, 1, 1) == "h" { exit 1 }
  ' || die "归档包含符号链接或硬链接"
}

positive_timeout() {
  value=$1
  name=$2
  case "$value" in
    ''|*[!0-9]*) die "$name 必须是 1 到 300 的整数" ;;
  esac
  [ "$value" -ge 1 ] && [ "$value" -le 300 ] || die "$name 必须是 1 到 300 的整数"
}

detect_proxy() {
  DOWNLOAD_PROXY=
  DOWNLOAD_PROXY_SOURCE=direct
  case "${AGENT_TOOLCHAIN_PROXY:-}" in
    direct|none) return 0 ;;
    '') ;;
    *) DOWNLOAD_PROXY=$AGENT_TOOLCHAIN_PROXY; DOWNLOAD_PROXY_SOURCE=explicit; return 0 ;;
  esac
  if [ -n "${HTTPS_PROXY:-}" ]; then
    DOWNLOAD_PROXY=$HTTPS_PROXY
    DOWNLOAD_PROXY_SOURCE=environment
  elif [ -n "${https_proxy:-}" ]; then
    DOWNLOAD_PROXY=$https_proxy
    DOWNLOAD_PROXY_SOURCE=environment
  elif [ -n "${ALL_PROXY:-}" ]; then
    DOWNLOAD_PROXY=$ALL_PROXY
    DOWNLOAD_PROXY_SOURCE=environment
  elif [ -n "${all_proxy:-}" ]; then
    DOWNLOAD_PROXY=$all_proxy
    DOWNLOAD_PROXY_SOURCE=environment
  elif [ "$PLATFORM_OS" = darwin ]; then
    proxy_state=$(scutil --proxy 2>/dev/null || true)
    socks_enabled=$(printf '%s\n' "$proxy_state" | awk '$1 == "SOCKSEnable" && $2 == ":" { print $3 }')
    socks_host=$(printf '%s\n' "$proxy_state" | awk '$1 == "SOCKSProxy" && $2 == ":" { print $3 }')
    socks_port=$(printf '%s\n' "$proxy_state" | awk '$1 == "SOCKSPort" && $2 == ":" { print $3 }')
    https_enabled=$(printf '%s\n' "$proxy_state" | awk '$1 == "HTTPSEnable" && $2 == ":" { print $3 }')
    https_host=$(printf '%s\n' "$proxy_state" | awk '$1 == "HTTPSProxy" && $2 == ":" { print $3 }')
    https_port=$(printf '%s\n' "$proxy_state" | awk '$1 == "HTTPSPort" && $2 == ":" { print $3 }')
    case "$socks_enabled:$socks_host:$socks_port" in
      1:*:[0-9]*) DOWNLOAD_PROXY="socks5h://$socks_host:$socks_port"; DOWNLOAD_PROXY_SOURCE=macOS-system ;;
      *)
        case "$https_enabled:$https_host:$https_port" in
          1:*:[0-9]*) DOWNLOAD_PROXY="http://$https_host:$https_port"; DOWNLOAD_PROXY_SOURCE=macOS-system ;;
        esac
        ;;
    esac
  fi
}

network_preflight() {
  CONNECT_TIMEOUT=${AGENT_TOOLCHAIN_CONNECT_TIMEOUT_SECONDS:-10}
  REQUEST_TIMEOUT=${AGENT_TOOLCHAIN_REQUEST_TIMEOUT_SECONDS:-90}
  positive_timeout "$CONNECT_TIMEOUT" AGENT_TOOLCHAIN_CONNECT_TIMEOUT_SECONDS
  positive_timeout "$REQUEST_TIMEOUT" AGENT_TOOLCHAIN_REQUEST_TIMEOUT_SECONDS
  detect_proxy
  case "$DOWNLOAD_PROXY_SOURCE" in
    direct)
      note "网络预检：直连 GitHub；未检测到代理。连接超时 ${CONNECT_TIMEOUT}s，请求超时 ${REQUEST_TIMEOUT}s。"
      note "网络提示：若连接或下载缓慢，设置 AGENT_TOOLCHAIN_PROXY=<scheme://host:port> 后重试；系统代理不可用时设置 AGENT_TOOLCHAIN_PROXY=direct 强制直连。"
      ;;
    *) note "网络预检：使用 ${DOWNLOAD_PROXY_SOURCE} 代理；连接超时 ${CONNECT_TIMEOUT}s，请求超时 ${REQUEST_TIMEOUT}s。" ;;
  esac
}

curl_fetch() {
  if [ -n "$DOWNLOAD_PROXY" ]; then
    curl --proxy "$DOWNLOAD_PROXY" "$@"
  else
    curl --noproxy '*' "$@"
  fi
}

fetch_or_die() {
  if ! curl_fetch "$@"; then
    die "GitHub 下载失败或超时；请检查网络/代理后重试。可设置 AGENT_TOOLCHAIN_PROXY=<scheme://host:port>，或设置 AGENT_TOOLCHAIN_PROXY=direct 强制直连；不会写入项目配置。"
  fi
}

download_archive() {
  url=$1
  archive=$2
  work=$3
  label=$4
  workers=${AGENT_TOOLCHAIN_DOWNLOAD_WORKERS:-4}
  case "$workers" in
    1|2|3|4|5|6|7|8) ;;
    *) die "AGENT_TOOLCHAIN_DOWNLOAD_WORKERS 必须是 1 到 8 的整数" ;;
  esac
  headers="$work/range-headers"
  note "下载 ${label}：获取受信任 release asset 信息"
  fetch_or_die --fail --location --silent --show-error --http1.1 --retry 3 --retry-delay 2 --connect-timeout "$CONNECT_TIMEOUT" --max-time "$REQUEST_TIMEOUT" --proto '=https' --proto-redir '=https' --tlsv1.2 --range 0-0 --dump-header "$headers" --output /dev/null "$url"
  total=$(awk -F/ 'tolower($1) ~ /^content-range:/ { gsub(/\r/, "", $2); print $2 }' "$headers" | tail -n 1)
  asset_url=$(awk 'tolower($1) == "location:" { gsub(/\r/, "", $2); print $2 }' "$headers" | tail -n 1)
  case "$total" in
    ''|*[!0-9]*) die "无法从 Range 响应确定下载大小" ;;
  esac
  case "$asset_url" in
    https://release-assets.githubusercontent.com/*) ;;
    *) die "下载重定向不是受信任的 GitHub release asset" ;;
  esac
  [ "$total" -gt 0 ] || die "下载大小无效"
  chunk=$(( (total + workers - 1) / workers ))
  # Keep proxy connections bounded; each verified range is downloaded in order.
  index=0
  while [ "$index" -lt "$workers" ]; do
    start=$(( index * chunk ))
    [ "$start" -lt "$total" ] || break
    end=$(( start + chunk - 1 ))
    [ "$end" -lt "$total" ] || end=$(( total - 1 ))
    note "下载 ${label}：分段 $((index + 1))/$workers"
    fetch_or_die --fail --location --silent --show-error --http1.1 --retry 3 --retry-delay 2 --connect-timeout "$CONNECT_TIMEOUT" --max-time "$REQUEST_TIMEOUT" --proto '=https' --proto-redir '=https' --tlsv1.2 --range "$start-$end" --output "$work/part-$index" "$asset_url"
    index=$(( index + 1 ))
  done
  : > "$archive"
  index=0
  while [ "$index" -lt "$workers" ]; do
    [ -f "$work/part-$index" ] || break
    cat "$work/part-$index" >> "$archive"
    index=$(( index + 1 ))
  done
  actual_size=$(wc -c < "$archive" | tr -d ' ')
  [ "$actual_size" = "$total" ] || die "分段下载大小不匹配"
}

atomic_link() {
  target=$1
  link=$2
  parent=$(dirname "$link")
  temporary="$parent/.agent-toolchain-link-$$"
  [ ! -e "$temporary" ] && [ ! -L "$temporary" ] || die "临时 link 已存在：$temporary"
  ln -s "$target" "$temporary"
  if [ "$PLATFORM_OS" = darwin ]; then
    mv -f -h "$temporary" "$link"
  else
    mv -f -T "$temporary" "$link"
  fi
}

atomic_replace() {
  source_path=$1
  destination_path=$2
  if [ "$PLATFORM_OS" = darwin ]; then
    mv -f -h "$source_path" "$destination_path"
  else
    mv -f -T "$source_path" "$destination_path"
  fi
}

cleanup_install() {
  result=$?
  trap - EXIT HUP INT TERM
  can_remove_destination=1
  if [ -n "${INSTALL_DESTINATION:-}" ]; then
    current="$TOOLCHAIN_HOME/$INSTALL_TOOL/current"
    if [ "$INSTALL_PREVIOUS_CURRENT" != "$INSTALL_DESTINATION" ] &&
        [ -L "$current" ] && [ "$(readlink "$current")" = "$INSTALL_DESTINATION" ]; then
      if [ -n "${INSTALL_PREVIOUS_CURRENT:-}" ]; then
        restore_link="$(dirname "$current")/.agent-toolchain-restore-$$"
        if ! ln -s "$INSTALL_PREVIOUS_CURRENT" "$restore_link"; then
          note "无法恢复 $INSTALL_TOOL 的 previous current；保留 $INSTALL_DESTINATION"
          can_remove_destination=0
        elif [ "$PLATFORM_OS" = darwin ] && ! mv -f -h "$restore_link" "$current"; then
          note "无法恢复 $INSTALL_TOOL 的 previous current；保留 $INSTALL_DESTINATION"
          can_remove_destination=0
        elif [ "$PLATFORM_OS" = linux ] && ! mv -f -T "$restore_link" "$current"; then
          note "无法恢复 $INSTALL_TOOL 的 previous current；保留 $INSTALL_DESTINATION"
          can_remove_destination=0
        fi
      else
        if ! rm -f "$current"; then
          note "无法移除 $INSTALL_TOOL 的 current；保留 $INSTALL_DESTINATION"
          can_remove_destination=0
        fi
      fi
    fi
    if [ "${INSTALL_PUBLIC_CREATED:-0}" -eq 1 ] && [ "$can_remove_destination" -eq 1 ]; then
      rm -f "$TOOLCHAIN_BIN/$INSTALL_TOOL"
    fi
    if [ "$INSTALL_DESTINATION_CREATED" -eq 1 ] && [ "$can_remove_destination" -eq 1 ]; then
      rm -rf "$INSTALL_DESTINATION"
    fi
  elif [ -n "${INSTALL_STAGE:-}" ]; then
    rm -rf "$INSTALL_STAGE"
  fi
  [ -z "${INSTALL_WORK:-}" ] || rm -rf "$INSTALL_WORK"
  exit "$result"
}

restore_publication() {
  tool=$1
  previous_current=$2
  public_existed=$3
  tool_dir="$TOOLCHAIN_HOME/$tool"
  current="$tool_dir/current"
  if [ -n "$previous_current" ]; then
    atomic_link "$previous_current" "$current"
  else
    rm -f "$current"
  fi
  if [ "$public_existed" -eq 0 ]; then
    rm -f "$TOOLCHAIN_BIN/$tool"
  fi
}

switch_current() {
  tool=$1
  version=$2
  case "$tool" in
    rtk) ;;
    *) die "仅 RTK 支持受管版本回滚；CodeGraph 固定为 npm 审查版本" ;;
  esac
  version_is_safe "$version" || die "不安全的版本号：$version"
  tool_dir="$TOOLCHAIN_HOME/$tool"
  version_dir="$tool_dir/$version"
  verify_version_dir "$tool" "$version" || die "未安装或未验证的版本：$tool $version"
  mkdir -p "$tool_dir" "$TOOLCHAIN_BIN"
  [ ! -L "$tool_dir" ] || die "受管理工具目录不能是 symlink"
  if [ -e "$tool_dir/current" ] && [ ! -L "$tool_dir/current" ]; then
    die "受管理目录中的 current 不是 symlink"
  fi
  write_rtk_launcher
  if [ ! -L "$tool_dir/current" ] || [ "$(readlink "$tool_dir/current")" != "$version_dir" ]; then
    atomic_link "$version_dir" "$tool_dir/current"
  fi
}

install_tool() {
  tool=$1
  case "$tool" in
    rtk) ;;
    *) die "CodeGraph 必须通过官方 npm 包安装" ;;
  esac
  version=$(tool_value "$tool" version)
  url=$(tool_value "$tool" url)
  expected_sha=$(tool_value "$tool" sha)
  destination="$TOOLCHAIN_HOME/$tool/$version"
  if is_ready "$tool"; then
    note "$tool $version 已就绪"
    return 0
  fi
  reuse_version=0
  if [ -e "$destination" ] || [ -L "$destination" ]; then
    verify_version_dir "$tool" "$version" || die "$destination 已存在但不健康，拒绝覆盖"
    reuse_version=1
    if [ "$DRY_RUN" -eq 1 ]; then
      check_rtk_launcher
      note "dry-run: 从 $destination 恢复 current 和 $TOOLCHAIN_BIN/$tool"
      return 0
    fi
  elif [ "$DRY_RUN" -eq 1 ]; then
    note "dry-run: 下载 $url"
    note "dry-run: 验证 SHA-256 $expected_sha"
    note "dry-run: 安装到 $destination 并创建 $TOOLCHAIN_BIN/$tool"
    return 0
  fi
  INSTALL_TOOL=$tool
  INSTALL_WORK=
  INSTALL_DESTINATION_CREATED=0
  INSTALL_STAGE=
  INSTALL_DESTINATION=
  INSTALL_PUBLIC_CREATED=0
  INSTALL_PREVIOUS_CURRENT=
  if [ -L "$TOOLCHAIN_HOME/$tool/current" ]; then
    INSTALL_PREVIOUS_CURRENT=$(readlink "$TOOLCHAIN_HOME/$tool/current")
  fi
  trap 'cleanup_install' EXIT HUP INT TERM
  if [ "$reuse_version" -eq 0 ]; then
    install_new_version "$tool" "$version" "$url" "$expected_sha" "$destination"
    INSTALL_DESTINATION_CREATED=1
  fi
  INSTALL_DESTINATION=$destination
  switch_current "$tool" "$version"
  is_ready "$tool" || die "$tool 发布后验证失败"
  INSTALL_DESTINATION=
  trap - EXIT HUP INT TERM
  if [ -n "$INSTALL_WORK" ]; then
    rm -rf "$INSTALL_WORK" || note "无法清理临时目录：$INSTALL_WORK"
    note "$tool $version 已安装"
  else
    note "$tool $version 已恢复入口"
  fi
}

install_new_version() {
  tool=$1
  version=$2
  url=$3
  expected_sha=$4
  destination=$5
  INSTALL_WORK=$(mktemp -d "${TMPDIR:-/tmp}/agent-toolchain.XXXXXX")
  archive="$INSTALL_WORK/$(tool_value "$tool" asset)"
  note "下载 $tool $version"
  download_archive "$url" "$archive" "$INSTALL_WORK" "$tool $version"
  actual_sha=$(sha256_file "$archive")
  [ "$actual_sha" = "$expected_sha" ] || die "$tool 下载摘要不匹配"
  safe_tar "$archive"
  extract="$INSTALL_WORK/extract"
  mkdir "$extract"
  tar -xzf "$archive" -C "$extract"
  if find_any "$extract" \( -type l -o -type p -o -type b -o -type c \); then
    die "归档解压后包含不允许的文件类型"
  fi
  candidate=$(find "$extract" -type f -name "$tool" -perm -u+x -print) || die "无法检查归档内容"
  [ -n "$candidate" ] || die "归档中未找到可执行 $tool"
  case "$candidate" in *'
'*) die "归档中存在多个 $tool 可执行文件" ;; esac
  assert_binary_architecture "$candidate" "$tool"
  mkdir -p "$TOOLCHAIN_HOME/$tool"
  [ ! -L "$TOOLCHAIN_HOME/$tool" ] || die "受管理工具目录不能是 symlink"
  stage_path="$TOOLCHAIN_HOME/$tool/.install-$version-$$"
  [ ! -e "$stage_path" ] && [ ! -L "$stage_path" ] || die "安装暂存目录已存在：$stage_path"
  mkdir "$stage_path"
  INSTALL_STAGE=$stage_path
  install -m 755 "$candidate" "$INSTALL_STAGE/$tool"
  stage_binary=$(binary_in_dir "$tool" "$INSTALL_STAGE")
  binary_sha=$(sha256_file "$stage_binary")
  printf 'tool=%s\nversion=%s\narchive_sha256=%s\nbinary_sha256=%s\nurl=%s\n' "$tool" "$version" "$actual_sha" "$binary_sha" "$url" > "$INSTALL_STAGE/receipt"
  if ! verify_version_dir "$tool" "$version" "$INSTALL_STAGE"; then
    note "$tool 暂存 launcher：$(file -b "$stage_binary" 2>/dev/null || true)"
    run_tool_version "$tool" "$stage_binary" 2>&1 || true
    die "$tool 暂存安装验证失败"
  fi
  version_matches "$tool" "$stage_binary" "$version" || die "$tool 版本验证失败"
  mv "$INSTALL_STAGE" "$destination"
  INSTALL_STAGE=
}

render_command_path() {
  profile_input=$1
  [ -f "$profile_input" ] || profile_input=/dev/null
  if [ "$1" = "$2" ]; then
    path_line='PATH='"$TOOLCHAIN_BIN"':${PATH}'
  else
    path_line='export PATH="'"$TOOLCHAIN_BIN"':$PATH"'
  fi
  # 单行旧标记也必须紧跟本驱动生成的 PATH，不能盲目跳过用户的下一行。
  PATH_LINE="$path_line" awk '
    BEGIN {
      start = "# >>> agent-toolchain command path >>>"
      finish = "# <<< agent-toolchain command path <<<"
      legacy = "# agent-toolchain command path"
    }
    { line = $0; sub(/\r$/, "", line) }
    NR == 1 && /\r$/ { eol = "\r" }
    expect_path {
      if (line != ENVIRON["PATH_LINE"]) exit 1
      expect_path = 0
      next
    }
    expect_end {
      if (line != finish) exit 1
      expect_end = 0
      next
    }
    line == start || line == legacy {
      if (seen++) exit 1
      expect_path = 1
      expect_end = (line == start)
      next
    }
    line == finish { exit 1 }
    { print }
    END {
      if (expect_path || expect_end) exit 1
      print start eol
      print ENVIRON["PATH_LINE"] eol
      print finish eol
    }
  ' < "$profile_input"
}

ensure_posix_command_path() {
  mode=${1:-apply}
  case "${SHELL:-}" in
    */zsh) set -- "$HOME/.zprofile" "$HOME/.zshrc" ;;
    */bash)
      login_profile="$HOME/.bash_profile"
      for candidate in "$HOME/.bash_profile" "$HOME/.bash_login" "$HOME/.profile"; do
        if [ -e "$candidate" ] || [ -L "$candidate" ]; then
          login_profile=$candidate
          break
        fi
      done
      set -- "$login_profile" "$HOME/.bashrc"
      ;;
    *) set -- "$HOME/.profile" ;;
  esac
  environment_file=
  if [ "$PLATFORM_OS" = linux ]; then
    environment_dir="$HOME/.config/environment.d"
    environment_file="$environment_dir/90-agent-toolchain.conf"
    [ ! -L "$environment_dir" ] && { [ ! -e "$environment_dir" ] || [ -d "$environment_dir" ]; } || die "$environment_dir 必须是非链接目录"
    set -- "$@" "$environment_file"
  fi
  for profile do
    assert_plain_file_or_absent "$profile"
    render_command_path "$profile" "$environment_file" >/dev/null || die "$profile 的 PATH 受管标记或内容冲突"
  done
  if [ "$mode" = check ]; then
    if [ "$DRY_RUN" -eq 1 ]; then
      note "dry-run: 检查并按需写入命令入口 $TOOLCHAIN_BIN/codegraph"
      for profile do note "dry-run: 检查并按需更新 PATH 文件 $profile"; done
      if [ "$PLATFORM_OS" = darwin ] && command -v launchctl >/dev/null 2>&1; then
        note "dry-run: 更新 macOS 图形会话 PATH"
      fi
    fi
    return 0
  fi
  node_bin=$(dirname "$(command -v node)")
  write_codegraph_launcher
  export PATH="$TOOLCHAIN_BIN:$PATH"
  for profile do
    if [ "$profile" = "$environment_file" ]; then mkdir -p "$environment_dir"; fi
    temporary=$(mktemp "${profile}.agent-toolchain.XXXXXX")
    if [ -f "$profile" ] && ! cp -p "$profile" "$temporary"; then
      rm -f "$temporary"
      die "无法保留 $profile 的文件权限"
    fi
    if ! render_command_path "$profile" "$environment_file" > "$temporary"; then
      rm -f "$temporary"
      die "无法更新 $profile 的 PATH 受管段落"
    fi
    if [ -f "$profile" ] && cmp -s "$temporary" "$profile"; then
      rm -f "$temporary"
      continue
    fi
    atomic_replace "$temporary" "$profile"
    note "已将 CodeGraph/RTK 命令路径写入 ${profile}；新会话会自动加载。"
  done
  if [ "$PLATFORM_OS" = darwin ] && command -v launchctl >/dev/null 2>&1; then
    gui_path=$(launchctl getenv PATH 2>/dev/null || true)
    [ -n "$gui_path" ] || gui_path='/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin'
    gui_path=$(printf '%s' "$TOOLCHAIN_BIN:$node_bin:$gui_path" | awk -v RS=: '$0 != "" && !seen[$0]++' | paste -sd: -)
    launchctl setenv PATH "$gui_path" || note "无法更新 macOS 图形会话 PATH；新开的终端仍会生效。"
  fi
}

install_codegraph_npm() {
  command -v node >/dev/null 2>&1 || die "缺少 node，无法运行 CodeGraph npm 包"
  command -v npm >/dev/null 2>&1 || die "缺少 npm，无法全局安装 CodeGraph"
  if codegraph_npm_ready; then
    [ "$DRY_RUN" -eq 1 ] || ensure_posix_command_path
    note "CodeGraph npm $CODEGRAPH_VERSION 已就绪"
    return 0
  fi
  if [ "$DRY_RUN" -eq 1 ]; then
    note "dry-run: npm install --global --prefix $TOOLCHAIN_HOME/npm --ignore-scripts $CODEGRAPH_NPM_PACKAGE@$CODEGRAPH_VERSION"
    note "dry-run: 使用当前 npm registry 和代理设置；RTK 仍使用下方已校验的 GitHub release"
    return 0
  fi
  note "通过 npm 全局安装 CodeGraph $CODEGRAPH_VERSION"
  mkdir -p "$TOOLCHAIN_HOME/npm"
  NPM_CONFIG_FETCH_TIMEOUT="${NPM_CONFIG_FETCH_TIMEOUT:-$((REQUEST_TIMEOUT * 1000))}" \
  NPM_CONFIG_FETCH_RETRIES="${NPM_CONFIG_FETCH_RETRIES:-1}" \
  NPM_CONFIG_FETCH_RETRY_MINTIMEOUT="${NPM_CONFIG_FETCH_RETRY_MINTIMEOUT:-1000}" \
  NPM_CONFIG_FETCH_RETRY_MAXTIMEOUT="${NPM_CONFIG_FETCH_RETRY_MAXTIMEOUT:-10000}" \
    npm install --global --prefix "$TOOLCHAIN_HOME/npm" --ignore-scripts --no-audit --no-fund "$CODEGRAPH_NPM_PACKAGE@$CODEGRAPH_VERSION" || die "CodeGraph npm 安装失败或超时；请检查 npm registry、代理和 Node 环境"
  ensure_posix_command_path
  codegraph_npm_ready || die "CodeGraph npm 安装后验证失败"
  note "CodeGraph $CODEGRAPH_VERSION 已通过 npm 全局安装"
}

rtk_installed_version() {
  rtk_current="$TOOLCHAIN_HOME/rtk/current"
  [ -L "$rtk_current" ] || [ -e "$rtk_current" ] || return 0
  rtk_target=$(readlink "$rtk_current") || die "无法读取 RTK current：$rtk_current"
  rtk_version=${rtk_target##*/}
  version_is_safe "$rtk_version" || die "RTK current 版本无效：$rtk_target"
  printf '%s\n' "$rtk_version"
}

bootstrap() {
  [ "$APPLY" -ne "$DRY_RUN" ] || die "bootstrap 必须且只能指定 --dry-run 或 --apply"
  installed_version=$(codegraph_installed_version) || die "无法读取受管 CodeGraph 版本"
  active_rtk=$(rtk_installed_version) || die "无法读取受管 RTK 版本"
  if [ -n "$installed_version" ] && [ "$installed_version" != "$CODEGRAPH_VERSION" ]; then
    die "已安装 CodeGraph ${installed_version}，切换版本请使用 upgrade"
  fi
  if [ -n "$active_rtk" ] && [ "$active_rtk" != "$RTK_VERSION" ]; then
    die "当前 RTK ${active_rtk}，切换版本请使用 upgrade"
  fi
  install_managed_tools
}

install_managed_tools() {
  ensure_posix_command_path check
  network_preflight
  set +e
  (set -e; install_codegraph_npm)
  codegraph_result=$?
  set -e
  [ "$codegraph_result" -eq 0 ] || die "CodeGraph 安装失败"
  set +e
  (set -e; install_tool rtk)
  rtk_result=$?
  set -e
  if [ "$rtk_result" -ne 0 ]; then
    die "RTK 安装失败；CodeGraph npm 安装保留，以便修复网络后重试。"
  fi
  if [ "$APPLY" -eq 1 ] && is_ready codegraph; then
    run_codegraph "$(managed_binary codegraph)" telemetry off >/dev/null 2>&1 || note "CodeGraph 当前版本不支持 telemetry off；MCP 环境变量仍会禁用遥测"
  fi
  if [ "$APPLY" -eq 1 ] && is_ready rtk; then
    RTK_TELEMETRY_DISABLED=1 "$(managed_binary rtk)" telemetry disable >/dev/null 2>&1 || note "RTK 当前版本不支持 telemetry disable；调用 RTK 时必须显式传入 RTK_TELEMETRY_DISABLED=1"
  fi
}

init_codegraph() {
  is_ready codegraph || die "CodeGraph 尚未安装"
  assert_codegraph_index_safe
  if [ -d "$PROJECT/.codegraph" ] && find_any "$PROJECT/.codegraph" -mindepth 1 ! -name .gitignore; then
    note ".codegraph 已有索引；执行增量同步"
    (cd "$PROJECT" && run_codegraph "$(managed_binary codegraph)" sync)
    (cd "$PROJECT" && run_codegraph "$(managed_binary codegraph)" status)
    return
  fi
  (cd "$PROJECT" && run_codegraph "$(managed_binary codegraph)" init --help >/dev/null)
  (cd "$PROJECT" && run_codegraph "$(managed_binary codegraph)" init)
  (cd "$PROJECT" && run_codegraph "$(managed_binary codegraph)" status)
}

rebuild_codegraph_index() {
  is_ready codegraph || die "CodeGraph 尚未安装"
  assert_codegraph_index_safe
  if [ -d "$PROJECT/.codegraph" ] && find_any "$PROJECT/.codegraph" -mindepth 1 ! -name .gitignore; then
    note "CodeGraph 版本已变化；执行全量索引重建"
    (cd "$PROJECT" && run_codegraph "$(managed_binary codegraph)" index) || die "CodeGraph index 失败"
  else
    note ".codegraph 不存在或为空；初始化当前版本索引"
    (cd "$PROJECT" && run_codegraph "$(managed_binary codegraph)" init) || die "CodeGraph init 失败"
  fi
  (cd "$PROJECT" && run_codegraph "$(managed_binary codegraph)" status) || die "CodeGraph status 失败"
}

upgrade() {
  [ "$APPLY" -ne "$DRY_RUN" ] || die "upgrade 必须且只能指定 --dry-run 或 --apply"
  installed_version=$(codegraph_installed_version) || die "无法读取受管 CodeGraph 版本"
  rtk_installed_version >/dev/null || die "无法读取受管 RTK 版本"

  # 版本切换后即使中断，也能按项目补做尚未完成的索引重建。
  project_key=$(node -p 'require("node:crypto").createHash("sha256").update(require("node:fs").realpathSync(process.argv[1])).digest("hex")' "$PROJECT") || die "无法确定项目路径"
  marker="$TOOLCHAIN_HOME/.index-pending-$project_key"
  rebuild=0
  if [ -e "$marker" ] || [ -L "$marker" ]; then
    [ -d "$marker" ] && [ ! -L "$marker" ] || die "无效的待重建记录：$marker"
    if find_any "$marker" -mindepth 1; then die "待重建记录非空：$marker"; fi
    rebuild=1
  elif [ "$installed_version" != "$CODEGRAPH_VERSION" ]; then
    rebuild=1
  fi
  if [ "$rebuild" -eq 1 ]; then
    assert_codegraph_index_safe
    if [ "$APPLY" -eq 1 ] && [ ! -d "$marker" ]; then mkdir -p "$marker"; fi
  fi
  if is_ready codegraph && is_ready rtk; then
    note "CodeGraph、RTK 已就绪，无需下载"
  else
    install_managed_tools
  fi
  if [ "$DRY_RUN" -eq 1 ]; then
    if [ "$rebuild" -eq 1 ]; then
      note "dry-run: 将执行 codegraph index 全量重建，索引为空或缺失时初始化"
    else
      note "dry-run: 将保留现有索引"
    fi
    note "dry-run: 将运行完整 doctor"
    return
  fi
  if [ "$rebuild" -eq 1 ]; then
    rebuild_codegraph_index
    rmdir "$marker"
  else
    note "保留现有索引"
  fi
  doctor
}

maintain() {
  is_ready codegraph || die "CodeGraph 尚未安装"
  assert_codegraph_index_safe
  (cd "$PROJECT" && run_codegraph "$(managed_binary codegraph)" status)
  if [ "$SYNC" -eq 1 ]; then
    (cd "$PROJECT" && run_codegraph "$(managed_binary codegraph)" sync)
  fi
}

rollback() {
  [ -n "$ROLLBACK_TOOL" ] && [ -n "$ROLLBACK_VERSION" ] || die "rollback 需要工具和版本"
  case "$ROLLBACK_TOOL" in
    rtk) ;;
    codegraph) die "CodeGraph 使用 npm 固定版本安装，不支持此回滚命令" ;;
    *) die "未知回滚工具：$ROLLBACK_TOOL" ;;
  esac
  version_is_safe "$ROLLBACK_VERSION" || die "不安全的回滚版本"
  switch_current "$ROLLBACK_TOOL" "$ROLLBACK_VERSION"
  note "$ROLLBACK_TOOL 已切换到 $ROLLBACK_VERSION"
}

main() {
  parse_args "$@"
  case "$ACTION" in
    doctor|bootstrap|upgrade|init-codegraph|maintain)
      detect_platform
      check_project
      load_trusted_manifest
      ;;
    configure)
      detect_platform
      check_project
      command -v rg >/dev/null 2>&1 || die '缺少 rg；configure 未写入任何文件'
      ;;
    rollback)
      detect_platform
      load_trusted_manifest
      ;;
    -h|--help|help|'') usage; exit 0 ;;
    *) usage >&2; die "未知操作：$ACTION" ;;
  esac
  case "$ACTION" in
    configure) configure_project ;;
    doctor) doctor ;;
    bootstrap) bootstrap ;;
    upgrade) upgrade ;;
    init-codegraph) init_codegraph ;;
    maintain) maintain ;;
    rollback) rollback ;;
  esac
}

main "$@"
