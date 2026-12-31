#!/bin/sh
set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)

die() {
    printf '%s\n' "$1" >&2
    exit 1
}
path_exists() {
    [ -e "$1" ] || [ -L "$1" ]
}

assert_path_chain() {
    chain_path=$1
    while [ "$chain_path" != "/" ] && [ "$chain_path" != "." ]; do
        if [ -L "$chain_path" ]; then
            printf '%s\n' "Refusing symlink path: $chain_path" >&2
            return 1
        fi
        next_path=$(dirname -- "$chain_path")
        [ "$next_path" = "$chain_path" ] && break
        chain_path=$next_path
    done
}

assert_no_symlink_tree() {
    tree_path=$1
    path_exists "$tree_path" || return 0
    if [ -L "$tree_path" ]; then
        printf '%s\n' "Refusing symlink path: $tree_path" >&2
        return 1
    fi
    if [ -d "$tree_path" ]; then
        for child_path in "$tree_path"/* "$tree_path"/.[!.]* "$tree_path"/..?*; do
            path_exists "$child_path" || continue
            assert_no_symlink_tree "$child_path" || return 1
        done
    fi
}

assert_target() {
    target_path=$1
    target_kind=$2
    assert_path_chain "$target_path" || return 1
    path_exists "$target_path" || return 0
    if [ -L "$target_path" ]; then
        printf '%s\n' "Refusing to replace a symbolic link: $target_path" >&2
        return 1
    fi
    case "$target_kind" in
        file) [ -f "$target_path" ] || { printf '%s\n' "Expected a regular file target: $target_path" >&2; return 1; } ;;
        directory) [ -d "$target_path" ] || { printf '%s\n' "Expected a directory target: $target_path" >&2; return 1; }; assert_no_symlink_tree "$target_path" || return 1 ;;
        *) printf '%s\n' "Unknown target kind: $target_kind" >&2; return 1 ;;
    esac
}

assert_directory_container() {
    container_path=$1
    assert_path_chain "$container_path" || return 1
    path_exists "$container_path" || return 0
    if [ -L "$container_path" ] || [ ! -d "$container_path" ]; then
        printf '%s\n' "Expected a non-symbolic-link directory: $container_path" >&2
        return 1
    fi
}

normalize_absolute_path() {
    printf '%s\n' "$1" | awk -F/ '
        $0 !~ /^\// { exit 1 }
        {
            depth = 0
            for (i = 1; i <= NF; i++) {
                part = $i
                if (part == "" || part == ".") continue
                if (part == "..") {
                    if (depth > 0) depth--
                    continue
                }
                components[++depth] = part
            }
            if (depth == 0) {
                print "/"
                next
            }
            normalized = ""
            for (i = 1; i <= depth; i++) normalized = normalized "/" components[i]
            print normalized
        }
    '
}

presets_root=$script_dir/shared/roles/presets
external_presets_root=${HOME:+$HOME/.ai-vibecode-superpower/presets}
model_bindings_file=${HOME:+$HOME/.ai-vibecode-superpower/model-bindings.toml}
preset_manifest=$script_dir/shared/roles/presets.sha256

normalized_lf_sha256() {
    # LF 折叠：逐行去行尾 \r；GNU sed 对无尾换行输入不补 \n，与 ps1 字节折叠算法一致。
    if command -v sha256sum >/dev/null 2>&1; then
        sed 's/\r$//' "$1" | sha256sum | awk '{print $1}'
    else
        sed 's/\r$//' "$1" | shasum -a 256 | awk '{print $1}'
    fi
}

trim_ws() {
    printf '%s' "$1" | LC_ALL=C sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//'
}

# 解析结果的动态变量存取：变量名只由白名单键与整数索引拼出，值经赋值语句写入不做二次求值。
pset() {
    pset_value=$2
    eval "$1=\$pset_value"
}
pget() {
    eval "printf '%s' \"\${$1:-}\""
}

preset_fail() {
    if [ "${PRESET_QUIET:-0}" = 1 ]; then
        exit 1
    fi
    die "$1"
}

# ---- --update-role-manifest 维护模式：重写预设源 manifest，不执行安装 ----

if [ "${1:-}" = "--update-role-manifest" ]; then
    [ -d "$presets_root" ] || die "Missing presets root: $presets_root"
    um_bodies_root=$script_dir/shared/roles/bodies
    um_targets_file=$um_bodies_root/targets.txt
    um_tmp_manifest=$preset_manifest.tmp
    um_tmp_list=$(mktemp) || die 'Could not create temporary file.'
    um_tmp_files=$(mktemp) || { rm -f -- "$um_tmp_list"; die 'Could not create temporary file.'; }
    um_tmp_targets=$(mktemp) || { rm -f -- "$um_tmp_list" "$um_tmp_files"; die 'Could not create temporary file.'; }
    trap 'rm -f -- "$um_tmp_list" "$um_tmp_files" "$um_tmp_targets" "$um_tmp_manifest"' EXIT HUP INT TERM
    assert_target "$um_targets_file" file || die "Invalid shared role targets: $um_targets_file"
    [ -f "$um_targets_file" ] || die "Missing shared role targets: $um_targets_file"
    um_cr=$(printf '\r')
    sed "s/${um_cr}\$//" "$um_targets_file" > "$um_tmp_targets"
    [ -s "$um_tmp_targets" ] || die "Empty shared role targets: $um_targets_file"
    while IFS= read -r um_target || [ -n "$um_target" ]; do
        um_preset=${um_target%%/*}
        um_filename=${um_target##*/}
        um_id=${um_filename%.md}
        case "$um_preset" in
            ''|[!A-Za-z0-9]*|*[!A-Za-z0-9_-]*) die "Invalid shared role target: $um_target" ;;
        esac
        case "$um_id" in
            ''|[!A-Za-z0-9]*|*[!A-Za-z0-9_-]*) die "Invalid shared role target: $um_target" ;;
        esac
        [ "$um_target" = "$um_preset/roles/$um_id.md" ] || die "Invalid shared role target: $um_target"
        um_source=$um_bodies_root/$um_filename
        um_destination=$presets_root/$um_target
        assert_directory_container "$presets_root/$um_preset/roles" || die "Invalid preset roles directory: $um_preset"
        [ -d "$presets_root/$um_preset/roles" ] && [ -f "$presets_root/$um_preset/preset.toml" ] || die "Missing preset or roles directory: $um_preset"
        assert_target "$um_source" file || die "Invalid shared role body: $um_source"
        [ -f "$um_source" ] || die "Missing shared role body: $um_source"
        assert_target "$um_destination" file || die "Invalid shared role target: $um_destination"
    done < "$um_tmp_targets"
    while IFS= read -r um_target || [ -n "$um_target" ]; do
        um_source=$um_bodies_root/${um_target##*/}
        um_destination=$presets_root/$um_target
        if ! cmp -s "$um_source" "$um_destination"; then
            cp "$um_source" "$um_destination" || die "Could not synchronize shared role body: $um_target"
        fi
    done < "$um_tmp_targets"
    : > "$um_tmp_manifest"
    find "$presets_root" -mindepth 1 -maxdepth 1 -type d | LC_ALL=C sort > "$um_tmp_list"
    um_sources=0
    while IFS= read -r um_preset_path || [ -n "$um_preset_path" ]; do
        [ -n "$um_preset_path" ] || continue
        um_preset_name=$(basename -- "$um_preset_path")
        [ -f "$um_preset_path/preset.toml" ] || die "Preset missing preset.toml: $um_preset_path"
        find "$um_preset_path" -type f | LC_ALL=C sort > "$um_tmp_files"
        while IFS= read -r um_source_path || [ -n "$um_source_path" ]; do
            [ -n "$um_source_path" ] || continue
            um_rel=${um_source_path#"$um_preset_path/"}
            um_hash=$(normalized_lf_sha256 "$um_source_path")
            printf '%s  %s/%s\n' "$um_hash" "$um_preset_name" "$um_rel" >> "$um_tmp_manifest"
            um_sources=$((um_sources+1))
        done < "$um_tmp_files"
    done < "$um_tmp_list"
    [ "$um_sources" -gt 0 ] || die "No preset sources found under $presets_root"
    mv -- "$um_tmp_manifest" "$preset_manifest"
    printf '%s\n' "Preset manifest updated: $preset_manifest"
    exit 0
fi

# ---- 参数解析：支持 --external / --variants；client/preset 仍为位置参数 ----

external_presets=0
external_presets_prepared=0
skip_config=0
variants_spec=
variants_spec_set=0
positional_client=
preset_input=
while [ "$#" -gt 0 ]; do
    case "$1" in
        --external)
            external_presets=1
            shift
            ;;
        --skip-config)
            skip_config=1
            shift
            ;;
        --variants)
            [ "$#" -ge 2 ] || die "Missing value for $1 (expected all|default|<label>[,<label>...])"
            [ "$variants_spec_set" = 0 ] || die "$1 specified more than once"
            variants_spec=$2
            variants_spec_set=1
            shift 2
            ;;
        --variants=*)
            [ "$variants_spec_set" = 0 ] || die "--variants specified more than once"
            variants_spec=${1#*=}
            variants_spec_set=1
            shift
            ;;
        -h|--help)
            printf '%s\n' 'Usage: sh install.sh [--external] [--skip-config] [--variants all|default|<label>[,<label>...]] <codex|zcode> [preset]'
            exit 0
            ;;
        --)
            shift
            while [ "$#" -gt 0 ]; do
                if [ -z "$positional_client" ]; then
                    positional_client=$1
                elif [ -z "$preset_input" ]; then
                    preset_input=$1
                else
                    die "Unexpected argument: $1"
                fi
                shift
            done
            ;;
        -*)
            die "Unknown option: $1"
            ;;
        *)
            if [ -z "$positional_client" ]; then
                positional_client=$1
            elif [ -z "$preset_input" ]; then
                preset_input=$1
            else
                die "Unexpected argument: $1"
            fi
            shift
            ;;
    esac
done

# 显式空值（含仅空白）与未传等价：交互模式仍弹菜单，非交互模式装全部组。
if [ -z "$(printf '%s' "$variants_spec" | tr -d '[:space:]')" ]; then
    variants_spec=
    variants_spec_set=0
fi

# ---- 预设来源选择：交互模式且未指定预设时，先选内置/外置 ----

if [ -z "$preset_input" ] && [ "$external_presets" = 0 ] && [ -t 0 ]; then
    printf '%s\n' 'Select the preset source:' \
        "  1) Built-in ($presets_root) [default]" \
        "  2) External ($external_presets_root)"
    printf 'Enter number or name (b/e, q to quit): '
    read -r source_choice
    case "$source_choice" in
        [qQ]) exit 0 ;;
        ''|1|[bB]|[bB]uiltin) external_presets=0 ;;
        2|[eE]|[eE]xternal)
            if [ -z "$external_presets_root" ]; then
                die 'HOME is not set; cannot resolve external preset directory'
            fi
            external_presets=1
            preset_search_root=$external_presets_root
            if [ ! -d "$preset_search_root" ]; then
                mkdir -p "$preset_search_root" || die "Could not create external preset directory: $preset_search_root"
            fi
            printf 'External preset directory: %s\n' "$preset_search_root"
            external_presets_prepared=1
            ;;
        *) die "Invalid selection: $source_choice" ;;
    esac
fi

# ---- 客户端选择：位置参数优先；无参数且为交互终端时进入菜单；否则报用法并退出 ----

client=$positional_client
if [ -z "$client" ]; then
    if [ -t 0 ]; then
        printf '%s\n' 'Select the client to install:' '  1) Codex' '  2) ZCode'
        printf 'Enter number or name (q to quit): '
        read -r client_choice
        case "$client_choice" in
            1|[cC]odex) client=codex ;;
            2|[zZ][cC]ode) client=zcode ;;
            [qQ]) exit 0 ;;
            *) die "Invalid selection: $client_choice" ;;
        esac
    else
        die 'No client specified. Usage: sh install.sh <codex|zcode> [preset] [--external]'
    fi
fi
case "$client" in
    [cC]odex) client=codex ;;
    [zZ][cC]ode) client=zcode ;;
    *) die "Unknown client: $client (supported: codex|zcode)" ;;
esac

# ---- 按客户端装配来源 ----

shared_skills=$script_dir/shared/skills
has_config=0
case "$client" in
    codex)
        client_label=Codex
        home_env=CODEX_HOME
        default_home=.codex
        role_kind=toml
        host_section=codex
        default_preset=gpt
        placeholder=CODEX_HOME
        source_instructions=$script_dir/shared/global-instructions.md
        source_docs=$script_dir/codex-global-config/docs
        source_config=$script_dir/codex-global-config/config.toml
        source_model_provider_settings=$script_dir/codex-global-config/model-provider-settings.toml
        skill_assets_dir=$script_dir/codex-global-config/skill-assets
        skill_specs='agent-toolchain:shared project-doc-planner:shared project-exploration:shared requirements-analysis:shared technical-design:shared requirements-review:shared implementation-review:shared deep-dive-review:shared orchestrate-model-workflow:shared test-strategy:shared debugging-diagnosis:shared refactoring:shared performance-diagnosis:shared security-audit:shared'
        if [ "$skip_config" -eq 0 ]; then has_config=1; fi
        ;;
    zcode)
        [ "$skip_config" -eq 0 ] || die '--skip-config is only supported for Codex'
        client_label=ZCode
        home_env=ZCODE_HOME
        default_home=.zcode
        role_kind=md
        host_section=zcode
        default_preset=glm
        placeholder=ZCODE_HOME
        source_instructions=$script_dir/shared/global-instructions.md
        source_docs=$script_dir/zcode-global-config/docs
        skill_assets_dir=
        skill_specs='agent-toolchain:shared project-doc-planner:shared project-exploration:shared requirements-analysis:shared technical-design:shared requirements-review:shared implementation-review:shared deep-dive-review:shared orchestrate-model-workflow:shared test-strategy:shared debugging-diagnosis:shared refactoring:shared performance-diagnosis:shared security-audit:shared'
        ;;
esac

# provider 组选择只服务 ZCode；Codex 只使用精确键，其他取值直接报错。
if [ "$variants_spec_set" = 1 ] && [ "$host_section" != zcode ]; then
    for variants_token in $(printf '%s' "$variants_spec" | tr ',' ' '); do
        case "$variants_token" in
            all|default) ;;
            *) die "Provider variants are ZCode-only; --variants accepts all or default" ;;
        esac
    done
fi

skill_source_dir() {
    case "${1##*:}" in
        shared) printf '%s\n' "$shared_skills/${1%%:*}" ;;
        *) return 1 ;;
    esac
}

# ---- 预设（preset）解析与渲染 ----

# 受限 TOML 表头解析：仅允许 [zcode]、[codex]、[zcode.bindings]、[[<host>.role]]；引号表头与未知表统一报错。
parse_preset_header() {
    ph_line=$1
    if ! ph_result=$(printf '%s\n' "$ph_line" | LC_ALL=C awk '
        {
            line = $0
            n = length(line)
            if (substr(line, 1, 2) == "[[") { arr = 1; start = 3 } else { arr = 0; start = 2 }
            basic = 0; literal = 0
            for (pos = start; pos <= n; pos++) {
                c = substr(line, pos, 1)
                if (basic) { if (c == "\\") pos++; else if (c == "\"") basic = 0; continue }
                if (literal) { if (c == "\047") literal = 0; continue }
                if (c == "\"") { basic = 1; continue }
                if (c == "\047") { literal = 1; continue }
                if (c == "[") exit 1
                if (c == "]") {
                    closing = arr ? 2 : 1
                    rest = substr(line, pos + closing)
                    if (rest !~ /^[[:space:]]*(#.*)?$/) exit 1
                    header = substr(line, start, pos - start)
                    gsub(/^[[:space:]]+|[[:space:]]+$/, "", header)
                    if (header == "") exit 1
                    if (arr) {
                        # [[<host>.role]]：必须数组形式且 host 为合法标识（ps1:106 数组正则）
                        if (header !~ /^[A-Za-z][A-Za-z0-9_-]*\.role$/) exit 1
                        sub(/\.role$/, "", header)
                        print header; print 1; print "role"; exit 0
                    }
                    # [zcode.bindings]：仅 ZCode 预设可声明自动匹配目标。
                    if (header == "zcode.bindings") { print "zcode"; print 0; print "bindings"; exit 0 }
                    # [<host>]：必须单括号形式且 host ∈ {zcode, codex}（ps1:111 白名单）
                    if (header != "zcode" && header != "codex") exit 1
                    print header; print 0; print "host"; exit 0
                }
            }
            exit 1
        }
    '); then
        preset_fail "Unsupported preset table: $ph_line"
    fi
    PH_HOST=$(printf '%s\n' "$ph_result" | LC_ALL=C sed -n '1p')
    PH_ISROLE=$(printf '%s\n' "$ph_result" | LC_ALL=C sed -n '2p')
    PH_KIND=$(printf '%s\n' "$ph_result" | LC_ALL=C sed -n '3p')
}

# 基本标量解析：true/false（含类型标记）、裸词、带 \" \\ \n \t 转义的双引号字符串。
parse_preset_scalar() {
    ps_ctx=$2
    ps_v=$(trim_ws "$1")
    case "$ps_v" in
        true) PSV=true; PSB=1; return 0 ;;
        false) PSV=false; PSB=1; return 0 ;;
    esac
    if printf '%s' "$ps_v" | LC_ALL=C grep -Eq '^[A-Za-z][A-Za-z0-9_-]*$'; then
        PSV=$ps_v
        PSB=0
        return 0
    fi
    case "$ps_v" in
        '"'*'"')
            ps_inner=${ps_v#\"}
            ps_inner=${ps_inner%\"}
            if ! ps_decoded=$(printf '%sX' "$ps_inner" | LC_ALL=C awk -v ctx="$ps_ctx" '
                {
                    line = $0
                    out = ""
                    n = length(line)
                    i = 1
                    while (i <= n) {
                        c = substr(line, i, 1)
                        if (c == "\\") {
                            i++
                            if (i > n) { printf "Unterminated escape in %s\n", ctx > "/dev/stderr"; exit 1 }
                            e = substr(line, i, 1)
                            if (e == "\"") out = out "\""
                            else if (e == "\\") out = out "\\"
                            else if (e == "n") out = out "\n"
                            else if (e == "t") out = out "\t"
                            else { printf "Unsupported escape in %s: \\%s\n", ctx, e > "/dev/stderr"; exit 1 }
                        } else if (c == "\"") {
                            printf "Unescaped double quote in %s\n", ctx > "/dev/stderr"; exit 1
                        } else {
                            out = out c
                        }
                        i++
                    }
                    printf "%s", out
                }'); then
                preset_fail "Invalid preset string in $ps_ctx"
            fi
            PSV=${ps_decoded%X}
            PSB=0
            ;;
        *) preset_fail "Unsupported preset value in $ps_ctx: $ps_v" ;;
    esac
}

# 值解析：数组 [a, b] 逐元素走标量解析；结果经 PSV/PSB/PSC/PSE_<n> 返回。
parse_preset_value() {
    pv_ctx=$2
    pv_v=$(trim_ws "$1")
    PS_IS_ARRAY=0
    PSB=0
    PSC=0
    PSV=
    case "$pv_v" in
        '['*']')
            PS_IS_ARRAY=1
            pv_inner=${pv_v#\[}
            pv_inner=${pv_inner%]}
            pv_inner=$(trim_ws "$pv_inner")
            if [ -z "$pv_inner" ]; then
                return 0
            fi
            pv_joined=
            pv_rest=$pv_inner
            while [ -n "$pv_rest" ]; do
                pv_item=${pv_rest%%,*}
                case "$pv_rest" in
                    *,*) pv_rest=${pv_rest#*,} ;;
                    *) pv_rest= ;;
                esac
                PSC=$((PSC+1))
                parse_preset_scalar "$pv_item" "$pv_ctx item"
                pset "PSE_${PSC}" "$PSV"
                pset "PSE_B_${PSC}" "$PSB"
                if [ "$PSC" -eq 1 ]; then pv_joined=$PSV; else pv_joined="$pv_joined, $PSV"; fi
            done
            PSV=$pv_joined
            PSB=0
            ;;
        *)
            parse_preset_scalar "$pv_v" "$pv_ctx"
            ;;
    esac
}

