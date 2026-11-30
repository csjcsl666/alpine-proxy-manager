# shellcheck shell=sh
# 资源管理 (APM 自身的系统级功能, 不属于任何 Core)
#
# 两层架构
#   公共层 (本文件)  内存档位分类 资源状态 (正常 警告 危险) 启用与关闭 持久记录用户选择 默认自动检测
#                    只用 environment 的探测与 core_discover 的通用事实 不引用任何 Core 的内部模块
#   适配层           每个 Core 一个文件 lib/resource_<core>.sh 只提供函数 公共层按名字发现它们 适配层不调用公共层的启用与关闭
#                    接口 (<key> 是 Core 键 例如 singbox)
#                      resource_adapter_<key>_present      该 Core 已安装并由 Manager 管理时返回 0
#                      resource_adapter_<key>_note TIER     输出该 Core 在某档位的说明 (没有则不输出)
#                    没有适配层的 Core (目前是 Snell 与 AnyTLS Gateway) 被明确标为 暂不支持 不套用别的 Core 的策略
#
# 1.0.0 能实际做的
#   监控 (只读) 内存上限 当前 匿名 cgroup 的 oom_kill 与 max 事件
#   保护 (按档位 只有 64 与 128 MiB 档) 复用 lowmem 的 TCP 缓冲 SSH 保护 OOM 取证 它们自带原值保存与恢复
#   尚未实现 CPU 监控 文件描述符 TCP 重传率 连接数趋势 它们在状态页明确显示 未实现 不虚构
#   不做 自动杀连接 自动重启 Core 清理连接池 修改 Core 配置 修改拥塞控制与路由
#
# 用户选择持久化在 resource.conf: mode=auto 表示启用 mode=off 表示用户关闭
#   用户关闭后任何自动检测都不会再启用 只有用户手动启用才会改变

RES_SCHEMA=1
RES_ADAPTERS="singbox"
# 档位分类的边界只是把实际读到的有效内存上限归到最近的常见规格 (例如容器实际显示 62 MiB 归 64 MiB 档) 不是行为阈值
RES_TIER_64_MAX=72
RES_TIER_128_MAX=160
RES_TIER_256_MAX=320
RES_TIER_512_MAX=640

_res_conf() { printf '%s/resource.conf' "$(state_etc)"; }
_res_last() { printf '%s/resource.last' "$(state_var)"; }

# 档位: 64 128 256 512 1024 (1 GiB 及以上) unknown
resource_tier() { # LIMIT_BYTES
    local _m
    case ${1:-} in ''|*[!0-9]*) printf 'unknown'; return 0 ;; esac
    [ "$1" -gt 0 ] || { printf 'unknown'; return 0; }
    _m=$(($1 / 1048576))
    if [ "$_m" -le "$RES_TIER_64_MAX" ]; then printf 64
    elif [ "$_m" -le "$RES_TIER_128_MAX" ]; then printf 128
    elif [ "$_m" -le "$RES_TIER_256_MAX" ]; then printf 256
    elif [ "$_m" -le "$RES_TIER_512_MAX" ]; then printf 512
    else printf 1024; fi
}

resource_tier_policy() { # TIER
    case $1 in
        64) printf '严格保护 (低内存保护 暂不提供未经验证的具体连接数上限)' ;;
        128) printf '低内存管理 (低内存保护 只有模拟验证 尚无真实 VPS 验证)' ;;
        256) printf '监控优先 (不主动限制连接数 设计方向 没有实测)' ;;
        512) printf '常规监控与异常预警 (设计方向 没有实测)' ;;
        1024) printf '常规资源管理 (不施加低内存限制 设计方向 没有实测)' ;;
        *) printf '无法确定内存上限 不套用任何档位策略' ;;
    esac
}

# 档位是否需要应用系统级保护 (只有 64 与 128 MiB 档 其余档位只监控)
resource_tier_protects() { case $1 in 64|128) return 0 ;; *) return 1 ;; esac; }

# 用户选择: auto | off | unset (没有记录) | denied (读不到)
resource_mode() {
    local _c _v
    _c=$(_res_conf)
    if [ -e "$_c" ] && [ ! -r "$_c" ]; then printf 'denied'; return 0; fi
    [ -f "$_c" ] || { printf 'unset'; return 0; }
    _v=$(kv_get "$_c" mode)
    case $_v in auto|off) printf '%s' "$_v" ;; *) printf 'unset' ;; esac
}