# 解析 preset.toml 到 P_* 全局变量：SET 标志区分"键不存在"与"空值"。
read_preset() {
    rp_file=$1
    PRESET_QUIET=${PRESET_QUIET:-0}
    rp_bom=$(printf '\357\273\277')
    rp_first=1
    P_DESC_SET=0
    P_DESC=
    P_SECTION_COUNT=0
    P_ROLES=0
    P_HOST_zcode_SET=0
    P_HOST_codex_SET=0
    P_HOST_zcode_MODEL_SET=0
    P_HOST_codex_MODEL_SET=0
    P_BIND_COUNT=0
    P_BIND_SEEN_zcode=
    P_BIND_SEEN_codex=
    P_BIND_TABLE_zcode_SET=0
    P_BIND_TABLE_codex_SET=0
    rp_host=
    rp_role=
    rp_in_bindings=0

    while IFS= read -r rp_line || [ -n "$rp_line" ]; do
        if [ "$rp_first" = 1 ]; then
            rp_first=0
            rp_line=${rp_line#"$rp_bom"}
        fi
        rp_trim=$(trim_ws "$rp_line")
        if [ -z "$rp_trim" ]; then continue; fi
        case "$rp_trim" in '#'*) continue ;; esac
        case "$rp_trim" in
            '['*)
                parse_preset_header "$rp_trim"
                rp_host=$PH_HOST
                if [ "$PH_KIND" = bindings ]; then
                    if [ "$(pget "P_BIND_TABLE_${rp_host}_SET")" = 1 ]; then
                        preset_fail "Repeated preset table: $rp_trim"
                    fi
                    pset "P_BIND_TABLE_${rp_host}_SET" 1
                    rp_in_bindings=1
                    rp_role=
                    continue
                fi
                if [ "$(pget "P_HOST_${rp_host}_SET")" = 0 ]; then
                    pset "P_HOST_${rp_host}_SET" 1
                    P_SECTION_COUNT=$((P_SECTION_COUNT+1))
                fi
                rp_in_bindings=0
                if [ "$PH_ISROLE" = 1 ]; then
                    P_ROLES=$((P_ROLES+1))
                    rp_role=$P_ROLES
                    pset "P_R${rp_role}_HOST" "$rp_host"
                    for rp_init_key in id name description effort readonly model body color tools thoughtLevel model_reasoning_effort sandbox_mode skill_desc; do
                        pset "P_R${rp_role}_SET_${rp_init_key}" 0
                        pset "P_R${rp_role}_ARR_${rp_init_key}" 0
                    done
                    pset "P_R${rp_role}_BOOL_readonly" 0
                    pset "P_R${rp_role}_ARRN_tools" 0
                else
                    rp_role=
                fi
                continue
                ;;
        esac
        case "$rp_trim" in
            *=*) rp_key=$(trim_ws "${rp_trim%%=*}"); rp_value_raw=${rp_trim#*=} ;;
            *) preset_fail "Unsupported preset line in $rp_file: $rp_line" ;;
        esac
        if ! printf '%s' "$rp_key" | LC_ALL=C grep -Eq '^[A-Za-z][A-Za-z0-9_-]*$'; then
            preset_fail "Unsupported preset key in $rp_file: $rp_key"
        fi
        if [ -z "$rp_host" ]; then
            if [ "$rp_key" != description ]; then preset_fail "Unsupported preset root key: $rp_key"; fi
            if [ "$P_DESC_SET" = 1 ]; then preset_fail 'Repeated preset key: description'; fi
            parse_preset_scalar "$rp_value_raw" description
            P_DESC=$PSV
            P_DESC_SET=1
        elif [ "$rp_in_bindings" = 1 ]; then
            rp_seen=$(pget "P_BIND_SEEN_${rp_host}")
            case " $rp_seen " in
                *" $rp_key "*) preset_fail "Repeated preset binding key: $rp_host/$rp_key" ;;
            esac
            pset "P_BIND_SEEN_${rp_host}" "${rp_seen:+$rp_seen }$rp_key"
            parse_preset_value "$rp_value_raw" "$rp_host.bindings/$rp_key"
            if [ "$PS_IS_ARRAY" = 1 ]; then
                if [ "$PSC" -eq 0 ]; then
                    preset_fail "Preset binding target list is empty in [$rp_host.bindings]: $rp_key"
                fi
                rp_bind_count=$PSC
            else
                if [ "$PSB" = 1 ]; then
                    preset_fail "Preset binding target must be a string in [$rp_host.bindings]: $rp_key"
                fi
                rp_bind_count=1
            fi
            P_BIND_COUNT=$((P_BIND_COUNT+1))
            rp_bn=$P_BIND_COUNT
            pset "P_BIND_${rp_bn}_HOST" "$rp_host"
            pset "P_BIND_${rp_bn}_KEY" "$rp_key"
            pset "P_BIND_${rp_bn}_COUNT" "$rp_bind_count"
            if [ "$PS_IS_ARRAY" = 1 ]; then
                rp_bj=1
                while [ "$rp_bj" -le "$rp_bind_count" ]; do
                    rp_bval=$(pget "PSE_${rp_bj}")
                    rp_bbool=$(pget "PSE_B_${rp_bj}")
                    if [ "$rp_bbool" = 1 ]; then
                        preset_fail "Preset binding target must be a string in [$rp_host.bindings]: $rp_key"
                    fi
                    if [ -z "$rp_bval" ]; then
                        preset_fail "Empty preset binding target in [$rp_host.bindings]: $rp_key"
                    fi
                    pset "P_BIND_${rp_bn}_V_${rp_bj}" "$rp_bval"
                    rp_bj=$((rp_bj+1))
                done
            else
                if [ -z "$PSV" ]; then
                    preset_fail "Empty preset binding target in [$rp_host.bindings]: $rp_key"
                fi
                pset "P_BIND_${rp_bn}_V_1" "$PSV"
            fi
        elif [ -z "$rp_role" ]; then
            if [ "$rp_key" != model ]; then preset_fail "Unsupported preset key in [$rp_host]: $rp_key"; fi
            if [ "$(pget "P_HOST_${rp_host}_MODEL_SET")" = 1 ]; then preset_fail "Repeated preset key: $rp_host/$rp_key"; fi
            parse_preset_value "$rp_value_raw" "$rp_host/$rp_key"
            pset "P_HOST_${rp_host}_MODEL_SET" 1
            pset "P_HOST_${rp_host}_MODEL" "$PSV"
        else
            case "$rp_key" in
                id|name|description|effort|readonly|model|body|color|tools|thoughtLevel|model_reasoning_effort|sandbox_mode|skill_desc) ;;
                *) preset_fail "Unsupported preset role key in [$rp_host]: $rp_key" ;;
            esac
            if [ "$(pget "P_R${rp_role}_SET_${rp_key}")" = 1 ]; then preset_fail "Repeated preset key: $rp_host/$rp_key"; fi
            parse_preset_value "$rp_value_raw" "$rp_host/$rp_key"
            pset "P_R${rp_role}_SET_${rp_key}" 1
            pset "P_R${rp_role}_${rp_key}" "$PSV"
            if [ "$rp_key" = readonly ] && [ "$PS_IS_ARRAY" = 0 ] && [ "$PSB" = 1 ]; then pset "P_R${rp_role}_BOOL_readonly" 1; fi
            if [ "$PS_IS_ARRAY" = 1 ]; then
                pset "P_R${rp_role}_ARR_${rp_key}" 1
                pset "P_R${rp_role}_ARRN_${rp_key}" "$PSC"
                pv_j=1
                while [ "$pv_j" -le "$PSC" ]; do
                    pset "P_R${rp_role}_ELEM_${rp_key}_${pv_j}" "$(pget "PSE_${pv_j}")"
                    pv_j=$((pv_j+1))
                done
            fi
        fi
    done < "$rp_file"

    if [ "$P_DESC_SET" = 0 ]; then preset_fail "Preset description missing: $rp_file"; fi
    if [ "$P_SECTION_COUNT" = 0 ]; then preset_fail "Preset has no host section: $rp_file"; fi
    rp_bi=1
    while [ "$rp_bi" -le "$P_BIND_COUNT" ]; do
        rp_bhost=$(pget "P_BIND_${rp_bi}_HOST")
        if [ "$(pget "P_HOST_${rp_bhost}_SET")" != 1 ]; then
            preset_fail "Preset binding table [$rp_bhost.bindings] requires [$rp_bhost] section: $rp_file"
        fi
        rp_bi=$((rp_bi+1))
    done
}

# ---- 本地模型绑定：~/.ai-vibecode-superpower/model-bindings.toml（只读，不属于安装产物） ----

# 绑定值校验：两个宿主都拒绝空值、local: 前缀和控制字符；ZCode 另要求无空白的 providerId/modelId，Codex 只要求非空。
validate_model_binding_value() {
    vmbv_host=$1
    vmbv_value=$2
    vmbv_ctx=$3
    case "$vmbv_value" in
        local:*) die "Invalid model binding in $vmbv_ctx: value must not start with local:" ;;
    esac
    if [ -z "$vmbv_value" ]; then
        die "Invalid model binding in $vmbv_ctx: value must not be empty"
    fi
    # 固定 C locale 按 UTF-8 字节识别 Unicode Cc 和 White_Space，ENVIRON 保留原始反斜杠和换行。
    if ! vmbv_invalid=$(MODEL_BINDING_VALUE="$vmbv_value" MODEL_BINDING_HOST="$vmbv_host" LC_ALL=C awk '
        BEGIN {
            value = ENVIRON["MODEL_BINDING_VALUE"]
            if (value ~ /[[:cntrl:]]/ || value ~ /\302[\200-\237]/) print "control characters"
            else if (ENVIRON["MODEL_BINDING_HOST"] == "zcode" &&
                     value ~ / |\302\240|\341\232\200|\342\200[\200-\212]|\342\200\250|\342\200\251|\342\200\257|\342\201\237|\343\200\200/) print "whitespace"
        }
    '); then
        die "Could not validate model binding in $vmbv_ctx"
    fi
    if [ -n "$vmbv_invalid" ]; then
        die "Invalid model binding in $vmbv_ctx: value must not contain $vmbv_invalid"
    fi
    if [ "$vmbv_host" = zcode ]; then
        case "$vmbv_value" in
            */*) ;;
            *) die "Invalid model binding in $vmbv_ctx: value must be providerId/modelId" ;;
        esac
        vmbv_provider=${vmbv_value%%/*}
        vmbv_model=${vmbv_value#*/}
        if [ -z "$vmbv_provider" ] || [ -z "$vmbv_model" ]; then
            die "Invalid model binding in $vmbv_ctx: providerId and modelId must be non-empty"
        fi
        if [ "$vmbv_provider" = '<your-glm-plan>' ] || [ "$vmbv_provider" = '<your-deepseek-provider>' ] ||
           [ "$vmbv_provider" = '<provider-a>' ] || [ "$vmbv_provider" = '<provider-b>' ] ||
           [ "$vmbv_model" = '<your-deepseek-model>' ]; then
            die "Invalid model binding in $vmbv_ctx: replace the example placeholder with the actual providerId/modelId from ZCode Picker"
        fi
    fi
}

# 按行解析绑定文件；只保存当前宿主小节的 key/value/行号，另一小节仅做结构校验。
# key 允许 '-'，不能直接拼进 shell 变量名，故按序号保存并以 mb_find_binding 查询。
mb_find_binding() {
    MB_FOUND=0
    MB_FOUND_VALUE=
    MB_FOUND_LINE=
    MB_FOUND_SOURCE=
    MB_FOUND_AUTO=0
    mbf_idx=1
    while [ "$mbf_idx" -le "${MB_COUNT:-0}" ]; do
        if [ "$(pget "MB_KEY_${mbf_idx}")" = "$1" ]; then
            MB_FOUND=1
            MB_FOUND_VALUE=$(pget "MB_VAL_${mbf_idx}"; printf X)
            MB_FOUND_VALUE=${MB_FOUND_VALUE%X}
            MB_FOUND_LINE=$(pget "MB_LINE_${mbf_idx}")
            MB_FOUND_SOURCE=$(pget "MB_SOURCE_${mbf_idx}")
            MB_FOUND_AUTO=$(pget "MB_AUTO_${mbf_idx}")
            return 0
        fi
        mbf_idx=$((mbf_idx+1))
    done
    return 1
}

read_model_bindings() {
    mb_file=$1
    mb_target_host=$2
    MB_COUNT=0
    MB_SEEN_KEYS_zcode=
    MB_SEEN_KEYS_codex=
    mb_seen_table_zcode=0
    mb_seen_table_codex=0
    mb_section=
    mb_lineno=0
    mb_bom=$(printf '\357\273\277')
    mb_first=1
    while IFS= read -r mb_line || [ -n "$mb_line" ]; do
        mb_lineno=$((mb_lineno+1))
        if [ "$mb_first" = 1 ]; then
            mb_first=0
            mb_line=${mb_line#"$mb_bom"}
        fi
        mb_trim=$(trim_ws "$mb_line")
        if [ -z "$mb_trim" ]; then continue; fi
        case "$mb_trim" in '#'*) continue ;; esac
        case "$mb_trim" in
            '['*)
                case "$mb_trim" in
                    '[zcode]')
                        if [ "$mb_seen_table_zcode" = 1 ]; then
                            die "Repeated model binding table in $mb_file:$mb_lineno: $mb_trim"
                        fi
                        mb_seen_table_zcode=1
                        mb_section=zcode
                        ;;
                    '[codex]')
                        if [ "$mb_seen_table_codex" = 1 ]; then
                            die "Repeated model binding table in $mb_file:$mb_lineno: $mb_trim"
                        fi
                        mb_seen_table_codex=1
                        mb_section=codex
                        ;;
                    *) die "Unsupported model binding table in $mb_file:$mb_lineno: $mb_trim" ;;
                esac
                continue
                ;;
        esac
        if [ -z "$mb_section" ]; then
            die "Unsupported model binding line in $mb_file:$mb_lineno: $mb_trim (expected [zcode] or [codex] section first)"
        fi
        case "$mb_trim" in
            *=*) mb_key=$(trim_ws "${mb_trim%%=*}"); mb_value_raw=${mb_trim#*=} ;;
            *) die "Unsupported model binding line in $mb_file:$mb_lineno: $mb_trim" ;;
        esac
        if ! printf '%s' "$mb_key" | LC_ALL=C grep -Eq '^[A-Za-z][A-Za-z0-9_-]*$'; then
            die "Unsupported model binding key in $mb_file:$mb_lineno: $mb_key"
        fi
        mb_seen=$(pget "MB_SEEN_KEYS_${mb_section}")
        case " $mb_seen " in
            *" $mb_key "*) die "Repeated model binding key in $mb_file:$mb_lineno: $mb_section/$mb_key" ;;
        esac
        pset "MB_SEEN_KEYS_${mb_section}" "${mb_seen:+$mb_seen }$mb_key"
        mb_value_trim=$(trim_ws "$mb_value_raw")
        case "$mb_value_trim" in
            '"'*'"') ;;
            *) die "Model binding value must be a double-quoted string in $mb_file:$mb_lineno: $mb_section/$mb_key" ;;
        esac
        PRESET_QUIET=0
        parse_preset_scalar "$mb_value_raw" "$mb_file:$mb_lineno ($mb_section/$mb_key)"
        if [ "$mb_section" = "$mb_target_host" ]; then
            MB_COUNT=$((MB_COUNT+1))
            pset "MB_KEY_${MB_COUNT}" "$mb_key"
            pset "MB_VAL_${MB_COUNT}" "$PSV"
            pset "MB_LINE_${MB_COUNT}" "$mb_lineno"
            pset "MB_SOURCE_${MB_COUNT}" "$mb_file:$mb_lineno"
            pset "MB_AUTO_${MB_COUNT}" 0
        fi
    done < "$mb_file"
}

# 追加有效绑定（显式或自动解析）；source 用于校验错误定位。
mb_add_binding() {
    MB_COUNT=$((MB_COUNT+1))
    pset "MB_KEY_${MB_COUNT}" "$1"
    pset "MB_VAL_${MB_COUNT}" "$2"
    pset "MB_LINE_${MB_COUNT}" 0
    pset "MB_SOURCE_${MB_COUNT}" "$3"
    pset "MB_AUTO_${MB_COUNT}" "$4"
}

# 读取预设 [zcode.bindings] 中某个 local key 的有序匹配目标（PBK_INDEX / PBK_COUNT）。
get_preset_binding_targets() {
    gpb_host=$1
    gpb_key=$2
    PBK_INDEX=0
    PBK_COUNT=0
    gpb_i=1
    while [ "$gpb_i" -le "${P_BIND_COUNT:-0}" ]; do
        if [ "$(pget "P_BIND_${gpb_i}_HOST")" = "$gpb_host" ] &&
           [ "$(pget "P_BIND_${gpb_i}_KEY")" = "$gpb_key" ]; then
            PBK_INDEX=$gpb_i
            PBK_COUNT=$(pget "P_BIND_${gpb_i}_COUNT")
            return 0
        fi
        gpb_i=$((gpb_i+1))
    done
    return 0
}

# 从 ZCode 本机 JSON 配置提取 providerId/modelId 候选，不读取或输出其他字段。
# mode=provider_config 读取 providerConfigRules.providerRules（modelOrder 优先，personalModelIds 其次，
# 规则未列出模型时回退 modelConfigRules.providerModelRules）；mode=config 读取 config.json 的 provider/models。
zcode_extract_candidates() {
    zec_file=$1
    zec_mode=$2
    zec_out=$3
    zec_paths=$render_dir/zcode-json-paths.tsv
    zec_err=$render_dir/zcode-json-error.txt
    : > "$zec_paths"
    : > "$zec_err"
    if ! JSON_FILE=$zec_file EXTRACT_MODE=$zec_mode LC_ALL=C awk '
        function fail(msg) {
            print msg > "/dev/stderr"
            exit 1
        }
        function skip_ws(   c) {
            while (pos <= n) {
                c = substr(src, pos, 1)
                if (c == " " || c == "\t" || c == "\r" || c == "\n") pos++
                else break
            }
        }
        function parse_string(   c, e, out, hex, code, i, ch, v) {
            if (substr(src, pos, 1) != "\"") fail("expected string at offset " pos)
            pos++
            out = ""
            while (pos <= n) {
                c = substr(src, pos, 1)
                if (c == "\\") {
                    pos++
                    if (pos > n) fail("unterminated escape")
                    e = substr(src, pos, 1)
                    if (e == "\"") out = out "\""
                    else if (e == "\\") out = out "\\"
                    else if (e == "/") out = out "/"
                    else if (e == "b") out = out sprintf("%c", 8)
                    else if (e == "f") out = out sprintf("%c", 12)
                    else if (e == "n") out = out "\n"
                    else if (e == "r") out = out "\r"
                    else if (e == "t") out = out "\t"
                    else if (e == "u") {
                        hex = substr(src, pos + 1, 4)
                        if (length(hex) != 4 || hex !~ /^[0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f]$/) fail("bad unicode escape")
                        pos += 4
                        code = 0
                        for (i = 1; i <= 4; i++) {
                            ch = tolower(substr(hex, i, 1))
                            v = index("0123456789abcdef", ch)
                            code = code * 16 + (v - 1)
                        }
                        if (code < 128) out = out sprintf("%c", code)
                        else out = out "?"
                    } else fail("unsupported escape: " e)
                    pos++
                } else if (c == "\"") {
                    pos++
                    return out
                } else {
                    out = out c
                    pos++
                }
            }
            fail("unterminated string")
        }
        function sanitize(value) {
            gsub(/\t/, " ", value)
            gsub(/\r/, " ", value)
            gsub(/\n/, " ", value)
            return value
        }
        # 只输出提取候选需要的 JSON 路径，避免把无关配置值（含凭据）写入临时文件。
        function wanted(kind, path,   m, p) {
            m = split(path, p, US)
            if (extract_mode == "provider_config") {
                if (kind == "S" && m == 5 && p[1] == "config" && p[2] == "providerConfigRules" && p[3] == "providerRules" && p[5] == "providerId") return 1
                if (kind == "S" && m == 7 && p[1] == "config" && p[2] == "providerConfigRules" && p[3] == "providerRules" && p[5] == "config" && (p[6] == "modelOrder" || p[6] == "personalModelIds")) return 1
                if (kind == "S" && m == 5 && p[1] == "config" && p[2] == "modelConfigRules" && p[3] == "providerModelRules" && (p[5] == "providerId" || p[5] == "modelId")) return 1
                if (kind == "V" && m == 7 && p[1] == "config" && p[2] == "modelConfigRules" && p[3] == "providerModelRules" && p[5] == "config" && p[6] == "enabled") return 1
                return 0
            }
            if (extract_mode == "config") {
                if (kind == "K" && m == 2 && p[1] == "provider") return 1
                if (kind == "K" && m == 4 && p[1] == "provider" && p[3] == "models") return 1
                if (kind == "V" && m == 3 && p[1] == "provider" && p[3] == "enabled") return 1
                if ((kind == "S" || kind == "V") && m == 3 && p[1] == "provider" && p[3] == "systemDisabledReason") return 1
            }
            return 0
        }
        function emit_string(path, value) {
            if (!wanted("S", path)) return
            print "S\t" sanitize(path) "\t" sanitize(value)
        }
        function emit_key(path) {
            if (!wanted("K", path)) return
            print "K\t" sanitize(path)
        }
        function parse_value(path,   c, start, lit, v) {
            skip_ws()
            c = substr(src, pos, 1)
            if (c == "{") { parse_object(path); return }
            if (c == "[") { parse_array(path); return }
            if (c == "\"") { v = parse_string(); emit_string(path, v); return }
            start = pos
            while (pos <= n) {
                c = substr(src, pos, 1)
                if (c == "," || c == "}" || c == "]" || c == " " || c == "\t" || c == "\r" || c == "\n") break
                pos++
            }
            lit = substr(src, start, pos - start)
            if (lit == "") fail("expected value at offset " pos)
            if (wanted("V", path)) print "V\t" sanitize(path) "\t" sanitize(lit)
        }
        function parse_object(path,   key, child, c) {
            pos++
            skip_ws()
            if (substr(src, pos, 1) == "}") { pos++; return }
            while (1) {
                skip_ws()
                key = parse_string()
                child = (path == "" ? key : path US key)
                emit_key(child)
                skip_ws()
                if (substr(src, pos, 1) != ":") fail("expected colon at offset " pos)
                pos++
                parse_value(child)
                skip_ws()
                c = substr(src, pos, 1)
                if (c == ",") { pos++; continue }
                if (c == "}") { pos++; return }
                fail("expected comma or closing brace at offset " pos)
            }
        }
        function parse_array(path,   idx, c, child) {
            pos++
            skip_ws()
            if (substr(src, pos, 1) == "]") { pos++; return }
            idx = 0
            while (1) {
                child = path US "[" idx "]"
                parse_value(child)
                idx++
                skip_ws()
                c = substr(src, pos, 1)
                if (c == ",") { pos++; continue }
                if (c == "]") { pos++; return }
                fail("expected comma or closing bracket at offset " pos)
            }
        }
        BEGIN {
            US = sprintf("%c", 31)
            extract_mode = ENVIRON["EXTRACT_MODE"]
            file = ENVIRON["JSON_FILE"]
            count = 0
            while ((getline line < file) > 0) {
                if (count == 0) sub(/^\357\273\277/, "", line)
                src = (count == 0 ? line : src "\n" line)
                count++
            }
            close(file)
            if (count == 0) fail("empty JSON")
            n = length(src)
            pos = 1
            parse_value("")
            skip_ws()
            if (pos <= n) fail("trailing data at offset " pos)
        }
    ' > "$zec_paths" 2> "$zec_err"; then
        zec_msg=$(sed -n '1p' "$zec_err")
        [ -n "$zec_msg" ] || zec_msg='invalid JSON'
        die "Could not parse ZCode provider config: $zec_file: $zec_msg"
    fi
    if ! LC_ALL=C awk -v mode="$zec_mode" '
        BEGIN { US = sprintf("%c", 31); FS = "\t" }
        $1 == "S" || $1 == "V" || $1 == "K" {
            path = $2
            val = $3
            m = split(path, p, US)
            if (mode == "provider_config") {
                if ($1 == "S" && m == 5 && p[1] == "config" && p[2] == "providerConfigRules" && p[3] == "providerRules" && p[5] == "providerId") {
                    idx = p[4]; gsub(/^\[|\]$/, "", idx)
                    pr_pid[idx] = val
                    if (idx + 0 > pr_max) pr_max = idx + 0
                } else if ($1 == "S" && m == 7 && p[1] == "config" && p[2] == "providerConfigRules" && p[3] == "providerRules" && p[5] == "config" && p[6] == "modelOrder") {
                    idx = p[4]; gsub(/^\[|\]$/, "", idx)
                    j = p[7]; gsub(/^\[|\]$/, "", j)
                    pr_models[idx, "o", j + 0] = val
                    if (j + 0 > pr_om[idx]) pr_om[idx] = j + 0
                } else if ($1 == "S" && m == 7 && p[1] == "config" && p[2] == "providerConfigRules" && p[3] == "providerRules" && p[5] == "config" && p[6] == "personalModelIds") {
                    idx = p[4]; gsub(/^\[|\]$/, "", idx)
                    j = p[7]; gsub(/^\[|\]$/, "", j)
                    pr_models[idx, "p", j + 0] = val
                    if (j + 0 > pr_pm[idx]) pr_pm[idx] = j + 0
                } else if ($1 == "S" && m == 5 && p[1] == "config" && p[2] == "modelConfigRules" && p[3] == "providerModelRules" && p[5] == "providerId") {
                    idx = p[4]; gsub(/^\[|\]$/, "", idx)
                    mc_pid[idx] = val
                    if (idx + 0 > mc_max) mc_max = idx + 0
                } else if ($1 == "S" && m == 5 && p[1] == "config" && p[2] == "modelConfigRules" && p[3] == "providerModelRules" && p[5] == "modelId") {
                    idx = p[4]; gsub(/^\[|\]$/, "", idx)
                    mc_mid[idx] = val
                } else if ($1 == "V" && m == 7 && p[1] == "config" && p[2] == "modelConfigRules" && p[3] == "providerModelRules" && p[5] == "config" && p[6] == "enabled") {
                    idx = p[4]; gsub(/^\[|\]$/, "", idx)
                    mc_enabled[idx] = val
                }
            } else if (mode == "config") {
                if ($1 == "K" && m == 2 && p[1] == "provider") {
                    if (!(p[2] in cfg_seen)) { cfg_seen[p[2]] = 1; cfg_order[++cfg_np] = p[2] }
                } else if ($1 == "K" && m == 4 && p[1] == "provider" && p[3] == "models") {
                    pid = p[2]; mid = p[4]
                    if (!((pid, mid) in cfg_mseen)) { cfg_mseen[pid, mid] = 1; cfg_models[pid, ++cfg_mc[pid]] = mid }
                } else if ($1 == "V" && m == 3 && p[1] == "provider" && p[3] == "enabled" && val == "false") {
                    cfg_disabled[p[2]] = 1
                } else if (($1 == "S" || $1 == "V") && m == 3 && p[1] == "provider" && p[3] == "systemDisabledReason" && val != "" && val != "null") {
                    cfg_disabled[p[2]] = 1
                }
            }
        }
        END {
            if (mode == "provider_config") {
                for (i = 0; i <= pr_max; i++) {
                    pid = pr_pid[i]
                    if (pid == "") continue
                    delete seen
                    delete models
                    k = 0
                    for (j = 0; j <= pr_om[i]; j++) {
                        mid = pr_models[i, "o", j]
                        if (mid != "" && !(mid in seen)) { seen[mid] = 1; models[++k] = mid }
                    }
                    for (j = 0; j <= pr_pm[i]; j++) {
                        mid = pr_models[i, "p", j]
                        if (mid != "" && !(mid in seen)) { seen[mid] = 1; models[++k] = mid }
                    }
                    if (k == 0) {
                        for (t = 0; t <= mc_max; t++) {
                            if (mc_pid[t] == pid && mc_mid[t] != "" && mc_enabled[t] != "false" && !(mc_mid[t] in seen)) {
                                seen[mc_mid[t]] = 1; models[++k] = mc_mid[t]
                            }
                        }
                    }
                    for (j = 1; j <= k; j++) print pid "\t" models[j]
                }
            } else if (mode == "config") {
                for (i = 1; i <= cfg_np; i++) {
                    pid = cfg_order[i]
                    if (pid in cfg_disabled) continue
                    for (j = 1; j <= cfg_mc[pid]; j++) print pid "\t" cfg_models[pid, j]
                }
            }
        }
    ' "$zec_paths" > "$zec_out"; then
        die "Could not read ZCode provider config: $zec_file"
    fi
    rm -f -- "$zec_paths" "$zec_err"
}

# 在候选 TSV 中按预设顺序匹配目标 modelId（大小写不敏感、精确匹配）；结果放 ZSC_*。
zcode_search_candidates() {
    zsc_file=$1
    ZSC_FOUND=0
    ZSC_MATCHES=
    ZSC_TARGET=
    ZSC_COUNT=0
    zsc_i=1
    while [ "$zsc_i" -le "$PBK_COUNT" ]; do
        zsc_target=$(pget "P_BIND_${PBK_INDEX}_V_${zsc_i}")
        zsc_matches=$(LC_ALL=C awk -F '\t' -v target="$zsc_target" '
            BEGIN { tl = tolower(target) }
            tolower($2) == tl {
                pair = $1 "/" $2
                if (!(pair in seen)) { seen[pair] = 1; print pair }
            }
        ' "$zsc_file")
        if [ -n "$zsc_matches" ]; then
            ZSC_FOUND=1
            ZSC_MATCHES=$zsc_matches
            ZSC_TARGET=$zsc_target
            ZSC_COUNT=$(printf '%s\n' "$zsc_matches" | LC_ALL=C awk 'END { print NR }')
            return 0
        fi
        zsc_i=$((zsc_i+1))
    done
    return 0
}

# 为缺失的 local:<key> 从 ZCode 本机 provider 配置解析实际 providerId/modelId。
# 显式绑定文件优先；交互环境多候选时询问，非交互报错，不猜测；结果不写回绑定文件。
AUTO_RESOLVE_NOTES=
auto_resolve_model_bindings() {
    arm_keys=$1
    AUTO_RESOLVE_NOTES=
    [ "$rmb_host" = zcode ] || return 0
    arm_primary=$client_home/v2/provider_config.json
    arm_secondary=$client_home/v2/config.json
    arm_primary_loaded=0
    arm_secondary_loaded=0
    arm_notices=
    arm_unresolved=
    for arm_key in $arm_keys; do
        get_preset_binding_targets "$rmb_host" "$arm_key"
        if [ "$PBK_COUNT" -eq 0 ]; then
            arm_unresolved="${arm_unresolved:+$arm_unresolved; }$arm_key (no [zcode.bindings] match target)"
            continue
        fi
        ZSC_FOUND=0
        arm_source_used=
        if [ -f "$arm_primary" ]; then
            if [ "$arm_primary_loaded" = 0 ]; then
                zcode_extract_candidates "$arm_primary" provider_config "$render_dir/zcode-provider-config-candidates.tsv"
                arm_primary_loaded=1
            fi
            zcode_search_candidates "$render_dir/zcode-provider-config-candidates.tsv"
            if [ "$ZSC_FOUND" = 1 ]; then arm_source_used=$arm_primary; fi
        fi
        if [ "$ZSC_FOUND" = 0 ] && [ -f "$arm_secondary" ]; then
            if [ "$arm_secondary_loaded" = 0 ]; then
                zcode_extract_candidates "$arm_secondary" config "$render_dir/zcode-config-candidates.tsv"
                arm_secondary_loaded=1
            fi
            zcode_search_candidates "$render_dir/zcode-config-candidates.tsv"
            if [ "$ZSC_FOUND" = 1 ]; then arm_source_used=$arm_secondary; fi
        fi
        if [ "$ZSC_FOUND" = 0 ]; then
            arm_targets_display=
            arm_ti=1
            while [ "$arm_ti" -le "$PBK_COUNT" ]; do
                arm_tv=$(pget "P_BIND_${PBK_INDEX}_V_${arm_ti}")
                arm_targets_display="${arm_targets_display:+$arm_targets_display, }$arm_tv"
                arm_ti=$((arm_ti+1))
            done
            arm_unresolved="${arm_unresolved:+$arm_unresolved; }$arm_key (no configured ZCode provider matches: $arm_targets_display)"
            continue
        fi
        arm_sel_value=
        if [ "$ZSC_COUNT" -eq 1 ]; then
            arm_sel_value=$ZSC_MATCHES
        elif [ -t 0 ]; then
            printf "Multiple ZCode providers match model binding '%s' (model '%s'):\n" "$arm_key" "$ZSC_TARGET"
            arm_ci=1
            while [ "$arm_ci" -le "$ZSC_COUNT" ]; do
                arm_pair=$(printf '%s\n' "$ZSC_MATCHES" | LC_ALL=C awk -v n="$arm_ci" 'NR == n { print }')
                printf '  %s) %s\n' "$arm_ci" "$arm_pair"
                arm_ci=$((arm_ci+1))
            done
            while :; do
                printf 'Select provider for %s (number, empty = cancel): ' "$arm_key"
                if ! IFS= read -r arm_choice; then arm_choice=; fi
                case "$arm_choice" in
                    '') die "No provider selected for model binding '$arm_key' in $rmb_file [$rmb_host]" ;;
                    *[!0-9]*) printf 'Invalid selection: %s\n' "$arm_choice"; continue ;;
                esac
                arm_choice_orig=$arm_choice
                while [ "${arm_choice#0}" != "$arm_choice" ]; do arm_choice=${arm_choice#0}; done
                if [ -z "$arm_choice" ] || [ "${#arm_choice}" -gt 4 ] ||
                   [ "$arm_choice" -lt 1 ] || [ "$arm_choice" -gt "$ZSC_COUNT" ]; then
                    printf 'Invalid selection: %s\n' "$arm_choice_orig"
                    continue
                fi
                arm_sel_value=$(printf '%s\n' "$ZSC_MATCHES" | LC_ALL=C awk -v n="$arm_choice" 'NR == n { print }')
                break
            done
        else
            arm_msg="Multiple ZCode providers match model binding '$arm_key' (model '$ZSC_TARGET'):"
            arm_ci=1
            while [ "$arm_ci" -le "$ZSC_COUNT" ]; do
                arm_pair=$(printf '%s\n' "$ZSC_MATCHES" | LC_ALL=C awk -v n="$arm_ci" 'NR == n { print }')
                arm_msg="$arm_msg
  - $arm_pair"
                arm_ci=$((arm_ci+1))
            done
            arm_msg="$arm_msg
Set $arm_key explicitly in $rmb_file [$rmb_host] and rerun."
            die "$arm_msg"
        fi
        arm_auto_source="$arm_source_used (auto-detected)"
        validate_model_binding_value "$rmb_host" "$arm_sel_value" "$arm_auto_source ($rmb_host/$arm_key)"
        mb_add_binding "$arm_key" "$arm_sel_value" "$arm_auto_source" 1
        if [ -z "$arm_notices" ]; then
            arm_notices="  $arm_key -> $arm_sel_value (from $arm_source_used)"
        else
            arm_notices="$arm_notices
  $arm_key -> $arm_sel_value (from $arm_source_used)"
        fi
    done
    if [ -n "$arm_notices" ]; then
        printf 'Auto-resolved model bindings:\n%s\n' "$arm_notices"
    fi
    AUTO_RESOLVE_NOTES=$arm_unresolved
}