_res_write_mode() { # auto|off  decided_by(user|auto)
    _lm_write_kv "$(_res_conf)" 600 <<EOS
schema=$RES_SCHEMA
mode=$1
decided_by=$2
updated_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)
EOS
}

# ---- 适配层发现 (只按函数名 不引用 Core 内部) ----

# 输出 已有适配层且已安装的 Core 键 (空格分隔) 到 RES_PRESENT 没有适配层但已安装的 Core 键到 RES_UNSUPPORTED
resource_scan_cores() {
    local _k
    RES_PRESENT=
    RES_UNSUPPORTED=
    for _k in $CORE_KEYS; do
        if command -v "resource_adapter_${_k}_present" >/dev/null 2>&1; then
            if "resource_adapter_${_k}_present"; then RES_PRESENT="$RES_PRESENT $_k"; fi
        else
            core_discover "$_k"
            [ "$CF_INSTALLED" = no ] || RES_UNSUPPORTED="$RES_UNSUPPORTED $_k"
        fi
    done
    RES_PRESENT=${RES_PRESENT# }
    RES_UNSUPPORTED=${RES_UNSUPPORTED# }
}

# ---- 监控 (只读) ----

# cgroup 事件计数: RES_OOM RES_MAX (读不到为空)
_res_events() {
    local _d _k _v
    RES_OOM=
    RES_MAX=
    _d=$(_lm_cg_dir) || return 1
    while read -r _k _v; do
        case $_k in oom_kill) RES_OOM=$_v ;; max) RES_MAX=$_v ;; esac
    done < "$_d/memory.events" 2>/dev/null
    [ -n "$RES_OOM" ] || [ -n "$RES_MAX" ]
}

# 上一次记录的计数 RES_LAST_OOM RES_LAST_MAX (没有记录为空)
_res_read_last() {
    RES_LAST_OOM=
    RES_LAST_MAX=
    [ -f "$(_res_last)" ] || return 0
    RES_LAST_OOM=$(kv_get "$(_res_last)" oom_kill)
    RES_LAST_MAX=$(kv_get "$(_res_last)" max)
}

# 资源状态 正常 警告 危险 依据只有两类有数据支持的信号 (见策略报告第 16.5 节)
#   危险 oom_kill 比上次记录增加 或 没有记录且累计大于 0
#   警告 oom_kill 累计大于 0 但没有新增 或 max 事件比上次记录增加 (出现内存回收压力)
#   百分比阈值没有数据 不使用 其他信号只显示
# 输出 level|原因 level 是 normal warning danger unknown
resource_level() {
    _res_events || { printf 'unknown|读不到 cgroup v2 的 memory.events'; return 0; }
    _res_read_last
    if [ "${RES_OOM:-0}" -gt 0 ] 2>/dev/null; then
        if [ -z "$RES_LAST_OOM" ] || [ "$RES_OOM" -gt "$RES_LAST_OOM" ] 2>/dev/null; then
            printf 'danger|发生 OOM 终止 (累计 %s 次 上次记录 %s)' "$RES_OOM" "${RES_LAST_OOM:-无}"
            return 0
        fi
        printf 'warning|历史上发生过 OOM (累计 %s 次) 本次没有新增' "$RES_OOM"
        return 0
    fi
    if [ -n "$RES_LAST_MAX" ] && [ "${RES_MAX:-0}" -gt "$RES_LAST_MAX" ] 2>/dev/null; then
        printf 'warning|内存回收压力增加 (max 事件 %s 上次记录 %s)' "$RES_MAX" "$RES_LAST_MAX"
        return 0
    fi
    printf 'normal|没有 OOM 记录 没有新增的内存回收压力'
}

# 记录当前计数, 供下次比较 需要 root 能写 失败不影响显示
_res_record() {
    [ -n "${RES_OOM:-}${RES_MAX:-}" ] || return 0
    env_is_root || return 0
    _lm_write_kv "$(_res_last)" 600 <<EOS 2>/dev/null
oom_kill=${RES_OOM:-0}
max=${RES_MAX:-0}
EOS
    return 0
}

_res_level_label() {
    case $1 in
        normal) printf '正常' ;; warning) printf '警告' ;; danger) printf '危险' ;; *) printf '未知' ;;
    esac
}

# ---- 状态 ----