# 选择角色覆盖值或宿主默认值；哨兵保留命令替换末尾的换行供校验。
get_binding_effective_model() {
    RMB_EFFECTIVE=
    if [ "$(pget "P_R${1}_SET_model")" = 1 ]; then
        RMB_EFFECTIVE=$(pget "P_R${1}_model"; printf X)
    elif [ "$(pget "P_HOST_${2}_MODEL_SET")" = 1 ]; then
        RMB_EFFECTIVE=$(pget "P_HOST_${2}_MODEL"; printf X)
    else
        return 0
    fi
    RMB_EFFECTIVE=${RMB_EFFECTIVE%X}
}

# 遍历当前宿主角色收集 local:<key>，解析绑定并回写角色 model；缺失或非法一律报错，不回退。
resolve_model_bindings() {
    rmb_host=$host_section
    rmb_file=$model_bindings_file
    rmb_required=
    rmb_role=1
    while [ "$rmb_role" -le "$P_ROLES" ]; do
        if [ "$(pget "P_R${rmb_role}_HOST")" = "$rmb_host" ]; then
            get_binding_effective_model "$rmb_role" "$rmb_host"
            case "$RMB_EFFECTIVE" in
                local:*)
                    rmb_key=${RMB_EFFECTIVE#local:}
                    case "$rmb_key" in
                        ''|[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz]*|*[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-]*)
                            die "Invalid local model reference in $preset_file: $RMB_EFFECTIVE (expected local:<key>)" ;;
                    esac
                    pset "P_R${rmb_role}_LOCAL_KEY" "$rmb_key"
                    case " $rmb_required " in
                        *" $rmb_key "*) ;;
                        *) rmb_required="${rmb_required:+$rmb_required }$rmb_key" ;;
                    esac
                    ;;
                *)
                    pset "P_R${rmb_role}_LOCAL_KEY" ""
                    ;;
            esac
        fi
        rmb_role=$((rmb_role+1))
    done
    rmb_bi=1
    while [ "$rmb_bi" -le "${P_BIND_COUNT:-0}" ]; do
        if [ "$(pget "P_BIND_${rmb_bi}_HOST")" = "$rmb_host" ]; then
            rmb_bkey=$(pget "P_BIND_${rmb_bi}_KEY")
            case " $rmb_required " in
                *" $rmb_bkey "*) ;;
                *) die "Preset binding match [$rmb_host/$rmb_bkey] references no local:$rmb_bkey role in $preset_file" ;;
            esac
        fi
        rmb_bi=$((rmb_bi+1))
    done
    [ -n "$rmb_required" ] || return 0
    rmb_key_list=
    for rmb_key in $rmb_required; do
        rmb_key_list="${rmb_key_list:+$rmb_key_list, }$rmb_key"
    done
    if [ -z "$rmb_file" ]; then
        die "Cannot resolve model bindings file: HOME is not set (required keys in [$rmb_host]: $rmb_key_list)"
    fi
    rmb_file_exists=0
    if [ -f "$rmb_file" ]; then
        rmb_file_exists=1
        read_model_bindings "$rmb_file" "$rmb_host"
    else
        MB_COUNT=0
        if [ "$rmb_host" != zcode ]; then
            die "Model bindings file not found: $rmb_file (required keys in [$rmb_host]: $rmb_key_list)"
        fi
    fi
    rmb_missing_list=
    rmb_missing=
    for rmb_key in $rmb_required; do
        if ! mb_find_binding "$rmb_key"; then
            rmb_missing_list="${rmb_missing_list:+$rmb_missing_list }$rmb_key"
            rmb_missing="${rmb_missing:+$rmb_missing, }$rmb_key"
        fi
    done
    if [ -n "$rmb_missing_list" ]; then
        if [ "$rmb_host" = zcode ]; then
            auto_resolve_model_bindings "$rmb_missing_list"
        else
            AUTO_RESOLVE_NOTES=
        fi
        rmb_missing_list=
        rmb_missing=
        for rmb_key in $rmb_required; do
            if ! mb_find_binding "$rmb_key"; then
                rmb_missing_list="${rmb_missing_list:+$rmb_missing_list }$rmb_key"
                rmb_missing="${rmb_missing:+$rmb_missing, }$rmb_key"
            fi
        done
        if [ -n "$rmb_missing" ]; then
            if [ "$rmb_file_exists" = 1 ]; then
                if [ "$rmb_host" = zcode ]; then
                    die "Missing model binding keys in $rmb_file [$rmb_host]: $rmb_missing; ZCode auto-discovery could not resolve: $AUTO_RESOLVE_NOTES"
                fi
                die "Missing model binding keys in $rmb_file [$rmb_host]: $rmb_missing"
            fi
            die "Model bindings file not found: $rmb_file (required keys in [$rmb_host]: $rmb_key_list); ZCode auto-discovery could not resolve: $AUTO_RESOLVE_NOTES"
        fi
    fi
    collect_model_variants
    select_model_variants
    rmb_role=1
    while [ "$rmb_role" -le "$P_ROLES" ]; do
        if [ "$(pget "P_R${rmb_role}_HOST")" = "$rmb_host" ]; then
            get_binding_effective_model "$rmb_role" "$rmb_host"
            case "$RMB_EFFECTIVE" in
                local:*)
                    rmb_key=${RMB_EFFECTIVE#local:}
                    rmb_bind_key=$rmb_key
                    if [ -n "$SEL_SINGLE_LABEL" ]; then rmb_bind_key="${rmb_key}_${SEL_SINGLE_LABEL}"; fi
                    if ! mb_find_binding "$rmb_bind_key"; then
                        die "Missing model binding key in $rmb_file [$rmb_host]: $rmb_bind_key"
                    fi
                    # 只校验被选中组：默认组未选中时其角色不渲染，值仅用于副本标注。
                    if [ -z "$SEL_LABELS" ] || [ "$SEL_DEFAULT" = 1 ]; then
                        validate_model_binding_value "$rmb_host" "$MB_FOUND_VALUE" "$MB_FOUND_SOURCE ($rmb_host/$rmb_bind_key)"
                    fi
                    pset "P_R${rmb_role}_model" "$MB_FOUND_VALUE"
                    pset "P_R${rmb_role}_SET_model" 1
                    # 多组安装但未选中默认组时，变体化角色只在 label 副本中渲染。
                    if [ -n "$SEL_LABELS" ] && [ "$SEL_DEFAULT" = 0 ]; then
                        pset "P_R${rmb_role}_SKIP" 1
                    fi
                    ;;
            esac
        fi
        rmb_role=$((rmb_role+1))
    done
}

# 枚举 ZCode 后缀 provider 变体组：精确键是默认组 default；<key>_<label> 是额外组。
# 只用绑定文件显式写出的键；label 必须小写。覆盖性留到选择后只对选中组校验。
CMV_LABELS=
collect_model_variants() {
    CMV_LABELS=
    [ "$rmb_host" = zcode ] || return 0
    [ -n "$rmb_required" ] || return 0

    cmv_labels=
    cmv_i=1
    while [ "$cmv_i" -le "${MB_COUNT:-0}" ]; do
        cmv_key=$(pget "MB_KEY_${cmv_i}")
        cmv_is_required=0
        case " $rmb_required " in *" $cmv_key "*) cmv_is_required=1 ;; esac
        cmv_role=1
        while [ "$cmv_role" -le "$P_ROLES" ]; do
            if [ "$(pget "P_R${cmv_role}_HOST")" = "$rmb_host" ]; then
                cmv_base_key=$(pget "P_R${cmv_role}_LOCAL_KEY")
                if [ -n "$cmv_base_key" ]; then
                    case "$cmv_key" in
                        "$cmv_base_key"_*)
                            cmv_label=${cmv_key#"$cmv_base_key"_}
                            case "$cmv_label" in
                                ''|[!a-z0-9]*|*[!a-z0-9_-]*)
                                    # 显式引用的 key 优先，不会被当作更短 key 的变体。
                                    if [ "$cmv_is_required" = 0 ]; then
                                        die "Invalid model variant label in $rmb_file: $cmv_key (expected <key>_<lowercase-label>)"
                                    fi
                                    ;;
                                default|all)
                                    # 组名保留给精确键组和全选，避免与菜单/选项歧义。
                                    if [ "$cmv_is_required" = 0 ]; then
                                        die "Reserved model variant label in $rmb_file: $cmv_key (label must not be default or all)"
                                    fi
                                    ;;
                                *)
                                    if [ "$cmv_is_required" = 0 ]; then
                                        case " $cmv_labels " in
                                            *" $cmv_label "*) ;;
                                            *) cmv_labels="${cmv_labels:+$cmv_labels }$cmv_label" ;;
                                        esac
                                    fi
                                    ;;
                            esac
                            ;;
                    esac
                fi
            fi
            cmv_role=$((cmv_role+1))
        done
        cmv_i=$((cmv_i+1))
    done
    [ -n "$cmv_labels" ] || return 0
    CMV_LABELS=$(printf '%s\n' $cmv_labels | LC_ALL=C sort -u | tr '\n' ' ')
    CMV_LABELS=${CMV_LABELS% }
}

# 交互菜单用：列出该组每个被引用 key 的绑定值；缺键显示 <missing>，选中时才报错。
group_binding_preview() {
    gbp_group=$1
    gbp_out=
    for gbp_key in $rmb_required; do
        if [ "$gbp_group" = default ]; then gbp_bind=$gbp_key; else gbp_bind="${gbp_key}_${gbp_group}"; fi
        if mb_find_binding "$gbp_bind"; then
            gbp_out="${gbp_out:+$gbp_out; }$gbp_bind=$MB_FOUND_VALUE"
        else
            gbp_out="${gbp_out:+$gbp_out; }$gbp_bind=<missing>"
        fi
    done
    printf '%s' "$gbp_out"
}

# 决定本次安装的 provider 组，只校验选中组。选择恰好一组时按单 provider 安装：
# 角色名不加后缀，local:<key> 解析为该组的绑定（非默认组用 <key>_<label>）。
SEL_GROUPS=
SEL_LABELS=
SEL_SINGLE_LABEL=
SEL_DEFAULT=0
select_model_variants() {
    SEL_GROUPS=
    SEL_LABELS=
    SEL_SINGLE_LABEL=
    SEL_DEFAULT=0
    : > "$render_dir/variant-labels.txt"
    : > "$render_dir/variants.tsv"
    : > "$render_dir/all-bindings.tsv"

    smv_groups="default${CMV_LABELS:+ $CMV_LABELS}"
    smv_spec=
    if [ "$variants_spec_set" = 1 ]; then
        smv_spec=$variants_spec
    elif [ -z "$CMV_LABELS" ]; then
        smv_spec=all
    elif [ -t 0 ]; then
        printf 'Detected provider groups in %s [%s]:\n' "$rmb_file" "$rmb_host"
        smv_i=1
        for smv_group in $smv_groups; do
            if [ "$smv_group" = default ]; then smv_mark=' [default]'; else smv_mark=; fi
            printf '  %s) %s%s - %s\n' "$smv_i" "$smv_group" "$smv_mark" "$(group_binding_preview "$smv_group")"
            smv_i=$((smv_i+1))
        done
        printf 'Select provider groups to install (numbers or names, comma-separated; empty = all): '
        read -r smv_spec || smv_spec=
    else
        smv_spec=all
    fi

    smv_tokens=$(printf '%s' "$smv_spec" | tr ',' ' ')
    smv_token_count=0
    for smv_token in $smv_tokens; do smv_token_count=$((smv_token_count+1)); done

    smv_selected=
    if [ "$smv_token_count" -eq 0 ]; then
        smv_selected=$smv_groups
    else
        for smv_token in $smv_tokens; do
            case "$smv_token" in
                all)
                    [ "$smv_token_count" -eq 1 ] || die "Provider group 'all' cannot be combined with other groups"
                    smv_selected=$smv_groups
                    ;;
                *)
                    smv_group=
                    # 组名优先于菜单编号，避免数字 label 被当作编号。
                    case " $smv_groups " in
                        *" $smv_token "*) smv_group=$smv_token ;;
                    esac
                    if [ -z "$smv_group" ]; then
                        case "$smv_token" in
                            ''|*[!0-9]*) ;;
                            *)
                                smv_number=$smv_token
                                while [ "${smv_number#0}" != "$smv_number" ]; do smv_number=${smv_number#0}; done
                                if [ -n "$smv_number" ] && [ "${#smv_number}" -le 3 ]; then
                                    smv_i=1
                                    for smv_candidate in $smv_groups; do
                                        if [ "$smv_i" -eq "$smv_number" ]; then smv_group=$smv_candidate; fi
                                        smv_i=$((smv_i+1))
                                    done
                                fi
                                ;;
                        esac
                    fi
                    [ -n "$smv_group" ] || die "Unknown provider group '$smv_token' in $rmb_file [$rmb_host]; available: $smv_groups"
                    smv_selected="${smv_selected:+$smv_selected }$smv_group"
                    ;;
            esac
        done
    fi

    # 按菜单顺序规范化并去重。
    for smv_group in $smv_groups; do
        case " $smv_selected " in
            *" $smv_group "*) SEL_GROUPS="${SEL_GROUPS:+$SEL_GROUPS }$smv_group" ;;
        esac
    done
    [ -n "$SEL_GROUPS" ] || die "No provider group selected"
    case " $SEL_GROUPS " in *" default "*) SEL_DEFAULT=1 ;; esac
    for smv_group in $SEL_GROUPS; do
        [ "$smv_group" = default ] || SEL_LABELS="${SEL_LABELS:+$SEL_LABELS }$smv_group"
    done
    smv_group_count=0
    for smv_group in $SEL_GROUPS; do smv_group_count=$((smv_group_count+1)); done
    if [ "$smv_group_count" -eq 1 ] && [ "$SEL_DEFAULT" = 0 ]; then
        SEL_SINGLE_LABEL=$SEL_LABELS
        smv_missing=
        for smv_key in $rmb_required; do
            if ! mb_find_binding "${smv_key}_${SEL_SINGLE_LABEL}"; then
                smv_missing="${smv_missing:+$smv_missing, }${smv_key}_${SEL_SINGLE_LABEL}"
            fi
        done
        if [ -n "$smv_missing" ]; then
            die "Selected provider group must cover every referenced key in $rmb_file [$rmb_host]; missing: $smv_missing"
        fi
        SEL_LABELS=
        return 0
    fi

    smv_missing=
    for smv_label in $SEL_LABELS; do
        for smv_key in $rmb_required; do
            if ! mb_find_binding "${smv_key}_${smv_label}"; then
                smv_missing="${smv_missing:+$smv_missing, }${smv_key}_${smv_label}"
            fi
        done
    done
    if [ -n "$smv_missing" ]; then
        die "Selected provider groups must cover every referenced key in $rmb_file [$rmb_host]; missing: $smv_missing"
    fi

    if [ "$SEL_DEFAULT" = 1 ]; then
        for smv_key in $rmb_required; do
            if ! mb_find_binding "$smv_key"; then
                die "Missing model binding key in $rmb_file [$rmb_host]: $smv_key"
            fi
            validate_model_binding_value "$rmb_host" "$MB_FOUND_VALUE" "$MB_FOUND_SOURCE ($rmb_host/$smv_key)"
            printf '%s\t%s\t%s\n' "$smv_key" "" "$MB_FOUND_VALUE" >> "$render_dir/all-bindings.tsv"
        done
    fi
    for smv_label in $SEL_LABELS; do
        for smv_key in $rmb_required; do
            if ! mb_find_binding "${smv_key}_${smv_label}"; then
                die "Missing model binding key in $rmb_file [$rmb_host]: ${smv_key}_${smv_label}"
            fi
            validate_model_binding_value "$rmb_host" "$MB_FOUND_VALUE" "$MB_FOUND_SOURCE ($rmb_host/${smv_key}_${smv_label})"
            printf '%s\t%s\t%s\n' "$smv_key" "$smv_label" "$MB_FOUND_VALUE" >> "$render_dir/variants.tsv"
            printf '%s\t%s\t%s\n' "$smv_key" "$smv_label" "$MB_FOUND_VALUE" >> "$render_dir/all-bindings.tsv"
        done
        printf '%s\n' "$smv_label" >> "$render_dir/variant-labels.txt"
    done
    if ! LC_ALL=C awk -F '\t' -v group_count="$smv_group_count" '
        {
            key = $1 "\t" $3
            if (seen[key]++) { printf "Duplicate model binding for key %s: %s\n", $1, $3 > "/dev/stderr"; exit 1 }
            if (group_count < 2) next
            group = ($2 == "" ? "default" : $2)
            split($3, parts, "/")
            if (!(group in provider)) provider[group] = parts[1]
            if (provider[group] "" != parts[1] "" && !warned[group]++) {
                printf "Warning: Provider group \047%s\047 uses multiple providers. Grouped roles must use the session provider, so reviewers may be unavailable. Use one provider per group or install this group alone.\n", group > "/dev/stderr"
            }
        }
    ' "$render_dir/all-bindings.tsv"; then
        die "Duplicate model binding value in $rmb_file [$rmb_host]"
    fi
}

# 按 label 复制 ZCode 角色并生成同 label 正文；单 provider 时保持原输出。
expand_model_variants() {
    vx_labels_file=$render_dir/variant-labels.txt
    [ -s "$vx_labels_file" ] || return 0

    vx_original_roles=$P_ROLES
    vx_body_root=$render_dir/expanded/roles
    render_body_root=$vx_body_root
    mkdir -p "$vx_body_root" || die "Could not create variant body directory: $vx_body_root"

    # 只标注参与 provider 变体的角色；固定 model 的角色保持无标注，按正常路由派发。
    vx_role=1
    while [ "$vx_role" -le "$vx_original_roles" ]; do
        if [ "$(pget "P_R${vx_role}_HOST")" = "$host_section" ]; then
            if [ -n "$(pget "P_R${vx_role}_LOCAL_KEY")" ]; then
                vx_model=$(pget "P_R${vx_role}_model")
                vx_orig_desc=$(pget "P_R${vx_role}_description")
                pset "P_R${vx_role}_ORIG_DESCRIPTION" "$vx_orig_desc"
                if [ "$(pget "P_R${vx_role}_SET_skill_desc")" = 1 ]; then
                    vx_orig_skill=$(pget "P_R${vx_role}_skill_desc")
                else
                    vx_orig_skill=$vx_orig_desc
                fi
                pset "P_R${vx_role}_ORIG_SKILL_DESC" "$vx_orig_skill"
                if [ "$(pget "P_R${vx_role}_SET_description")" = 1 ]; then
                    pset "P_R${vx_role}_description" "${vx_orig_desc}（model: ${vx_model}）"
                    pset "P_R${vx_role}_SET_description" 1
                fi
                pset "P_R${vx_role}_skill_desc" "${vx_orig_skill}（group: default）（model: ${vx_model}）"
                pset "P_R${vx_role}_SET_skill_desc" 1
            fi
        fi
        vx_role=$((vx_role+1))
    done

    vx_variant_ids=
    vx_role=1
    while [ "$vx_role" -le "$vx_original_roles" ]; do
        if [ "$(pget "P_R${vx_role}_HOST")" = "$host_section" ]; then
            if [ -n "$(pget "P_R${vx_role}_LOCAL_KEY")" ]; then
                vx_variant_ids="${vx_variant_ids:+$vx_variant_ids }$(pget "P_R${vx_role}_id")"
            fi
            if [ "$(pget "P_R${vx_role}_SET_body")" = 1 ]; then
                vx_body_rel=$(pget "P_R${vx_role}_body")
            else
                vx_body_rel=$(pget "P_R${vx_role}_id").md
            fi
            case "$vx_body_rel" in
                ''|/*) die "Invalid role body path in [$host_section]/$(pget "P_R${vx_role}_id"): $vx_body_rel" ;;
            esac
            case "/$vx_body_rel/" in
                */../*) die "Invalid role body path in [$host_section]/$(pget "P_R${vx_role}_id"): $vx_body_rel" ;;
            esac
            vx_src=$preset_dir/roles/$vx_body_rel
            [ -f "$vx_src" ] || die "Role body file missing: $vx_src"
            vx_dst=$vx_body_root/$vx_body_rel
            mkdir -p "$(dirname "$vx_dst")" || die "Could not create variant body directory: $(dirname "$vx_dst")"
            cp "$vx_src" "$vx_dst" || die "Could not copy role body: $vx_src"
        fi
        vx_role=$((vx_role+1))
    done

    # 默认组未选中时，固定 model 的角色不得引用被变体化的角色 id：否则会解析到不渲染的默认组文件。
    if [ "$SEL_DEFAULT" = 0 ]; then
        vx_role=1
        while [ "$vx_role" -le "$vx_original_roles" ]; do
            if [ "$(pget "P_R${vx_role}_HOST")" = "$host_section" ] && [ -z "$(pget "P_R${vx_role}_LOCAL_KEY")" ]; then
                vx_ref_id=$(pget "P_R${vx_role}_id")
                if [ "$(pget "P_R${vx_role}_SET_body")" = 1 ]; then
                    vx_ref_rel=$(pget "P_R${vx_role}_body")
                else
                    vx_ref_rel=$vx_ref_id.md
                fi
                vx_ref_src=$preset_dir/roles/$vx_ref_rel
                if ! LC_ALL=C awk -v ids="$vx_variant_ids" -v sec="$host_section" -v rid="$vx_ref_id" '
                    function has_variant(id, n, a, i) {
                        n = split(ids, a, " ")
                        for (i = 1; i <= n; i++) if (a[i] == id) return 1
                        return 0
                    }
                    {
                        line = $0
                        while (match(line, /\{\{role:[A-Za-z0-9_-]+\}\}/)) {
                            ref = substr(line, RSTART + 7, RLENGTH - 9)
                            if (has_variant(ref)) {
                                printf "Role [%s]/%s references variant role id %s; include the default provider group or remove the reference\n", sec, rid, ref > "/dev/stderr"
                                exit 1
                            }
                            line = substr(line, RSTART + RLENGTH)
                        }
                    }
                ' "$vx_ref_src"; then
                    die "Role [$host_section]/$vx_ref_id body references could not be validated: $vx_ref_src"
                fi
            fi
            vx_role=$((vx_role+1))
        done
    fi

    while IFS= read -r vx_label || [ -n "$vx_label" ]; do
        [ -n "$vx_label" ] || continue
        vx_role=1
        while [ "$vx_role" -le "$vx_original_roles" ]; do
            if [ "$(pget "P_R${vx_role}_HOST")" = "$host_section" ]; then
                vx_key=$(pget "P_R${vx_role}_LOCAL_KEY")
                if [ -n "$vx_key" ]; then
                    vx_model=$(LC_ALL=C awk -F '\t' -v k="$vx_key" -v l="$vx_label" '$1 == k && $2 == l { print $3; exit }' "$render_dir/variants.tsv")
                    [ -n "$vx_model" ] || die "Missing model variant in $rmb_file [$rmb_host]: ${vx_key}_${vx_label}"
                    vx_new=$((P_ROLES+1))
                    P_ROLES=$vx_new
                    pset "P_R${vx_new}_HOST" "$host_section"
                    for vx_field in id name description effort readonly model body color tools thoughtLevel model_reasoning_effort sandbox_mode skill_desc; do
                        pset "P_R${vx_new}_SET_${vx_field}" "$(pget "P_R${vx_role}_SET_${vx_field}")"
                        pset "P_R${vx_new}_ARR_${vx_field}" "$(pget "P_R${vx_role}_ARR_${vx_field}")"
                        pset "P_R${vx_new}_${vx_field}" "$(pget "P_R${vx_role}_${vx_field}")"
                        vx_n=$(pget "P_R${vx_role}_ARRN_${vx_field}")
                        pset "P_R${vx_new}_ARRN_${vx_field}" "$vx_n"
                        vx_j=1
                        while [ "$vx_j" -le "${vx_n:-0}" ]; do
                            pset "P_R${vx_new}_ELEM_${vx_field}_${vx_j}" "$(pget "P_R${vx_role}_ELEM_${vx_field}_${vx_j}")"
                            vx_j=$((vx_j+1))
                        done
                    done
                    pset "P_R${vx_new}_BOOL_readonly" "$(pget "P_R${vx_role}_BOOL_readonly")"
                    pset "P_R${vx_new}_LOCAL_KEY" ""
                    vx_base_id=$(pget "P_R${vx_role}_id")
                    vx_base_name=$(pget "P_R${vx_role}_name")
                    pset "P_R${vx_new}_id" "${vx_base_id}_${vx_label}"
                    pset "P_R${vx_new}_name" "${vx_base_name}_${vx_label}"
                    pset "P_R${vx_new}_model" "$vx_model"
                    pset "P_R${vx_new}_SET_model" 1
                    pset "P_R${vx_new}_body" "__variants/${vx_label}/${vx_base_id}.md"
                    pset "P_R${vx_new}_SET_body" 1
                    vx_orig_desc=$(pget "P_R${vx_role}_ORIG_DESCRIPTION")
                    vx_orig_skill=$(pget "P_R${vx_role}_ORIG_SKILL_DESC")
                    if [ "$(pget "P_R${vx_role}_SET_description")" = 1 ]; then
                        pset "P_R${vx_new}_description" "${vx_orig_desc}（model: ${vx_model}）"
                        pset "P_R${vx_new}_SET_description" 1
                    fi
                    pset "P_R${vx_new}_skill_desc" "${vx_orig_skill}（group: ${vx_label}）（model: ${vx_model}）"
                    pset "P_R${vx_new}_SET_skill_desc" 1
                    if [ "$(pget "P_R${vx_role}_SET_body")" = 1 ]; then
                        vx_body_rel=$(pget "P_R${vx_role}_body")
                    else
                        vx_body_rel="${vx_base_id}.md"
                    fi
                    vx_src=$preset_dir/roles/$vx_body_rel
                    vx_dst=$vx_body_root/__variants/$vx_label/$vx_base_id.md
                    mkdir -p "$(dirname "$vx_dst")" || die "Could not create variant body directory: $(dirname "$vx_dst")"
                    if ! LC_ALL=C awk -v suffix="_${vx_label}" -v ids="$vx_variant_ids" '
                        function has_variant(id, n, a, i) {
                            n = split(ids, a, " ")
                            for (i = 1; i <= n; i++) if (a[i] == id) return 1
                            return 0
                        }
                        {
                            line = $0
                            out = ""
                            while (match(line, /\{\{role:[A-Za-z0-9_-]+\}\}/)) {
                                ref = substr(line, RSTART + 7, RLENGTH - 9)
                                repl = "{{role:" ref (has_variant(ref) ? suffix : "") "}}"
                                out = out substr(line, 1, RSTART - 1) repl
                                line = substr(line, RSTART + RLENGTH)
                            }
                            print out line
                        }
                    ' "$vx_src" > "$vx_dst"; then
                        die "Role [$host_section]/$vx_base_id variant body references could not be prepared: $vx_src"
                    fi
                fi
            fi
            vx_role=$((vx_role+1))
        done
    done < "$vx_labels_file"
}

# YAML/双引号安全转义：\ → \\、" → \"；结尾哨兵 X 由调用方剥掉，防止命令替换吞掉结尾换行。
escape_quoted_apply() {
    printf '%sX' "$1" | LC_ALL=C sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'
}

# 内置预设源校验：按 <name>/ 前缀过滤 manifest 行并逐文件核对规范化 hash。
verify_preset_sources() {
    vp_name=$1
    if [ ! -f "$preset_manifest" ]; then
        die "Missing preset manifest: $preset_manifest"
    fi
    vp_matched=$render_dir/manifest.matched
    if ! LC_ALL=C awk -v manifest_path="$preset_manifest" -v prefix="$vp_name/" '
        $0 !~ /^[0-9a-f]{64}  [^[:space:]]+$/ { print "Invalid preset manifest: " manifest_path > "/dev/stderr"; exit 1 }
        {
            total++
            rel = substr($0, 67)
            if (index(rel, prefix) == 1) print $0
        }
        END { if (total == 0) { print "Empty preset manifest: " manifest_path > "/dev/stderr"; exit 1 } }
    ' "$preset_manifest" > "$vp_matched"; then
        die "Invalid preset manifest: $preset_manifest"
    fi
    vp_count=$(awk 'END { print NR }' "$vp_matched")
    if [ "$vp_count" -eq 0 ]; then
        die "Preset not covered by manifest: $vp_name"
    fi
    while IFS= read -r vp_line || [ -n "$vp_line" ]; do
        [ -n "$vp_line" ] || continue
        vp_expected_hash=${vp_line%%  *}
        vp_rel=${vp_line#*  }
        vp_path=$presets_root/$vp_rel
        [ -f "$vp_path" ] || die "Managed preset source missing: $vp_path"
        vp_actual=$(normalized_lf_sha256 "$vp_path")
        [ "$vp_expected_hash" = "$vp_actual" ] || die "Preset source hash mismatch: $vp_rel"
    done < "$vp_matched"
}

# 渲染当前宿主小节为角色文件：校验 + 互引解析 + md/toml 产物 + SKILL 角色清单 + 被忽略字段清单。
render_preset() {
    rd_files=$render_dir/files
    mkdir -p -- "$rd_files"
    : > "$render_dir/names.txt"
    : > "$render_dir/names.tsv"
    : > "$render_dir/ignored.txt"
    : > "$render_dir/route.txt"
    : > "$render_dir/ids.seen"
    : > "$render_dir/names.seen"
    : > "$render_dir/section-roles.txt"

    if [ "$(pget "P_HOST_${host_section}_SET")" != 1 ]; then
        die "Preset has no [$host_section] section"
    fi
    ri=1
    while [ "$ri" -le "$P_ROLES" ]; do
        if [ "$(pget "P_R${ri}_HOST")" = "$host_section" ] && [ "$(pget "P_R${ri}_SKIP")" != 1 ]; then
            printf '%s\n' "$ri" >> "$render_dir/section-roles.txt"
        fi
        ri=$((ri+1))
    done
    section_role_count=$(awk 'END { print NR }' "$render_dir/section-roles.txt")
    if [ "$section_role_count" -eq 0 ]; then
        die "Preset [$host_section] section declares no roles"
    fi

    while IFS= read -r vridx || [ -n "$vridx" ]; do
        [ -n "$vridx" ] || continue
        for vreq in id name description; do
            if [ "$(pget "P_R${vridx}_SET_${vreq}")" != 1 ]; then
                die "Preset role in [$host_section] missing $vreq"
            fi
        done
        vrid=$(pget "P_R${vridx}_id")
        vrname=$(pget "P_R${vridx}_name")
        if ! printf '%s' "$vrid" | LC_ALL=C grep -Eq '^[A-Za-z0-9][A-Za-z0-9_-]*$'; then
            die "Invalid preset role id: $vrid"
        fi
        if ! printf '%s' "$vrname" | LC_ALL=C grep -Eq '^[A-Za-z0-9][A-Za-z0-9._-]*$'; then
            die "Invalid preset role name: $vrname"
        fi
        if LC_ALL=C grep -Fqx -- "$vrid" "$render_dir/ids.seen"; then
            die "Duplicate role id in [$host_section]: $vrid"
        fi
        if LC_ALL=C grep -Fqx -- "$vrname" "$render_dir/names.seen"; then
            die "Duplicate role name in [$host_section]: $vrname"
        fi
        printf '%s\n' "$vrid" >> "$render_dir/ids.seen"
        printf '%s\n' "$vrname" >> "$render_dir/names.seen"
        printf '%s\t%s\n' "$vrid" "$vrname" >> "$render_dir/names.tsv"
    done < "$render_dir/section-roles.txt"

    while IFS= read -r rridx || [ -n "$rridx" ]; do
        [ -n "$rridx" ] || continue
        r_id=$(pget "P_R${rridx}_id")
        r_name=$(pget "P_R${rridx}_name")
        r_desc=$(pget "P_R${rridx}_description")
        if [ "$(pget "P_R${rridx}_SET_readonly")" = 1 ]; then
            if [ "$(pget "P_R${rridx}_BOOL_readonly")" != 1 ]; then
                die "Role [$host_section]/${r_id}: readonly must be true or false"
            fi
            r_readonly=$(pget "P_R${rridx}_readonly")
        else
            r_readonly=true
        fi
        r_model=
        if [ "$(pget "P_R${rridx}_SET_model")" = 1 ]; then
            r_model=$(pget "P_R${rridx}_model")
        elif [ "$(pget "P_HOST_${host_section}_MODEL_SET")" = 1 ]; then
            r_model=$(pget "P_HOST_${host_section}_MODEL")
        fi
        if [ -z "$(trim_ws "$r_model")" ]; then
            die "Role [$host_section]/$r_id has no model (neither role model nor [$host_section] model)"
        fi
        if [ "$role_kind" = md ]; then
            r_effort_key=thoughtLevel
            r_foreign_key=model_reasoning_effort
        else
            r_effort_key=model_reasoning_effort
            r_foreign_key=thoughtLevel
        fi
        if [ "$(pget "P_R${rridx}_SET_${r_effort_key}")" = 1 ]; then
            if [ "$(pget "P_R${rridx}_SET_effort")" = 1 ]; then
                die "Role [$host_section]/$r_id must not set both effort and $r_effort_key"
            fi
            r_effort=$(pget "P_R${rridx}_${r_effort_key}")
        elif [ "$(pget "P_R${rridx}_SET_effort")" = 1 ]; then
            r_effort_value=$(pget "P_R${rridx}_effort")
            case "$r_effort_value" in
                basic) r_effort=low ;;
                deep) r_effort=high ;;
                max) r_effort=max ;;
                *) die "Role [$host_section]/${r_id}: unsupported effort $r_effort_value" ;;
            esac
        elif [ "$(pget "P_R${rridx}_SET_${r_foreign_key}")" = 1 ]; then
            die "Role [$host_section]/$r_id sets only $r_foreign_key which is not consumed by this host; set effort or $r_effort_key"
        else
            die "Role [$host_section]/$r_id has neither effort nor $r_effort_key"
        fi
        if [ "$(pget "P_R${rridx}_SET_${r_foreign_key}")" = 1 ]; then
            printf '%s\n' "[$host_section]/${r_id}: $r_foreign_key is not consumed by this host" >> "$render_dir/ignored.txt"
        fi
        if [ "$(pget "P_R${rridx}_SET_body")" = 1 ]; then
            r_body_rel=$(pget "P_R${rridx}_body")
        else
            r_body_rel="$r_id.md"
        fi
        r_body_file=${render_body_root:-$preset_dir/roles}/$r_body_rel
        if [ ! -f "$r_body_file" ]; then
            die "Role body file missing: $r_body_file"
        fi
        if ! LC_ALL=C awk -v sec="$host_section" -v rid="$r_id" -v names_tsv="$render_dir/names.tsv" '
            BEGIN {
                while ((getline tsvline < names_tsv) > 0) {
                    tsvpos = index(tsvline, "\t")
                    if (tsvpos > 0) refname[substr(tsvline, 1, tsvpos - 1)] = substr(tsvline, tsvpos + 1)
                }
            }
            {
                line = $0
                sub(/\r$/, "", line)
                out = ""
                while (match(line, /\{\{role:[A-Za-z0-9_-]+\}\}/)) {
                    ref = substr(line, RSTART + 7, RLENGTH - 9)
                    if (!(ref in refname)) {
                        printf "Role [%s]/%s references unknown role id: %s\n", sec, rid, ref > "/dev/stderr"
                        exit 1
                    }
                    out = out substr(line, 1, RSTART - 1) refname[ref]
                    line = substr(line, RSTART + RLENGTH)
                }
                print out line
            }
        ' "$r_body_file" > "$render_dir/body.pre.$rridx"; then
            die "Role [$host_section]/$r_id body references could not be resolved: $r_body_file"
        fi
        # 等价 TrimEnd：去掉文末全部空白（含最后一行的行尾空白与结尾空行）。
        LC_ALL=C awk '
            { sub(/\r$/, ""); lines[NR] = $0 }
            END {
                last = NR
                while (last >= 1 && lines[last] ~ /^[[:space:]]*$/) last--
                for (i = 1; i < last; i++) print lines[i]
                if (last >= 1) { l = lines[last]; sub(/[[:space:]]+$/, "", l); printf "%s", l }
            }
        ' "$render_dir/body.pre.$rridx" > "$render_dir/body.$rridx"

        if [ "$role_kind" = md ]; then
            if [ "$(pget "P_R${rridx}_SET_sandbox_mode")" = 1 ]; then
                printf '%s\n' "[$host_section]/${r_id}: sandbox_mode is not consumed by ZCode" >> "$render_dir/ignored.txt"
            fi
            if [ "$(pget "P_R${rridx}_SET_model_reasoning_effort")" = 1 ]; then
                printf '%s\n' "[$host_section]/${r_id}: model_reasoning_effort is not consumed by ZCode" >> "$render_dir/ignored.txt"
            fi
            if [ "$(pget "P_R${rridx}_SET_color")" = 1 ]; then
                r_color=$(pget "P_R${rridx}_color")
            elif [ "$r_readonly" != true ]; then
                r_color=green
            elif [ "$r_effort" = max ]; then
                r_color=orange
            else
                r_color=cyan
            fi
            r_desc_q=$(escape_quoted_apply "$r_desc"); r_desc_q=${r_desc_q%X}
            r_model_q=$(escape_quoted_apply "$r_model"); r_model_q=${r_model_q%X}
            {
                printf '%s\n' '---'
                printf 'name: %s\n' "$r_name"
                printf 'description: "%s"\n' "$r_desc_q"
                printf 'model: "%s"\n' "$r_model_q"
                printf 'thoughtLevel: %s\n' "$r_effort"
                printf 'color: %s\n' "$r_color"
                if [ "$r_readonly" = true ]; then
                    if [ "$(pget "P_R${rridx}_SET_tools")" = 1 ]; then
                        if [ "$(pget "P_R${rridx}_ARR_tools")" != 1 ]; then
                            die "Role [$host_section]/$r_id: tools must be an array"
                        fi
                        r_tools=
                        r_tool_count=$(pget "P_R${rridx}_ARRN_tools")
                        rt_j=1
                        while [ "$rt_j" -le "$r_tool_count" ]; do
                            rt_elem=$(pget "P_R${rridx}_ELEM_tools_${rt_j}")
                            if [ -z "$r_tools" ]; then r_tools=$rt_elem; else r_tools="$r_tools, $rt_elem"; fi
                            rt_j=$((rt_j+1))
                        done
                    else
                        r_tools='Read, Bash, WebFetch, WebSearch, TodoWrite'
                    fi
                    printf 'tools: [%s]\n' "$r_tools"
                else
                    if [ "$(pget "P_R${rridx}_SET_tools")" = 1 ]; then
                        die "Role [$host_section]/$r_id must not set tools for a writable role"
                    fi
                fi
                printf '%s\n' '---'
                printf '%s\n' ''
                cat "$render_dir/body.$rridx"
                printf '\n'
            } > "$rd_files/$r_name.md"
            printf '%s\n' "$r_name.md" >> "$render_dir/names.txt"
        else
            if [ "$(pget "P_R${rridx}_SET_tools")" = 1 ]; then
                printf '%s\n' "[$host_section]/${r_id}: tools is not consumed by Codex" >> "$render_dir/ignored.txt"
            fi
            if [ "$(pget "P_R${rridx}_SET_color")" = 1 ]; then
                printf '%s\n' "[$host_section]/${r_id}: color is not consumed by Codex" >> "$render_dir/ignored.txt"
            fi
            if [ "$(pget "P_R${rridx}_SET_sandbox_mode")" = 1 ]; then
                r_sandbox=$(pget "P_R${rridx}_sandbox_mode")
            elif [ "$r_readonly" = true ]; then
                r_sandbox='read-only'
            else
                r_sandbox='danger-full-access'
            fi
            r_name_q=$(escape_quoted_apply "$r_name"); r_name_q=${r_name_q%X}
            r_desc_q=$(escape_quoted_apply "$r_desc"); r_desc_q=${r_desc_q%X}
            r_model_q=$(escape_quoted_apply "$r_model"); r_model_q=${r_model_q%X}
            r_effort_q=$(escape_quoted_apply "$r_effort"); r_effort_q=${r_effort_q%X}
            r_sandbox_q=$(escape_quoted_apply "$r_sandbox"); r_sandbox_q=${r_sandbox_q%X}
            LC_ALL=C sed -e 's/\\/\\\\/g' -e 's/"""/\\"\\"\\"/g' "$render_dir/body.$rridx" > "$render_dir/body.toml.$rridx"
            {
                printf 'name = "%s"\n' "$r_name_q"
                printf 'description = "%s"\n' "$r_desc_q"
                printf 'developer_instructions = """\n'
                cat "$render_dir/body.toml.$rridx"
                printf '\n"""\n'
                printf 'model = "%s"\n' "$r_model_q"
                printf 'model_reasoning_effort = "%s"\n' "$r_effort_q"
                printf 'sandbox_mode = "%s"\n' "$r_sandbox_q"
            } > "$rd_files/$r_name.toml"
            printf '%s\n' "$r_name.toml" >> "$render_dir/names.txt"
        fi

        if [ "$(pget "P_R${rridx}_SET_skill_desc")" = 1 ]; then
            r_route_desc=$(pget "P_R${rridx}_skill_desc")
        else
            r_route_desc=$r_desc
        fi
        printf -- '- `%s`：%s\n' "$r_name" "$r_route_desc" >> "$render_dir/route.txt"
    done < "$render_dir/section-roles.txt"

    ROLE_COUNT_OUT=$section_role_count
}

# ---- md 产物结构校验（对应 Assert-AgentFile / Assert-AgentStructure / Assert-AgentFiles）----

assert_agent_file() {
    af_path=$1
    af_name=${af_path##*/}
    af_stem=${af_name%.md}
    awk -v stem="$af_stem" -v fname="$af_name" '
        { sub(/\r$/, "") }
        NR == 1 { if ($0 != "---") { err = 1; exit 1 } in_fm = 1; next }
        in_fm && $0 == "---" { terminated = 1; exit 0 }
        in_fm && /^(name|description|model|thoughtLevel)[[:space:]]*:/ {
            key = $0
            sub(/[[:space:]]*:.*$/, "", key)
            seen[key]++
            if (key == "name") {
                value = $0
                sub(/^[^:]*:[[:space:]]*/, "", value)
                gsub(/^"|"$/, "", value)
                gsub(/^[[:space:]]+|[[:space:]]+$/, "", value)
                fm_name = value
            }
        }
        END {
            if (err) { printf "Agent frontmatter missing: %s\n", fname > "/dev/stderr"; exit 1 }
            if (!terminated) { printf "Agent frontmatter unterminated: %s\n", fname > "/dev/stderr"; exit 1 }
            bad = 0
            split("name description model thoughtLevel", required, " ")
            for (i = 1; i <= 4; i++) {
                if (seen[required[i]] != 1) { printf "Agent field missing or repeated: %s/%s\n", fname, required[i] > "/dev/stderr"; bad = 1 }
            }
            if (fm_name != stem) { printf "Agent name mismatch: %s/%s\n", fname, fm_name > "/dev/stderr"; bad = 1 }
            exit bad ? 1 : 0
        }
    ' "$af_path"
}