resource_status() {
    local _mode _tier _k _lv _lvl _why _n
    env_probe_memory
    resource_scan_cores
    _mode=$(resource_mode)
    _tier=$(resource_tier "${ENV_MEM_LIMIT:-0}")
    printf '资源管理\n'
    case $_mode in
        auto) printf '  状态：已启用\n' ;;
        off) printf '  状态：已关闭 (用户选择 不会被自动检测重新开启)\n' ;;
        denied) printf '  状态：需要 root 才能判断\n' ;;
        *) printf '  状态：尚未检测 (首次检测会在检测到受支持的 Core 时自动启用)\n' ;;
    esac
    if [ "${ENV_MEM_LIMIT:-0}" -gt 0 ] 2>/dev/null; then
        printf '  内存上限：%s MiB (%s)\n' "$((ENV_MEM_LIMIT / 1048576))" "$ENV_MEM_LIMIT_SRC"
    else
        printf '  内存上限：未知\n'
    fi
    printf '  档位：%s\n' "$(case $_tier in unknown) printf '未知' ;; 1024) printf '1 GiB 及以上' ;; *) printf '%s MiB' "$_tier" ;; esac)"
    printf '  档位策略：%s\n' "$(resource_tier_policy "$_tier")"
    if [ -n "$RES_PRESENT" ]; then
        printf '  受支持的 Core：%s\n' "$RES_PRESENT"
        for _k in $RES_PRESENT; do
            _n=$("resource_adapter_${_k}_note" "$_tier" 2>/dev/null)
            [ -z "$_n" ] || printf '    %s\n' "$_n"
        done
    else
        printf '  受支持的 Core：没有\n'
    fi
    for _k in $RES_UNSUPPORTED; do
        printf '  暂不支持：%s (本版本没有该 Core 的资源适配层 不会套用其他 Core 的策略 后续 1.x 版本接入)\n' "$(core_name "$_k")"
    done
    _lv=$(resource_level)
    _lvl=${_lv%%|*}
    _why=${_lv#*|}
    printf '  资源状态：%s (%s)\n' "$(_res_level_label "$_lvl")" "$_why"
    if _res_events; then
        printf '  内存事件：oom_kill %s 次 max %s 次 (cgroup 累计)\n' "${RES_OOM:-0}" "${RES_MAX:-0}"
    fi
    if [ "${ENV_MEM_CUR:-0}" -ge 0 ] 2>/dev/null && [ "${ENV_MEM_LIMIT:-0}" -gt 0 ] 2>/dev/null; then
        printf '  内存使用：%s / %s MiB' "$((ENV_MEM_CUR / 1048576))" "$((ENV_MEM_LIMIT / 1048576))"
        [ -z "${ENV_MEM_ANON:-}" ] || printf ' (匿名 %s MiB)' "$((ENV_MEM_ANON / 1048576))"
        printf '\n'
    fi
    case $(resource_protection) in
        on) printf '  系统级保护：已开启并独立于 TUI 持续生效 (低内存保护 修改过的参数可随时恢复)\n' ;;
        off) printf '  系统级保护：用户已关闭 不再推荐\n' ;;
        *)
            if resource_tier_protects "$_tier"; then
                printf '  系统级保护：未开启 (该档位建议开启 修改系统参数 需要管理员确认 proxy-manager resource protect plan 查看变更)\n'
            else
                printf '  系统级保护：无 (该档位只监控 不修改 TCP 缓冲与连接数)\n'
            fi ;;
    esac
    printf '  尚未实现的监控：CPU 使用率 文件描述符 TCP 重传率 连接数趋势 (后续版本)\n'
    _res_record
}

# ---- 启用 关闭 自动检测 ----
# 监控与系统级保护是两件事
#   监控 (mode)       只读 /proc 与 /sys 不常驻 不后台轮询 首次检测到受支持的 Core 自动开启 不需要确认
#                     实时部分跟随 TUI 生命周期 (打开时采集 退出即停) 历史事件来自系统自己的计数器 (memory.events)
#   系统级保护 (lowmem) 修改系统参数 (TCP 缓冲 sshd 的 oom_score_adj 与 OpenRC 服务) 必须先展示具体变更并由管理员明确确认
#                     已授权的保护独立于 TUI 持续生效 只有用户关闭保护或关闭资源管理时才恢复
#   protection 字段  on (已授权并应用) off (用户关闭或拒绝 不再推荐) 没有字段 (尚未决定 只推荐)

_res_log_file() { printf '%s/resource.log' "$(state_var)"; }