assert_agent_structure() {
    as_dir=$1
    as_expected=$2
    as_count=0
    for as_file in "$as_dir"/*.md; do
        if [ -f "$as_file" ]; then as_count=$((as_count+1)); fi
    done
    if [ "$as_count" -ne "$as_expected" ]; then
        die "Expected $as_expected managed agent files, found $as_count: $as_dir"
    fi
    for as_file in "$as_dir"/*.md; do
        if [ -f "$as_file" ]; then
            assert_agent_file "$as_file" || die "Invalid agent profile: ${as_file##*/}"
        fi
    done
}

assert_toml_structure() {
    ts_dir=$1
    ts_expected=$2
    ts_count=0
    for ts_file in "$ts_dir"/*.toml; do
        if [ -f "$ts_file" ]; then ts_count=$((ts_count+1)); fi
    done
    if [ "$ts_count" -ne "$ts_expected" ]; then
        die "Expected $ts_expected managed role files, found $ts_count: $ts_dir"
    fi
    for ts_file in "$ts_dir"/*.toml; do
        if [ ! -f "$ts_file" ]; then continue; fi
        if ! LC_ALL=C awk -v fname="${ts_file##*/}" '
            {
                if ($0 ~ /^(name|model|model_reasoning_effort|sandbox_mode|description|developer_instructions)[[:space:]]*=/) {
                    key = $0
                    sub(/[[:space:]]*=.*$/, "", key)
                    seen[key]++
                }
            }
            END {
                bad = 0
                split("name model model_reasoning_effort sandbox_mode description developer_instructions", required, " ")
                for (i = 1; i <= 6; i++) {
                    if (seen[required[i]] != 1) { printf "Role field missing or repeated: %s/%s\n", fname, required[i] > "/dev/stderr"; bad = 1 }
                }
                exit bad ? 1 : 0
            }
        ' "$ts_file"; then
            die "Invalid role structure: ${ts_file##*/}"
        fi
    done
}

# legacy 子目录探测：结构校验通过且文件名单与渲染产物一致时返回 0，允许在 if 条件上下文安全失败。
legacy_dir_matches_render() {
    lr_dir=$1
    lr_count=0
    for lr_file in "$lr_dir"/*.md; do
        if [ -f "$lr_file" ]; then lr_count=$((lr_count+1)); fi
    done
    if [ "$lr_count" -ne "$role_count" ]; then return 1; fi
    for lr_file in "$lr_dir"/*.md; do
        if [ -f "$lr_file" ]; then
            assert_agent_file "$lr_file" || return 1
        fi
    done
    lr_actual=
    for lr_file in "$lr_dir"/*.md; do
        if [ -f "$lr_file" ]; then
            lr_actual="$lr_actual${lr_file##*/}
"
        fi
    done
    lr_actual=$(printf '%s' "$lr_actual" | LC_ALL=C sort)
    lr_expected=$(LC_ALL=C sort "$render_dir/names.txt")
    [ "$lr_actual" = "$lr_expected" ] || return 1
    return 0
}

# ---- 预设选择：位置参数优先；未指定且为非交互 stdin 时报错；否则进入菜单 ----

preset_search_root=$presets_root
if [ "$external_presets" = 1 ]; then
    if [ -z "$external_presets_root" ]; then
        die 'HOME is not set; cannot resolve external preset directory'
    fi
    preset_search_root=$external_presets_root
    if [ "$external_presets_prepared" = 0 ]; then
        if [ ! -d "$preset_search_root" ]; then
            mkdir -p "$preset_search_root" || die "Could not create external preset directory: $preset_search_root"
        fi
        printf 'External preset directory: %s\n' "$preset_search_root"
    fi
fi

preset_selected_dir=
if [ -z "$preset_input" ]; then
    if [ ! -t 0 ]; then
        if [ "$external_presets" = 1 ]; then
            die "No preset specified. Usage: sh install.sh $client --external <name>"
        fi
        die "No preset specified. Usage: sh install.sh $client <$default_preset|name|path> [--external]"
    fi
    set --
    for preset_entry_path in "$preset_search_root"/*/; do
        if [ -d "$preset_entry_path" ] && [ -f "${preset_entry_path}preset.toml" ]; then
            if (PRESET_QUIET=1; export PRESET_QUIET; read_preset "${preset_entry_path}preset.toml"; [ "$(pget "P_HOST_${host_section}_SET")" = 1 ]); then
                set -- "$@" "$preset_entry_path"
            fi
        fi
    done
    if [ "$#" -eq 0 ]; then
        if [ "$external_presets" = 1 ]; then
            printf 'No external presets support %s in: %s\n' "$client_label" "$preset_search_root"
            printf 'Copy a built-in preset as a template, for example:\n'
            printf "  cp -R '%s/%s' '%s/%s-local'\n" "$presets_root" "$default_preset" "$preset_search_root" "$default_preset"
            printf "Then edit '%s/%s-local/preset.toml' and rerun with: sh install.sh %s --external %s-local\n" \
                "$preset_search_root" "$default_preset" "$client" "$default_preset"
            printf 'Use [%s] in the preset host section for %s.\n' "$host_section" "$client_label"
            exit 1
        fi
        die "No presets support $client_label under: $presets_root"
    fi
    printf 'Select the %s role preset to install:\n' "$client_label"
    preset_index=1
    for preset_entry_path in "$@"; do
        preset_entry=$(basename -- "$preset_entry_path")
        preset_mark=
        if [ "$external_presets" = 0 ] && [ "$preset_entry" = "$default_preset" ]; then preset_mark=' [default]'; fi
        preset_desc=$(PRESET_QUIET=1; export PRESET_QUIET; read_preset "${preset_entry_path}preset.toml"; printf '%s' "$P_DESC") || preset_desc='<unreadable preset>'
        printf '  %s) %s%s - %s\n' "$preset_index" "$preset_entry" "$preset_mark" "$preset_desc"
        preset_index=$((preset_index+1))
    done
    printf 'Enter number or name (q to quit): '
    read -r preset_choice
    case "$preset_choice" in
        [qQ]) exit 0 ;;
    esac
    preset_input=$preset_choice
    preset_number=
    case "$preset_choice" in
        ''|*[!0-9]*) ;;
        *)
            preset_number=$preset_choice
            while [ "${preset_number#0}" != "$preset_number" ]; do preset_number=${preset_number#0}; done
            ;;
    esac
    preset_index=1
    preset_name_dir=
    for preset_entry_path in "$@"; do
        preset_entry=$(basename -- "$preset_entry_path")
        if [ "$preset_entry" = "$preset_choice" ]; then preset_name_dir=$preset_entry_path; fi
        if [ "$preset_index" = "$preset_number" ]; then
            preset_selected_dir=$preset_entry_path
            preset_input=$preset_entry
        fi
        preset_index=$((preset_index+1))
    done
    if [ -z "$preset_selected_dir" ]; then preset_selected_dir=$preset_name_dir; fi
fi

# ---- 预设解析、manifest 校验与渲染（先于路径安全检查与 stage 装配）----

preset_display_name=$preset_input
if [ -n "$preset_selected_dir" ]; then
    preset_dir=${preset_selected_dir%/}
elif [ -d "$preset_input" ]; then
    preset_dir=$(CDPATH= cd -- "$preset_input" && pwd -P) || die "Could not resolve preset directory: $preset_input"
elif [ "$external_presets" = 1 ]; then
    preset_dir=$external_presets_root/$preset_input
else
    preset_dir=$presets_root/$preset_input
fi
preset_file=$preset_dir/preset.toml
if [ ! -f "$preset_file" ]; then
    die "Preset not found: $preset_input (expected $preset_file)"
fi
case "$preset_dir" in
    "$presets_root"|"$presets_root"/*) is_managed_preset=1 ;;
    *) is_managed_preset=0 ;;
esac

# 先校验目标 home，再开始任何渲染或写入；拒绝路径时不得先创建目录。
if [ -z "${HOME:-}" ]; then
    die "HOME is not set"
fi
raw_home=$HOME/$default_home
if printenv "$home_env" >/dev/null 2>&1; then raw_home=$(printenv "$home_env"); fi
case "$raw_home" in
    ''|.) die "Refusing unsafe $client_label home: $raw_home" ;;
    /*) ;;
    *) raw_home=$(CDPATH= cd -- . && printf '%s/%s' "$PWD" "$raw_home") ;;
esac
assert_path_chain "$raw_home" || die "Unsafe $client_label home path: $raw_home"
client_home=$(normalize_absolute_path "$raw_home") || die "Could not normalize $client_label home: $raw_home"
case "$client_home" in /|.) die "Refusing unsafe $client_label home: $client_home" ;; esac
assert_path_chain "$client_home" || die "Unsafe $client_label home path: $client_home"

render_dir=$(mktemp -d "${TMPDIR:-/tmp}/install-preset-render.XXXXXX") || die 'Could not create preset render directory.'
trap 'rm -rf -- "$render_dir"' EXIT HUP INT TERM
if [ "$is_managed_preset" = 1 ]; then
    verify_preset_sources "$(basename -- "$preset_dir")"
fi
read_preset "$preset_file"
if [ "$(pget "P_HOST_${host_section}_SET")" != 1 ]; then
    die "Preset '$preset_display_name' has no [$host_section] section and cannot be installed for $client_label"
fi
resolve_model_bindings
expand_model_variants
render_preset
role_count=$ROLE_COUNT_OUT

set -- "$presets_root" "$source_docs" "$source_instructions" "$shared_skills"
[ -n "$skill_assets_dir" ] && set -- "$@" "$skill_assets_dir"
[ "$has_config" -eq 1 ] && set -- "$@" "$source_config" "$source_model_provider_settings"
for source_path in "$@"; do
    [ -e "$source_path" ] || die "Missing source: $source_path"
done
for skill_spec in $skill_specs; do
    skill_dir=$(skill_source_dir "$skill_spec") || die "Unknown skill source: $skill_spec"
    [ -d "$skill_dir" ] || die "Missing skill: ${skill_spec%%:*}"
    [ -f "$skill_dir/SKILL.md" ] || die "Missing SKILL.md for skill: ${skill_spec%%:*}"
done
assert_path_chain "$script_dir" || die "Unsafe installer source path: $script_dir"
for source_path in "$@"; do
    assert_no_symlink_tree "$source_path" || die "Source tree contains a symlink or unsafe entry: $source_path"
done
# 技能资产目录必须实际携带文件；空目录会让安装静默丢失客户端专属资产。
if [ -n "$skill_assets_dir" ]; then
    for asset_dir in "$skill_assets_dir"/*; do
        [ -d "$asset_dir" ] || continue
        [ -d "$asset_dir/agents" ] || die "Skill asset must contain agents/: $asset_dir"
        asset_file_count=$(find "$asset_dir/agents" -type f | wc -l | tr -d ' ')
        [ "$asset_file_count" -gt 0 ] || die "Empty skill asset: $asset_dir"
    done
fi

mkdir -p "$(dirname -- "$client_home")"
assert_path_chain "$client_home" || die "Unsafe $client_label home path: $client_home"
home_parent=$(CDPATH= cd -- "$(dirname -- "$client_home")" && pwd -P) || die "Could not resolve $client_label home parent: $client_home"
client_home=$home_parent/$(basename -- "$client_home")
mkdir -p "$client_home"
assert_path_chain "$client_home" || die "Unsafe $client_label home path: $client_home"

# 只规范合并器管理的表名、provider 和 V2 键，其余行原样传递。
checked_toml_lines() {
    config_path=$1
    if ! awk -v mode="${2:-}" '
        function trim(value) { sub(/^[[:space:]]*/, "", value); sub(/[[:space:]]*$/, "", value); return value }
        function fail(message) { printf "%s:%d: unsupported TOML syntax for safe merge: %s\n", FILENAME, FNR, message > "/dev/stderr"; invalid = 1 }
        function closed(value, expand, position, character, basic, literal, array_depth, inline_depth, start, field) {
            basic = 0; literal = 0; array_depth = 0; inline_depth = 0
            for (position = 1; position <= length(value); position++) {
                character = substr(value, position, 1)
                if (basic) { if (character == "\\") position++; else if (character == "\"") basic = 0; continue }
                if (literal) { if (character == "\047") literal = 0; continue }
                if (character == "#") break
                # 内联表只取第一层的字段边界，嵌套值及字符串原样保留。
                if (expand && !array_depth) {
                    if (!inline_depth && character == "{") start = position + 1
                    if (inline_depth == 1 && (character == "," || character == "}")) {
                        field = trim(substr(value, start, position - start))
                        if (field != "") inline_fields[++field_count] = field
                        start = position + 1
                        if (character == "}") inline_suffix = substr(value, start)
                    }
                }
                if (substr(value, position, 3) ~ /^("""|\047\047\047)$/) return 0
                if (character == "\"") basic = 1
                else if (character == "\047") literal = 1
                else if (character == "[") array_depth++
                else if (character == "]") array_depth--
                else if (character == "{") inline_depth++
                else if (character == "}") inline_depth--
                if (array_depth < 0 || inline_depth < 0) return 0
            }
            value_end = position - 1
            return !basic && !literal && array_depth == 0 && inline_depth == 0
        }
        function hex_digit(character, position) {
            position = index("0123456789abcdef", tolower(character))
            return position ? position - 1 : -1
        }
        function safe_quoted_key(key, quote, position, character, digits, count, codepoint, decoded, digit_value) {
            quoted_key_value = ""
            if (length(key) < 2) return 0
            quote = substr(key, 1, 1)
            if (quote != "\"" && quote != "\047") return 0
            if (substr(key, length(key), 1) != quote) return 0
            decoded = ""
            for (position = 2; position < length(key); position++) {
                character = substr(key, position, 1)
                if (character ~ /[[:cntrl:]]/) return 0
                if (quote == "\047") {
                    if (character == "\047") return 0
                    decoded = decoded character
                    continue
                }
                if (character == "\"") return 0
                if (character != "\\") { decoded = decoded character; continue }
                position++
                if (position >= length(key)) return 0
                character = substr(key, position, 1)
                if (character == "u" || character == "U") {
                    count = (character == "u") ? 4 : 8
                    if (position + count >= length(key)) return 0
                    codepoint = 0
                    for (digits = 1; digits <= count; digits++) {
                        digit_value = hex_digit(substr(key, position + digits, 1))
                        if (digit_value < 0) return 0
                        codepoint = codepoint * 16 + digit_value
                    }
                    if (codepoint > 1114111 || (codepoint >= 55296 && codepoint <= 57343)) return 0
                    if (codepoint >= 32 && codepoint <= 126) decoded = decoded sprintf("%c", codepoint)
                    else decoded = decoded "\001"
                    position += count
                } else if (character == "\"" || character == "\\") decoded = decoded character
                else if (character == "b" || character == "t" || character == "n" || character == "f" || character == "r") decoded = decoded "\001"
                else return 0
            }
            quoted_key_value = decoded
            return 1
        }
        function safe_key(key) {
            key_identity = key
            if (key ~ /^[A-Za-z][A-Za-z0-9_-]*$/) return 1
            if (!safe_quoted_key(key)) return 0
            key_identity = quoted_key_value
            return 1
        }
        function assignment_separator(line, position, character, basic, literal) {
            basic = 0; literal = 0
            for (position = 1; position <= length(line); position++) {
                character = substr(line, position, 1)
                if (basic) { if (character == "\\") position++; else if (character == "\"") basic = 0; continue }
                if (literal) { if (character == "\047") literal = 0; continue }
                if (character == "\"") basic = 1
                else if (character == "\047") literal = 1
                else if (character == "=") return position
            }
            return 0
        }
        function table_header(line, opening, position, character, basic, literal, suffix, start, part) {
            basic = 0; literal = 0
            start = opening + 1; depth = 0
            parts[1] = parts[2] = parts[3] = ""
            for (position = opening + 1; position <= length(line); position++) {
                character = substr(line, position, 1)
                if (basic) { if (character == "\\") position++; else if (character == "\"") basic = 0; continue }
                if (literal) { if (character == "\047") literal = 0; continue }
                if (character == "\"") { basic = 1; continue }
                if (character == "\047") { literal = 1; continue }
                if (character == "[") return 0
                if (character == "." || character == "]") {
                    part = trim(substr(line, start, position - start))
                    parts[++depth] = safe_quoted_key(part) ? quoted_key_value : part
                    if (depth == 2) provider_id = part
                    start = position + 1
                }
                if (character == "]") {
                    if (opening == 2 && substr(line, position + 1, 1) != "]") return 0
                    suffix = substr(line, position + opening)
                    if (suffix !~ /^[[:space:]]*(#.*)?$/) return 0
                    header = trim(substr(line, opening + 1, position - opening - 1))
                    return header != ""
                }
            }
            return 0
        }
        function managed(section, key) {
            return (section == "root" && key ~ /^(model|model_reasoning_effort|sandbox_mode|approval_policy|approvals_reviewer)$/) || (section == "agents" && key == "max_threads") || (section == "features" && key == "goals")
        }
        function provider_setting(key) { return key ~ /^(request_max_retries|stream_max_retries|stream_idle_timeout_ms|websocket_connect_timeout_ms)$/ }
        BEGIN { section = "root" }
        # 仅移除受管的 enabled，合并时从模板填入；其余字段仍留在内联表中。
        function inline_options(    i, field, pos, options, found) {
            for (i = 1; i <= field_count; i++) {
                field = inline_fields[i]
                pos = assignment_separator(field)
                if (!pos || !table_header("[" substr(field, 1, pos-1) "]", 1)) fail("invalid inline key")
                if (parts[1] == "enabled") {
                    if (depth != 1 || found++ || trim(substr(field, pos+1)) !~ /^(true|false)$/) fail("invalid or repeated inline enabled")
                } else options = options (options ? ", " : "") field
            }
            return "{" options "}" inline_suffix
        }
        {
            line = trim($0)
            if (line == "" || line ~ /^#/) { print; next }
            if (line ~ /^\[/) {
                opening = (line ~ /^\[\[/) ? 2 : 1
                if (!table_header(line, opening)) { fail("ambiguous table header"); next }
                single = depth == 1 && (parts[1] == "agents" || parts[1] == "features")
                v2 = parts[1] == "features" && parts[2] == "multi_agent_v2"
                if (managed("root", parts[1]) || (single && opening == 2) ||
                    (parts[1] == "agents" && managed("agents", parts[2])) ||
                    (parts[1] == "features" && parts[2] == "goals") ||
                    (v2 && ((depth == 2 && opening == 2) || parts[3] == "enabled")) ||
                    (parts[1] == "model_providers" && provider_setting(parts[3]))) {
                    fail("table conflicts with a managed setting"); next
                }
                provider = opening == 1 && depth == 2 && parts[1] == "model_providers"
                if (v2) {
                    v2_table = 1
                    if (depth == 2 && v2_header++) fail("repeated multi_agent_v2 table")
                }
                section = "other"
                if (single || provider || (v2 && depth == 2)) {
                    if (provider && parts[2] == "openai") {
                        section = "model_providers.openai"
                        provider = 0
                    } else if (provider) {
                        section = "model_providers." provider_id
                        provider_found = 1
                    } else section = v2 ? "features.multi_agent_v2" : parts[1]
                    start = index($0, header)
                    $0 = substr($0, 1, start-1) section substr($0, start+length(header))
                }
                print
                next
            }
            separator = assignment_separator(line)
            if (separator == 0) { fail("unrecognized line"); next }
            key = trim(substr(line, 1, separator - 1)); value = substr(line, separator + 1)
            if (!safe_key(key)) { fail("unsupported key syntax"); next }
            if (section == "root" && (key_identity == "agents" || key_identity == "features")) { fail("key conflicts with a managed table"); next }
            if (managed(section, key_identity) && key != key_identity) { fail("quoted key aliases a managed key"); next }
            v2_key = section == "features" && key_identity == "multi_agent_v2"
            expand = v2_key && trim(value) ~ /^\{/
            if (!closed(value, expand)) { fail("cross-line or unclosed value"); next }
            if (section == "root" && key_identity == "model_provider") {
                non_default_provider = !safe_quoted_key(trim(substr(value, 1, value_end))) || quoted_key_value != "openai"
            }
            v2_flag = v2_key || (section == "features.multi_agent_v2" && key_identity == "enabled")
            if (expand) {
                if (inline_suffix !~ /^[[:space:]]*(#.*)?$/) fail("unexpected text after inline table")
                value = inline_options()
                $0 = key_identity " = " value
            } else if (v2_flag && trim(value) !~ /^(true|false)[[:space:]]*(#.*)?$/) { fail("expected boolean for " section "." key_identity); next }
            canonical = v2_flag || (provider && provider_setting(key_identity))
            if ((managed(section, key_identity) || canonical) && seen[section "/" key_identity]++) fail("repeated managed key")
            if (canonical && key != key_identity) print key_identity "=" value
            else print
        }
        END {
            if (v2_table && seen["features/multi_agent_v2"]) fail("multi_agent_v2 is both a setting and a table")
            if (v2_table && !v2_header) print "[features.multi_agent_v2]"
            if (!invalid && mode == "check-provider" && non_default_provider && !provider_found)
                print "No [model_providers.<provider-id>] table found in " FILENAME "; skipped managed model provider settings." > "/dev/stderr"
            exit invalid ? 1 : 0
        }
    ' "$config_path"; then
        die "Refusing unsafe TOML merge input: $config_path"
    fi
}

merge_managed_config() {
    config_input=$1
    config_output=$2
    awk '
        BEGIN {
            current = "root"
            source_section = "root"
            # 子表可以出现在 [features] 之后，先确认是否应管理子表的 enabled。
            while ((status = getline line < ARGV[3]) > 0)
                if (line ~ /^[[:space:]]*\[[[:space:]]*features\.multi_agent_v2[[:space:]]*\]/) v2_table = 1
            close(ARGV[3])
            if (status < 0) exit 1
            provider_order[1] = "request_max_retries"; provider_order[2] = "stream_max_retries"
            provider_order[3] = "stream_idle_timeout_ms"; provider_order[4] = "websocket_connect_timeout_ms"
        }
        function managed(section, key) {
            return (section == "root" && (key == "model" || key == "model_reasoning_effort" || key == "sandbox_mode" || key == "approval_policy" || key == "approvals_reviewer")) || (section == "agents" && key == "max_threads") || (section == "features" && key ~ /^(goals|multi_agent_v2)$/) || (section == "features.multi_agent_v2" && key == "enabled")
        }
        function unquoted(line, delimiter, position, character, basic, literal) {
            basic = 0; literal = 0
            for (position = 1; position <= length(line); position++) {
                character = substr(line, position, 1)
                if (basic) { if (character == "\\") position++; else if (character == "\"") basic = 0; continue }
                if (literal) { if (character == "\047") literal = 0; continue }
                if (character == "\"") basic = 1
                else if (character == "\047") literal = 1
                else if (character == delimiter) return position
            }
            return 0
        }
        function table_name(line) {
            sub(/^[[:space:]]*\[/, "", line)
            line = substr(line, 1, unquoted(line, "]") - 1)
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", line)
            return line
        }
        function comment(line, start) {
            start = unquoted(line, "#")
            return start ? " " substr(line, start) : ""
        }
        function flush_managed(section, key, position, count) {
            if (section == "root") { order[1]="model"; order[2]="model_reasoning_effort"; order[3]="sandbox_mode"; order[4]="approval_policy"; order[5]="approvals_reviewer"; count=5 }
            else if (section == "agents") { order[1]="max_threads"; count=1 }
            else if (section == "features") { order[1]="goals"; order[2]="multi_agent_v2"; count=v2_table ? 1 : 2 }
            else if (section == "features.multi_agent_v2") { order[1]="enabled"; count=1 }
            else return
            for (position=1; position<=count; position++) { key=order[position]; if (!seen[section SUBSEP key]) { print key " = " value[section SUBSEP key]; seen[section SUBSEP key]=1 } }
        }
        function is_provider_section(section) { return sub(/^model_providers\./, "", section) && section != "openai" && !unquoted(section, ".") }
        function flush_provider(key, position) {
            if (!in_provider) return
            for (position=1; position<=4; position++) { key=provider_order[position]; if (!provider_seen[key]) { print key " = " provider_value[key]; provider_seen[key]=1 } }
        }
        FILENAME == ARGV[1] {
            if ($0 ~ /^[[:space:]]*\[\[/) { source_section="other"; next }
            if ($0 ~ /^[[:space:]]*\[/) { header=table_name($0); source_section=(header=="agents" || header=="features") ? header : "other"; next }
            separator = index($0, "=")
            if (!separator) next
            key = substr($0, 1, separator-1)
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", key)
            if (managed(source_section, key)) {
                setting = substr($0, separator+1)
                gsub(/^[[:space:]]+|[[:space:]]+$/, "", setting)
                value[source_section SUBSEP key] = setting
                if (source_section == "features" && key == "multi_agent_v2") value["features.multi_agent_v2" SUBSEP "enabled"] = setting
            }
            next
        }
        FILENAME == ARGV[2] {
            if ($0 ~ /^[[:space:]]*[A-Za-z][A-Za-z0-9_-]*[[:space:]]*=/) { key=$0; sub(/^[[:space:]]*/,"",key); sub(/[[:space:]]*=.*/,"",key); provider_value[key]=substr($0,index($0,"=")+1); gsub(/^[[:space:]]+|[[:space:]]+$/,"",provider_value[key]) }
            next
        }
        {
            if ($0 ~ /^[[:space:]]*\[\[/) { flush_managed(current); flush_provider(); current="other"; in_provider=0; for (provider_key in provider_seen) delete provider_seen[provider_key]; print; next }
            if ($0 ~ /^[[:space:]]*\[/) {
                flush_managed(current); flush_provider()
                header=table_name($0)
                current=(header=="agents" || header=="features" || header=="features.multi_agent_v2") ? header : "other"; in_provider=is_provider_section(header); for (provider_key in provider_seen) delete provider_seen[provider_key]; if (current=="agents" || current=="features") present[current]=1; print; next
            }
            if (in_provider && $0 ~ /^[[:space:]]*[A-Za-z][A-Za-z0-9_-]*[[:space:]]*=/) { key=$0; sub(/^[[:space:]]*/,"",key); sub(/[[:space:]]*=.*/,"",key); if (key in provider_value && !provider_seen[key]) { print key " = " provider_value[key] comment($0); provider_seen[key]=1; next } }
            if (current == "features" && $0 ~ /^[[:space:]]*multi_agent_v2[[:space:]]*=[[:space:]]*\{/) {
                key = "features" SUBSEP "multi_agent_v2"
                sub(/^[^{]*\{/, "multi_agent_v2 = {enabled = " value[key] ($0 ~ /^[^{]*\{\}/ ? "" : ", "))
                seen[key] = 1
                print; next
            }
            if (index($0,"=")>0) { key=substr($0,1,index($0,"=")-1); gsub(/^[[:space:]]+|[[:space:]]+$/,"",key); if (managed(current,key) && !seen[current SUBSEP key]) { print key " = " value[current SUBSEP key] comment($0); seen[current SUBSEP key]=1; next } }
            print
        }
        END {
            required["root" SUBSEP "model"]=1; required["root" SUBSEP "model_reasoning_effort"]=1; required["root" SUBSEP "sandbox_mode"]=1; required["root" SUBSEP "approval_policy"]=1; required["root" SUBSEP "approvals_reviewer"]=1; required["agents" SUBSEP "max_threads"]=1; required["features" SUBSEP "goals"]=1
            required["features" SUBSEP "multi_agent_v2"]=1
            for (setting in required) if (!(setting in value)) { print "Missing managed config setting: " setting > "/dev/stderr"; exit 1 }
            for (position=1; position<=4; position++) if (!(provider_order[position] in provider_value)) { print "Missing managed model provider setting: " provider_order[position] > "/dev/stderr"; exit 1 }
            flush_managed(current); flush_provider()
            if (!present["agents"]) { print ""; print "[agents]"; flush_managed("agents") }
            if (!present["features"]) { print ""; print "[features]"; flush_managed("features") }
        }
    ' "$source_config" "$source_model_provider_settings" "$config_input" > "$config_output" || die "Could not merge Codex TOML configuration."
}

for target_spec in \
    "$client_home/AGENTS.md file" \
    "$client_home/docs directory"; do
    target_path=${target_spec% *}
    target_kind=${target_spec##* }
    assert_target "$target_path" "$target_kind" || die "Unsafe install target: $target_path"
done
if [ "$role_kind" = toml ]; then
    assert_target "$client_home/agents/ai-vibecode-superpower" directory || die "Unsafe install target: $client_home/agents/ai-vibecode-superpower"
else
    while IFS= read -r agent_name || [ -n "$agent_name" ]; do
        [ -n "$agent_name" ] || continue
        assert_target "$client_home/agents/$agent_name" file || die "Unsafe install target: $client_home/agents/$agent_name"
    done < "$render_dir/names.txt"
fi
legacy_agents_dir=$client_home/agents/ai-vibecode-superpower
legacy_agents_managed=0
if [ "$role_kind" = md ] && [ -d "$legacy_agents_dir" ]; then
    if legacy_dir_matches_render "$legacy_agents_dir"; then
        assert_target "$legacy_agents_dir" directory || die "Unsafe install target: $legacy_agents_dir"
        legacy_agents_managed=1
    else
        printf '%s\n' "Warning: legacy managed agent directory does not match the preset; left untouched: $legacy_agents_dir" >&2
    fi
fi
managed_list=$client_home/agents/.ai-vibecode-superpower.managed
stale_list=$render_dir/stale.txt
: > "$stale_list"
if [ "$role_kind" = md ] && [ -f "$managed_list" ]; then
    while IFS= read -r managed_name || [ -n "$managed_name" ]; do
        managed_name=$(trim_ws "$managed_name")
        [ -n "$managed_name" ] || continue
        printf '%s\n' "$managed_name" | grep -Eq '^[A-Za-z0-9][A-Za-z0-9._-]*\.md$' || continue
        path_exists "$client_home/agents/$managed_name" || continue
        LC_ALL=C grep -Fqx -- "$managed_name" "$render_dir/names.txt" && continue
        printf '%s\n' "$managed_name" >> "$stale_list"
    done < "$managed_list"
fi
if [ "$role_kind" = md ]; then
    while IFS= read -r stale_name || [ -n "$stale_name" ]; do
        [ -n "$stale_name" ] || continue
        assert_target "$client_home/agents/$stale_name" file || die "Unsafe install target: $client_home/agents/$stale_name"
    done < "$stale_list"
fi
if [ "$has_config" -eq 1 ]; then
    assert_target "$client_home/config.toml" file || die "Unsafe install target: $client_home/config.toml"
fi
for skill_spec in $skill_specs; do
    assert_target "$client_home/skills/${skill_spec%%:*}" directory || die "Unsafe install target: $client_home/skills/${skill_spec%%:*}"
done
for container_path in "$client_home/agents" "$client_home/skills" "$client_home/backups"; do
    assert_directory_container "$container_path" || die "Unsafe managed container: $container_path"
done

has_state() {
    state_name=$1
    target_name=$2
    [ -f "$stage_dir/state/$state_name/$target_name" ]
}

mark_state() {
    state_name=$1
    target_name=$2
    marker=$stage_dir/state/$state_name/$target_name
    mkdir -p -- "$(dirname -- "$marker")"
    : > "$marker"
}

assert_directory_container "$client_home" || die 'Unsafe client home container.'
stage_dir=$(mktemp -d "$client_home/.install-stage.XXXXXX") || die 'Could not create staging directory.'
assert_directory_container "$stage_dir" || die 'Unsafe staging directory.'
backup_dir=
manifest=
completed=0
rollback() {
    rollback_failed=0
    [ -n "$manifest" ] && [ -f "$manifest" ] || return 0
    while IFS="$(printf '\t')" read -r target_name target_path candidate_path target_kind target_operation; do
        if [ -f "$stage_dir/state/install-started/$target_name" ] && path_exists "$target_path"; then
            if [ -L "$target_path" ] || ! rm -rf -- "$target_path"; then
                printf '%s\n' "Rollback failed removing $target_path" >&2
                rollback_failed=1
            fi
        fi
    done < "$manifest"
    while IFS="$(printf '\t')" read -r target_name target_path candidate_path target_kind target_operation; do
        backup_path=$backup_dir/$target_name
        if [ -f "$stage_dir/state/backed-up/$target_name" ] && path_exists "$backup_path"; then
            if ! assert_path_chain "$target_path"; then
                printf '%s\n' "Rollback refused unsafe destination: $target_path" >&2
                rollback_failed=1
            elif path_exists "$target_path"; then
                printf '%s\n' "Rollback could not restore because destination exists: $target_path" >&2
                rollback_failed=1
            elif ! mkdir -p -- "$(dirname -- "$target_path")" || ! mv -- "$backup_path" "$target_path"; then
                printf '%s\n' "Rollback failed restoring $target_path" >&2
                rollback_failed=1
            fi
        fi
    done < "$manifest"
    if [ "$rollback_failed" -ne 0 ]; then
        printf '%s\n' "Rollback was incomplete; backup retained at $backup_dir" >&2
    fi
}

cleanup() {
    status=$?
    if [ "$completed" -ne 1 ]; then
        set +e
        rollback
    fi
    if [ -n "$stage_dir" ] && [ -d "$stage_dir" ]; then rm -rf -- "$stage_dir"; fi
    if [ -n "$render_dir" ] && [ -d "$render_dir" ]; then rm -rf -- "$render_dir"; fi
    exit "$status"
}
trap cleanup EXIT HUP INT TERM

mkdir -p -- "$stage_dir/state/backed-up" "$stage_dir/state/install-started" "$stage_dir/agents" "$stage_dir/skills"
cp "$source_instructions" "$stage_dir/AGENTS.md"
cp -R "$source_docs" "$stage_dir/docs"
if [ "$role_kind" = md ]; then
    while IFS= read -r rendered_name || [ -n "$rendered_name" ]; do
        [ -n "$rendered_name" ] || continue
        cp -- "$render_dir/files/$rendered_name" "$stage_dir/agents/$rendered_name"
    done < "$render_dir/names.txt"
    LC_ALL=C sort "$render_dir/names.txt" > "$stage_dir/agents/.ai-vibecode-superpower.managed"
else
    mkdir -p -- "$stage_dir/agents/ai-vibecode-superpower"
    while IFS= read -r rendered_name || [ -n "$rendered_name" ]; do
        [ -n "$rendered_name" ] || continue
        cp -- "$render_dir/files/$rendered_name" "$stage_dir/agents/ai-vibecode-superpower/$rendered_name"
    done < "$render_dir/names.txt"
fi
for skill_spec in $skill_specs; do cp -R "$(skill_source_dir "$skill_spec")" "$stage_dir/skills/"; done
# 客户端技能资产：把 <client>-global-config/skill-assets/<name>/ 的内容叠加到暂存技能目录。
if [ -d "$skill_assets_dir" ]; then
    for asset_dir in "$skill_assets_dir"/*; do
        [ -d "$asset_dir" ] || continue
        mkdir -p -- "$stage_dir/skills/$(basename -- "$asset_dir")"
        cp -R "$asset_dir/agents" "$stage_dir/skills/$(basename -- "$asset_dir")/"
    done
fi
# SKILL.md 角色清单渲染：骨架保留 <!-- preset-roles --> 占位符，安装时替换为当前宿主小节的角色清单。
skill_doc=$stage_dir/skills/orchestrate-model-workflow/SKILL.md
if [ -f "$skill_doc" ]; then
    role_marker_status=0
    LC_ALL=C grep -qF -- '<!-- preset-roles -->' "$skill_doc" || role_marker_status=$?
    [ "$role_marker_status" -le 1 ] || die "Could not inspect $skill_doc"
    if [ "$role_marker_status" -eq 0 ]; then
        if ! LC_ALL=C awk -v route_file="$render_dir/route.txt" '
            BEGIN {
                route = ""
                first = 1
                while ((getline routeline < route_file) > 0) {
                    if (first) { route = routeline; first = 0 } else { route = route "\n" routeline }
                }
                close(route_file)
            }
            {
                line = $0
                while ((marker_pos = index(line, "<!-- preset-roles -->")) > 0) {
                    line = substr(line, 1, marker_pos - 1) route substr(line, marker_pos + 21)
                }
                print line
            }
        ' "$skill_doc" > "$skill_doc.rendered"; then
            die 'Could not render the skill role route.'
        fi
        mv -- "$skill_doc.rendered" "$skill_doc"
    fi
fi
if [ "$role_kind" = md ]; then
    assert_agent_structure "$stage_dir/agents" "$role_count"
else
    assert_toml_structure "$stage_dir/agents/ai-vibecode-superpower" "$role_count"
fi
escaped_home=$(printf '%s' "$client_home" | sed 's/[\\&|]/\\&/g')
file_list=$stage_dir/files.list
find "$stage_dir" -type f \( -name '*.md' -o -name '*.toml' -o -name '*.txt' \) -print > "$file_list" || die 'Could not enumerate staged text files.'
while IFS= read -r text_file || [ -n "$text_file" ]; do
    [ "$text_file" = "$file_list" ] && continue
    temporary_file=$text_file.tmp
    sed "s|<${placeholder}>|$escaped_home|g; s|<GLOBAL_HOME>|$escaped_home|g; s|\$${placeholder}|$escaped_home|g" "$text_file" > "$temporary_file" || die "Could not expand placeholders in: $text_file"
    mv "$temporary_file" "$text_file"
done < "$file_list"
rm -f "$file_list"
# 用户配置中的占位符属于原始值，不参与模板展开。
if [ "$skip_config" -eq 1 ]; then printf '%s\n' 'Skipping Codex config.toml (--skip-config).'; fi
if [ "$has_config" -eq 1 ]; then
    checked_toml_lines "$source_config" > /dev/null
    checked_toml_lines "$source_model_provider_settings" > /dev/null
    config_input=$source_config
    if path_exists "$client_home/config.toml"; then
        printf '%s\n' 'Updating Codex config.toml including model, sandbox, approvals, concurrency, features and retries/timeouts for existing custom providers. Use --skip-config to keep local settings.'
        config_input=$stage_dir/existing-config.toml
        checked_toml_lines "$client_home/config.toml" check-provider > "$config_input"
    fi
    merge_managed_config "$config_input" "$stage_dir/config.toml"
    checked_toml_lines "$stage_dir/config.toml" > /dev/null
fi
# 展开后不得残留任一宿主的 home 占位符或未解析 token，否则宿主会读到错误的文档路径。
for guard_file in "$stage_dir/AGENTS.md" "$stage_dir"/skills/*/SKILL.md; do
    [ -f "$guard_file" ] || continue
    guard_status=0
    LC_ALL=C grep -qE '(<(CODEX_HOME|ZCODE_HOME|GLOBAL_HOME)>|[$](CODEX_HOME|ZCODE_HOME)|[{][{])' "$guard_file" || guard_status=$?
    [ "$guard_status" -le 1 ] || die "Could not inspect $guard_file"
    [ "$guard_status" -eq 1 ] || die "Unresolved home placeholder in: $guard_file"
done

manifest=$stage_dir/targets.tsv
printf 'AGENTS.md\t%s\t%s\tfile\treplace\n' "$client_home/AGENTS.md" "$stage_dir/AGENTS.md" > "$manifest"
[ "$has_config" -eq 1 ] && printf 'config.toml\t%s\t%s\tfile\treplace\n' "$client_home/config.toml" "$stage_dir/config.toml" >> "$manifest"
printf 'docs\t%s\t%s\tdirectory\treplace\n' "$client_home/docs" "$stage_dir/docs" >> "$manifest"
if [ "$role_kind" = md ]; then
    while IFS= read -r agent_name || [ -n "$agent_name" ]; do
        [ -n "$agent_name" ] || continue
        printf 'agents/%s\t%s\t%s\tfile\treplace\n' "$agent_name" "$client_home/agents/$agent_name" "$stage_dir/agents/$agent_name" >> "$manifest"
    done < "$render_dir/names.txt"
    while IFS= read -r stale_name || [ -n "$stale_name" ]; do
        [ -n "$stale_name" ] || continue
        printf 'agents/%s\t%s\t-\tfile\tbackup-remove\n' "$stale_name" "$client_home/agents/$stale_name" >> "$manifest"
    done < "$stale_list"
    printf 'agents/.ai-vibecode-superpower.managed\t%s\t%s\tfile\treplace\n' "$managed_list" "$stage_dir/agents/.ai-vibecode-superpower.managed" >> "$manifest"
    [ "$legacy_agents_managed" -eq 1 ] && printf 'agents/ai-vibecode-superpower\t%s\t-\tdirectory\tbackup-remove\n' "$legacy_agents_dir" >> "$manifest"
else
    printf 'agents/ai-vibecode-superpower\t%s\t%s\tdirectory\treplace\n' "$client_home/agents/ai-vibecode-superpower" "$stage_dir/agents/ai-vibecode-superpower" >> "$manifest"
fi
for skill_spec in $skill_specs; do printf 'skills/%s\t%s\t%s\tdirectory\treplace\n' "${skill_spec%%:*}" "$client_home/skills/${skill_spec%%:*}" "$stage_dir/skills/${skill_spec%%:*}" >> "$manifest"; done
has_existing_target=0
while IFS="$(printf '\t')" read -r target_name target_path candidate_path target_kind target_operation; do
    if path_exists "$target_path"; then has_existing_target=1; break; fi
done < "$manifest"
if [ "$has_existing_target" -eq 1 ]; then
    mkdir -p -- "$client_home/backups"
    assert_directory_container "$client_home/backups" || die 'Unsafe backup container.'
    backup_dir=$(mktemp -d "$client_home/backups/backup-$(date +%Y%m%d-%H%M%S).XXXXXX") || die 'Could not create backup directory.'
fi
while IFS="$(printf '\t')" read -r target_name target_path candidate_path target_kind target_operation; do
    assert_target "$target_path" "$target_kind" || die "Unsafe install target: $target_path"
    if [ "$target_operation" = replace ]; then
        path_exists "$candidate_path" || die "Missing staged candidate: $candidate_path"
    elif [ "$target_operation" != backup-remove ]; then
        die "Unknown install operation: $target_operation"
    fi
    if path_exists "$target_path"; then
        [ -n "$backup_dir" ] || die "Existing target has no backup directory: $target_path"
        backup_path=$backup_dir/$target_name
        mkdir -p -- "$(dirname -- "$backup_path")"
        # 先登记，再移动。回滚时同时检查标记和本次备份实物。
        mark_state backed-up "$target_name"
        mv -- "$target_path" "$backup_path"
    fi
    if [ "$target_operation" = replace ]; then
        mark_state install-started "$target_name"
        assert_path_chain "$target_path" || die "Unsafe install destination: $target_path"
        mkdir -p -- "$(dirname -- "$target_path")"
        mv -- "$candidate_path" "$target_path"
    fi
done < "$manifest"
if [ "$role_kind" = md ]; then
    # 平铺目录含用户自建文件：只核对渲染名单内的文件存在且结构合法，不按目录计数。
    while IFS= read -r installed_name || [ -n "$installed_name" ]; do
        [ -n "$installed_name" ] || continue
        if [ ! -f "$client_home/agents/$installed_name" ]; then
            die "Managed agent file missing: $client_home/agents/$installed_name"
        fi
        assert_agent_file "$client_home/agents/$installed_name" || die "Invalid agent profile: $installed_name"
    done < "$render_dir/names.txt"
else
    assert_toml_structure "$client_home/agents/ai-vibecode-superpower" "$role_count"
fi
if [ -s "$render_dir/ignored.txt" ]; then
    while IFS= read -r ignored_note || [ -n "$ignored_note" ]; do
        [ -n "$ignored_note" ] || continue
        printf '%s\n' "Warning: Preset field not consumed: $ignored_note" >&2
    done < "$render_dir/ignored.txt"
fi
variant_labels_note=
if [ -s "$render_dir/variant-labels.txt" ]; then
    variant_labels_note=$(LC_ALL=C awk 'BEGIN { first = 1 } { if (!first) printf ", "; printf "%s", $0; first = 0 }' "$render_dir/variant-labels.txt")
    variant_labels_note=" (provider variants: $variant_labels_note"
    if [ "$SEL_DEFAULT" = 0 ]; then variant_labels_note="$variant_labels_note; default group not installed"; fi
    variant_labels_note="$variant_labels_note)"
elif [ -n "${SEL_SINGLE_LABEL:-}" ]; then
    variant_labels_note=" (provider group: $SEL_SINGLE_LABEL)"
fi
completed=1
printf '%s\n' "$client_label configuration installed in: $client_home" "Preset '$preset_display_name' rendered $role_count roles.${variant_labels_note}" 'Standalone skills and managed agent roles installed.' "Restart $client_label to load the new configuration and skills."
if [ "$client" = zcode ]; then printf '%s\n' 'Unmanaged ZCode state (cli/, v2/, plugins, other skills and agents) was not modified.'; fi
if [ -n "$backup_dir" ]; then printf '%s\n' "Backup directory: $backup_dir"; fi