# 执行日志 (追加 限制大小 只记录动作与参数 不含凭据与连接信息)
_res_log() { # 动作 详情
    local _f _n
    _f=$(_res_log_file)
    mkdir -p -- "$(dirname "$_f")" 2>/dev/null || return 0
    printf '%s %s %s\n' "$(date '+%Y-%m-%dT%H:%M:%S' 2>/dev/null)" "$1" "$2" >> "$_f" 2>/dev/null || return 0
    chmod 600 "$_f" 2>/dev/null
    # 只保留最近 200 行 避免无限增长
    _n=$(wc -l < "$_f" 2>/dev/null | tr -d ' ')
    if [ "${_n:-0}" -gt 400 ] 2>/dev/null; then
        tail -n 200 "$_f" > "$_f.tmp" 2>/dev/null && mv -f -- "$_f.tmp" "$_f"
    fi
    return 0
}

_res_tcp_now() { printf 'tcp_rmem=[%s] tcp_wmem=[%s]' "$(_lm_tcp_read rmem)" "$(_lm_tcp_read wmem)"; }

# protection 状态: on off unset
resource_protection() {
    if lm_enabled; then printf 'on'; return 0; fi
    case $(kv_get "$(_res_conf)" protection 2>/dev/null) in off) printf 'off' ;; *) printf 'unset' ;; esac
}

# 改保护状态时保持监控选择: 用户关闭过监控就保持关闭 其他情况视为启用
resource_keep_mode() { if [ "$(resource_mode)" = off ]; then printf off; else printf auto; fi; }

_res_write_conf() { # mode protection decided_by
    _lm_write_kv "$(_res_conf)" 600 <<EOS
schema=$RES_SCHEMA
mode=$1
protection=$2
decided_by=$3
updated_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)
EOS
}

_res_need_core() {
    resource_scan_cores
    if [ -z "$RES_PRESENT" ]; then
        if [ -n "$RES_UNSUPPORTED" ]; then
            apm_err "当前只有暂不支持资源管理的 Core ($RES_UNSUPPORTED) 本版本不套用其他 Core 的策略"
        else
            apm_err "没有检测到受支持的 Core (需要由 Manager 管理的 sing-box)"
        fi
        return 1
    fi
    return 0
}

# 启用监控 (不修改任何系统参数) 需要保护的档位只给出推荐与确认方法
resource_enable() {
    local _tier _prot
    _snell_need_root || return 4
    env_probe_memory
    _res_need_core || return 1
    _tier=$(resource_tier "$ENV_MEM_LIMIT")
    _prot=$(resource_protection)
    _res_write_conf auto "$_prot" "${RES_DECIDED_BY:-user}" || { apm_err "无法写入 $(_res_conf)"; return 1; }
    _res_log enable-monitor "tier=$_tier decided_by=${RES_DECIDED_BY:-user}"
    printf '资源监控已启用 (档位 %s) 只读取系统统计 不修改任何系统参数 不常驻后台\n' "$_tier"
    if resource_tier_protects "$_tier" && [ "$_prot" = unset ]; then
        printf '该档位建议开启低内存保护 (修改系统参数 需要你确认) 查看变更内容: proxy-manager resource protect plan 确认开启: proxy-manager resource protect enable\n'
    fi
    return 0
}

# 预览保护将做的具体变更 不修改任何设置
resource_protect_plan() {
    local _tier
    env_probe_memory
    _tier=$(resource_tier "${ENV_MEM_LIMIT:-0}")
    resource_tier_protects "$_tier" || {
        printf '当前档位 (%s) 默认只监控 不修改 TCP 缓冲与 sshd 的 OOM 优先级 没有需要预览的变更\n' "$_tier"
        return 0
    }
    lowmem_enable --plan --light
}

# 开启系统级保护: 必须先展示变更 再确认 (--yes 表示管理员已看过 plan 并同意) 没有 --yes 时只展示并拒绝
resource_protect_enable() {
    local _yes _tier _before _rc
    _yes=no
    while [ $# -gt 0 ]; do
        case $1 in
            --yes) _yes=yes ;;
            *) apm_err "未知参数: $1"; return 2 ;;
        esac
        shift
    done
    _snell_need_root || return 4
    env_probe_memory
    _res_need_core || return 1
    _tier=$(resource_tier "$ENV_MEM_LIMIT")
    if ! resource_tier_protects "$_tier"; then
        apm_err "当前档位 ($_tier) 默认只监控 不修改系统参数 如确需调整请直接使用 proxy-manager lowmem enable"
        return 1
    fi
    resource_protect_plan || return 1
    # 命令行不在这里读取输入: 先用 protect plan 看变更 再显式加 --yes 表示同意 (TUI 的确认走统一的 tui_confirm)
    if [ "$_yes" != yes ]; then
        apm_err "需要管理员确认: 上面是将要修改的内容 确认后加 --yes 再执行 (没有修改任何设置)"
        return 1
    fi
    _before=$(_res_tcp_now)
    _res_log protect-enable-begin "confirmed=yes before: $_before"
    lowmem_enable --light
    _rc=$?
    _res_log protect-enable-end "rc=$_rc after: $(_res_tcp_now) orig=$(_lm_orig) conf=$(_lm_conf)"
    [ "$_rc" -eq 0 ] || return "$_rc"
    _res_write_conf "$(resource_keep_mode)" on user || apm_warn "保护已应用 但无法写入 $(_res_conf)"
    return 0
}

# 关闭系统级保护: 恢复 APM 自己修改过的参数 (lowmem 只恢复仍等于 APM 设置值的项目 管理员后来改过的不覆盖) 并记住选择
resource_protect_disable() {
    local _before _rc
    _snell_need_root || return 4
    if lm_enabled; then
        _before=$(_res_tcp_now)
        _res_log protect-disable-begin "before: $_before"
        printf '恢复低内存保护修改过的设置\n'
        lowmem_disable
        _rc=$?
        _res_log protect-disable-end "rc=$_rc after: $(_res_tcp_now)"
        [ "$_rc" -eq 0 ] || { apm_err "恢复没有完全成功 保护的关闭选择未记录 请先处理上面的问题"; return 1; }
    fi
    _res_write_conf "$(resource_keep_mode)" off user || { apm_err "无法写入 $(_res_conf)"; return 1; }
    _res_log protect-disable "user"
    printf '系统级保护已关闭 不再推荐 Core 配置与运行状态没有改动\n'
}

# 关闭资源管理: 先关闭系统保护 (恢复自己改过的) 再关闭监控 并持久记录
# 不触碰任何 Core 的配置 不重启 Core 不改拥塞控制与路由
resource_disable() {
    _snell_need_root || return 4
    if lm_enabled; then
        printf '恢复低内存保护修改过的设置\n'
        _res_log disable-begin "before: $(_res_tcp_now)"
        lowmem_disable || { apm_err "恢复没有完全成功 资源管理的关闭选择未记录 请先处理上面的问题"; return 1; }
        _res_log disable-end "after: $(_res_tcp_now)"
    fi
    _res_write_conf off off user || { apm_err "无法写入 $(_res_conf)"; return 1; }
    _res_log disable "user"
    printf '资源管理已关闭 不再施加任何资源限制 Core 配置与运行状态没有改动 选择已记录 不会被自动重新开启\n'
}

# 首次检测: 没有任何用户选择记录且有受支持的 Core 时只自动开启监控 (不改系统参数 不需要确认)
# 用户关闭过 (mode=off) 永远不重新开启 没有 root 时不写记录 环境变量 APM_RESOURCE_AUTO=0 可跳过 (测试与特殊环境)
resource_auto_detect() {
    [ "${APM_RESOURCE_AUTO:-1}" != 0 ] || return 0
    [ "$(resource_mode)" = unset ] || return 0
    resource_scan_cores
    [ -n "$RES_PRESENT" ] || return 0
    env_is_root || return 0
    printf '资源管理: 检测到受支持的 Core (%s) 已自动开启监控 (可在 资源管理 菜单中随时关闭)\n' "$RES_PRESENT"
    RES_DECIDED_BY=auto resource_enable
}

resource_cli() {
    local _sub
    _sub=${1:-status}
    [ $# -eq 0 ] || shift
    case $_sub in
        status) resource_auto_detect >/dev/null 2>&1; resource_status ;;
        enable) resource_enable ;;
        disable) resource_disable ;;
        protect)
            case ${1:-plan} in
                plan) resource_protect_plan ;;
                enable) shift; resource_protect_enable "$@" ;;
                disable) resource_protect_disable ;;
                *) apm_err "用法: resource protect [plan | enable [--yes] | disable]"; return 2 ;;
            esac
            ;;
        log) [ -f "$(_res_log_file)" ] && cat "$(_res_log_file)" || printf '没有记录\n' ;;
        *) apm_err "用法: resource [status | enable | disable | protect ... | log]"; return 2 ;;
    esac
}
