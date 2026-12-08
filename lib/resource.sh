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
# 模式 (D189 D191) 动态 (后台观察守护 lowmem 常驻观察模式) 静态 (固定比例 sing-box 的 GOMEMLIMIT 加开机一次的保护) 关闭 用户选择持久化在 resource.conf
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

# ---- 持久化的配置 (resource.conf) ----
# schema=3 (2 的超集 旧版读取忽略未知键) mode=dynamic|fixed|off|unset  control_engine=observe|active 动态模式的主动准入控制是否由用户确认启用 (缺少一律 observe)  control_confirmed=用户确认主动控制的日期  gc=auto|off 是否使用回环调试监听做 GC 辅助 (默认 off)  dbg_port=调试监听端口  decided_by=auto|user|none  protection=on|off|unset  init_done=yes 首次选择已完成 (之后 APM 更新不再询问)  init_prompted=yes 已经提示过一次
# first_detect=done 首次检测只执行一次  switching=旧>新 模式切换进行中  gomemlimit=写入的值  confd_created=yes 配置文件是 APM 创建的
# 阈值按有效内存上限的字节数比较 (不使用商家标称规格 也不做浮点换算): 60 MiB 到 128 MiB (不含) 自动开启动态 128 MiB 及以上不自动 小于 60 MiB 暂不支持
# 标称 64 MB 的服务器常报告 60 到 62 MiB 标称 128 MB 的常报告约 122 MiB 所以下界取 60 上界取 128
RES_AUTO_MIN_MIB=60
RES_AUTO_MAX_MIB=128

# 读取某个键 (没有为空)
_res_get() { [ -f "$(_res_conf)" ] && kv_get "$(_res_conf)" "$1"; }

# 合并写入: 参数 键=值 ... 只更新给出的键 其余保留 原子替换 值里不能有换行
_res_set() {
    local _c _f _kv _keys
    _f=$(_res_conf)
    mkdir -p -- "$(dirname "$_f")" || return 1
    _c=$(txn_new_candidate "$_f") || return 1
    _keys=
    for _kv in "$@"; do _keys="$_keys ${_kv%%=*}"; done
    {
        if [ -f "$_f" ]; then
            awk -v keys="$_keys updated_at schema" 'BEGIN { n = split(keys, a, " "); for (i = 1; i <= n; i++) k[a[i]] = 1 }
                { split($0, p, "="); if (!(p[1] in k)) print }' "$_f"
        fi
        printf 'schema=3\n'
        for _kv in "$@"; do printf '%s\n' "$_kv"; done
        printf 'updated_at=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    } > "$_c" || { rm -f -- "$_c"; return 1; }
    chmod 600 "$_c" || { rm -f -- "$_c"; return 1; }
    kv_check_syntax "$_c" >/dev/null 2>&1 || { rm -f -- "$_c"; return 1; }
    mv -f -- "$_c" "$_f"
}

# 当前模式: dynamic | fixed | off | unset (没有记录或还没选择) | denied
resource_mode() {
    local _c _v
    _c=$(_res_conf)
    if [ -e "$_c" ] && [ ! -r "$_c" ]; then printf 'denied'; return 0; fi
    [ -f "$_c" ] || { printf 'unset'; return 0; }
    _v=$(kv_get "$_c" mode)
    case $_v in dynamic|fixed|off) printf '%s' "$_v" ;; *) printf 'unset' ;; esac
}

# 主动控制引擎: observe (只观察 不限制连接) 或 active (控制器调整 RLIMIT_NOFILE soft 做连接准入)
# 任何自动流程 (首次安装自动选择 升级迁移 重启 控制器恢复) 都只会得到 observe 只有用户的明确确认才写入 active
resource_control_engine() {
    case $(_res_get control_engine) in active) printf 'active' ;; *) printf 'observe' ;; esac
}

resource_gc_mode() {
    case $(_res_get gc) in auto) printf 'auto' ;; *) printf 'off' ;; esac
}

# 配置生成使用的回环调试监听地址 只有用户启用了 GC 辅助才有输出
resource_debug_listen() {
    local _p
    [ "$(resource_mode)" = dynamic ] || return 1
    [ "$(resource_gc_mode)" = auto ] || return 1
    _p=$(_res_get dbg_port)
    case $_p in ''|*[!0-9]*) return 1 ;; esac
    printf '127.0.0.1:%s' "$_p"
}

resource_mode_label() {
    case $1 in
        dynamic) printf '动态资源管理' ;;
        fixed) printf '静态资源管理 (固定比例)' ;;
        off) printf '已关闭' ;;
        denied) printf '需要 root 才能判断' ;;
        *) printf '尚未选择' ;;
    esac
}

# 首次安装策略 (按有效内存上限的字节数) 输出 dynamic | none | unsupported | unknown
resource_first_policy() { # LIMIT_BYTES
    case ${1:-} in ''|*[!0-9]*) printf 'unknown'; return 0 ;; esac
    [ "$1" -gt 0 ] || { printf 'unknown'; return 0; }
    if [ "$1" -lt $((RES_AUTO_MIN_MIB * 1048576)) ]; then printf 'unsupported'
    elif [ "$1" -lt $((RES_AUTO_MAX_MIB * 1048576)) ]; then printf 'dynamic'
    else printf 'none'; fi
}

# 待初始化: 已有记录 首次选择还没有完成 有受支持的 Core 且内存不低于支持档位 (一次性初始化 完成后永远不再询问 APM 更新不会重新询问)
resource_pending_choice() {
    [ -f "$(_res_conf)" ] || return 1
    [ "$(_res_get init_done)" != yes ] || return 1
    resource_scan_cores
    [ -n "$RES_PRESENT" ] || return 1
    env_probe_memory
    [ "$(resource_first_policy "${ENV_MEM_LIMIT:-0}")" != unsupported ]
}

# 还没有提示过 (一次性初始化只主动提示一次 之后只在页面里显示待选择 不反复弹窗)
resource_should_prompt() { resource_pending_choice && [ "$(_res_get init_prompted)" != yes ]; }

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

# ---- 适配层的静态模式接口 (按函数名发现 公共层不引用任何 Core) ----
#   resource_adapter_<key>_fixed_mib TIER LIMIT_BYTES   该档位的静态参数 (MiB) 没有已验证比例时输出为空
#   resource_adapter_<key>_fixed_plan MIB               输出将要修改的内容
#   resource_adapter_<key>_fixed_apply MIB              应用 失败返回非零并说明
#   resource_adapter_<key>_fixed_remove                 只移除 APM 自己写入且未被改动的内容
#   resource_adapter_<key>_fixed_state                  输出当前状态行 (没有则不输出)

_res_each_adapter() { # 函数后缀 参数...
    local _k _suf
    _suf=$1
    shift
    for _k in $RES_ADAPTERS; do
        command -v "resource_adapter_${_k}_${_suf}" >/dev/null 2>&1 || continue
        "resource_adapter_${_k}_${_suf}" "$@" || return 1
    done
    return 0
}

# 第一个提供该函数的适配层的返回值与输出 (没有适配层提供时返回 1)
_res_first_adapter() { # 函数后缀 参数...
    local _k _suf
    _suf=$1
    shift
    for _k in $RES_ADAPTERS; do
        command -v "resource_adapter_${_k}_${_suf}" >/dev/null 2>&1 || continue
        "resource_adapter_${_k}_${_suf}" "$@"
        return $?
    done
    return 1
}

# ---- 状态 ----

_res_log_file() { printf '%s/resource.log' "$(state_var)"; }

# 执行日志 (追加 限制大小 只记录动作与参数 不含凭据与连接信息)
_res_log() { # 动作 详情
    local _f _n
    _f=$(_res_log_file)
    mkdir -p -- "$(dirname "$_f")" 2>/dev/null || return 0
    printf '%s %s %s\n' "$(date '+%Y-%m-%dT%H:%M:%S' 2>/dev/null)" "$1" "$2" >> "$_f" 2>/dev/null || return 0
    chmod 600 "$_f" 2>/dev/null
    _n=$(wc -l < "$_f" 2>/dev/null | tr -d ' ')
    if [ "${_n:-0}" -gt 400 ] 2>/dev/null; then
        tail -n 200 "$_f" > "$_f.tmp" 2>/dev/null && mv -f -- "$_f.tmp" "$_f"
    fi
    return 0
}

_res_tcp_now() { printf 'tcp_rmem=[%s] tcp_wmem=[%s]' "$(_lm_tcp_read rmem)" "$(_lm_tcp_read wmem)"; }

# 最近的资源事件: 观察守护记录的 启动与 OOM 事件 (只取最后几条) 没有记录就明确说明
_res_recent_events() {
    local _f
    _f=$(env_path /var/log/apm-lowmem.log)
    if [ -r "$_f" ]; then
        tail -n 300 "$_f" 2>/dev/null | grep -E 'START|新增_oom_kill' | tail -n 5 | cut -c1-170
    fi
}

# 保护状态: on (lowmem 已启用且带有 tcp 或 ssh 修改) off (用户关闭) unset
resource_protection() {
    if lm_enabled && { [ "$(_lm_cget tcp)" = on ] || [ "$(_lm_cget ssh)" = on ]; }; then printf 'on'; return 0; fi
    case $(_res_get protection) in off) printf 'off' ;; *) printf 'unset' ;; esac
}

resource_status() {
    local _mode _tier _k _lv _lvl _why _n _by _ev _pol
    env_probe_memory
    resource_scan_cores
    _mode=$(resource_mode)
    _tier=$(resource_tier "${ENV_MEM_LIMIT:-0}")
    _by=$(_res_get decided_by)
    printf '资源管理\n'
    printf '  当前模式：%s' "$(resource_mode_label "$_mode")"
    case $_by in auto) [ "$_mode" != dynamic ] || [ "$_mode" = unset ] || printf ' (首次安装时按内存自动开启)' ;; esac
    printf '\n'
    if [ -n "$(_res_get switching)" ]; then
        printf '  ! 上次模式切换被中断 (%s) 请执行 proxy-manager resource recover 或在资源管理页选择恢复\n' "$(_res_get switching)"
    fi
    if resource_pending_choice; then
        printf '  ! 尚未完成首次选择 (一次性) 请在资源管理页选择 动态 静态 或关闭 选择之后 APM 更新不会再询问\n'
    fi
    if [ "${ENV_MEM_LIMIT:-0}" -gt 0 ] 2>/dev/null; then
        printf '  内存上限：%s MiB (%s)\n' "$((ENV_MEM_LIMIT / 1048576))" "$ENV_MEM_LIMIT_SRC"
    else
        printf '  内存上限：未知\n'
    fi
    printf '  档位：%s\n' "$(case $_tier in unknown) printf '未知' ;; 1024) printf '1 GiB 及以上 (实际检测到 %s MiB)' "$((ENV_MEM_LIMIT / 1048576))" ;; *) printf '%s MiB 档 (实际检测到 %s MiB 按商家标称档位归类)' "$_tier" "$((ENV_MEM_LIMIT / 1048576))" ;; esac)"
    printf '  档位策略：%s\n' "$(resource_tier_policy "$_tier")"
    _pol=$(resource_first_policy "${ENV_MEM_LIMIT:-0}")
    [ "$_pol" != unsupported ] || printf '  ! 有效内存低于 %s MiB 低于当前支持档位 不自动启用 不作未经验证的保护承诺 仍可在资源管理页手动开启 (需要确认风险)\n' "$RES_AUTO_MIN_MIB"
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
    case $_mode in
        dynamic)
            if _lm_daemon_running; then printf '  后台守护：运行中 (独立于 TUI 退出 TUI 后继续运行)\n'
            else printf '  ! 后台守护：没有运行 (动态模式应当运行) 可在资源管理页重新选择动态模式\n'; fi ;;
        fixed) printf '  后台守护：无 (静态模式不需要常驻进程)\n'
            _res_each_adapter fixed_state | sed 's/^/  /' ;;
        *) printf '  后台守护：无\n' ;;
    esac
    [ "$_mode" != dynamic ] || printf '  主动控制：%s\n' "$(_res_control_text)"
    case $(resource_protection) in
        on) printf '  保护状态：已开启 (TCP 缓冲与 sshd 分数 独立于 TUI 生效 修改过的参数可随时恢复)\n' ;;
        off) printf '  保护状态：用户已关闭 不再推荐\n' ;;
        *)
            if { [ "$_mode" = dynamic ] || [ "$_mode" = fixed ]; } && resource_tier_protects "$_tier"; then
                printf '  保护状态：未开启 (该档位建议开启 修改系统参数 需要管理员确认 proxy-manager resource protect plan 查看变更)\n'
            else
                printf '  保护状态：无\n'
            fi ;;
    esac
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
    _ev=$(_res_recent_events)
    if [ -n "$_ev" ]; then
        printf '  最近资源事件：\n%s\n' "$(printf '%s\n' "$_ev" | sed 's/^/    /')"
    else
        printf '  最近资源事件：没有记录\n'
    fi
    printf '  尚未实现的监控：CPU 使用率 文件描述符 TCP 重传率 连接数趋势 守护的连续确认与冷却判断 (后续版本)\n'
    _res_record
}

# ---- 模式的安装与拆除 ----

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

# 静态模式的计划文本 (没有已验证比例的档位说明不写)
# 传给适配层的档位: 低于自动支持档位的没有任何验证数据 用 below 表示 适配层据此不给出参数 (不自行推算)
_res_fixed_tier() {
    if [ "$(resource_first_policy "${ENV_MEM_LIMIT:-0}")" = unsupported ]; then printf 'below'; else resource_tier "$ENV_MEM_LIMIT"; fi
}

_res_fixed_plan() {
    local _k _m
    for _k in $RES_PRESENT; do
        command -v "resource_adapter_${_k}_fixed_mib" >/dev/null 2>&1 || continue
        _m=$("resource_adapter_${_k}_fixed_mib" "$(_res_fixed_tier)" "$ENV_MEM_LIMIT")
        if [ -n "$_m" ]; then
            "resource_adapter_${_k}_fixed_plan" "$_m"
        else
            printf '  %s 该档位 (%s MiB) 没有已验证的固定比例 不写入任何内存封顶\n' "$_k" "$((ENV_MEM_LIMIT / 1048576))"
        fi
    done
}

# 拆除某个模式专属的改动 失败返回非零 (旧模式保持原样)
_res_teardown() { # dynamic|fixed
    case $1 in
        dynamic)
            _res_each_adapter dynamic_disable || return 1
            if lm_enabled; then
                printf '停止观察守护并恢复它修改过的设置\n'
                lowmem_disable || return 1
            fi ;;
        fixed)
            _res_each_adapter fixed_remove || return 1
            if lm_enabled; then
                printf '恢复一次性保护修改过的设置\n'
                lowmem_disable || return 1
            fi ;;
    esac
    return 0
}

_res_setup() { # dynamic|fixed
    local _k _m
    case $1 in
        dynamic)
            lowmem_enable --observe
            if ! lm_enabled; then
                apm_err "没有能启动观察守护 (需要 cgroup v2 的 memory.events) 动态资源管理没有开启"
                return 1
            fi
            # 主动控制只在用户确认过的 active 引擎下安装 任何其他情况都保证没有控制器
            if [ "${2:-observe}" = active ]; then
                _res_each_adapter dynamic_enable "$(resource_gc_mode)" "$(_res_get dbg_port)" || return 1
            else
                _res_each_adapter dynamic_disable || return 1
            fi ;;
        fixed)
            for _k in $RES_PRESENT; do
                command -v "resource_adapter_${_k}_fixed_mib" >/dev/null 2>&1 || continue
                _m=$("resource_adapter_${_k}_fixed_mib" "$(_res_fixed_tier)" "$ENV_MEM_LIMIT")
                [ -n "$_m" ] || { printf '该档位没有已验证的固定比例 不写入任何内存封顶\n'; continue; }
                "resource_adapter_${_k}_fixed_apply" "$_m" || return 1
            done ;;
    esac
    return 0
}

_res_low_warning() {
    printf '风险警告: 有效内存 %s MiB 低于 %s MiB 没有该内存档位的验证数据 资源管理不作任何保护承诺\n' "$((ENV_MEM_LIMIT / 1048576))" "$RES_AUTO_MIN_MIB"
    printf '  动态模式会常驻一个约 1 MB 的观察守护 在这么小的内存里它本身占相当比例 它只观察与记录 不能防止 OOM\n'
    printf '  静态模式在该内存下不写任何内存封顶 (没有经过验证的固定比例 不自行推算)\n'
}

# 应用模式: 先安全停止并恢复旧模式 再应用新模式 任何时刻只有一个模式的专属项目
# 参数 dynamic|fixed|off [--yes]  静态模式写入配置文件 必须先看计划再用 --yes 确认 (TUI 在显示计划后自己确认)
resource_apply_mode() {
    local _new _yes _cur _by _had_gc
    _new=$1
    shift
    _yes=no
    while [ $# -gt 0 ]; do
        case $1 in --yes) _yes=yes ;; *) apm_err "未知参数: $1"; return 2 ;; esac
        shift
    done
    case $_new in dynamic|fixed|off) ;; *) apm_err "模式必须是 dynamic fixed 或 off"; return 2 ;; esac
    _snell_need_root || return 4
    env_probe_memory
    _cur=$(resource_mode)
    [ "$_cur" != denied ] || { apm_err "读不到资源管理的设置文件"; return 1; }
    _by=${RES_DECIDED_BY:-user}
    if [ "$_new" != off ]; then
        _res_need_core || return 1
        # 低于自动支持档位: 允许用户手动开启 但必须看到风险警告并明确确认 自动检测结果不是硬性限制
        if [ "$(resource_first_policy "$ENV_MEM_LIMIT")" = unsupported ] && [ "$_new" != "$_cur" ]; then
            _res_low_warning
            if [ "$_yes" != yes ]; then
                apm_err "需要确认风险: 确认后加 --yes 再执行 (没有修改任何设置)"
                return 1
            fi
        fi
        if [ "$_new" = fixed ] && [ "$_cur" != fixed ] && [ "$_yes" != yes ]; then
            printf '静态资源管理 (固定比例) 将要修改的内容：\n'
            _res_fixed_plan
            apm_err "这会修改 Core 服务的环境配置 确认后加 --yes 再执行 (没有修改任何设置)"
            return 1
        fi
    fi
    if [ "$_new" = "$_cur" ]; then
        # 选择当前模式 只确认选择 (APM 更新后的三选一) 不做任何切换
        if [ "$_new" = dynamic ] && ! lm_enabled; then
            _res_setup dynamic "$(resource_control_engine)" || return 1
        fi
        _res_set "mode=$_new" "decided_by=$_by" init_done=yes first_detect=done switching= || return 1
        _res_log keep-mode "mode=$_new"
        printf '资源管理保持：%s\n' "$(resource_mode_label "$_new")"
        return 0
    fi
    _res_set "switching=$_cur>$_new" || return 1
    _res_log switch-begin "from=$_cur to=$_new before: $(_res_tcp_now)"
    if [ "$_cur" = dynamic ] || [ "$_cur" = fixed ]; then
        if ! _res_teardown "$_cur"; then
            _res_set switching= || :
            _res_log switch-abort "teardown $_cur failed"
            apm_err "无法安全停止并恢复旧模式 ($(resource_mode_label "$_cur")) 保持旧模式 没有应用新模式 旧模式可能已部分拆除 请用 proxy-manager resource status 核对"
            return 1
        fi
    fi
    if [ "$_new" != off ]; then
        if ! _res_setup "$_new" observe; then
            _had_gc=$(resource_gc_mode)
            _res_set mode=unset decided_by=none init_done= first_detect=done protection=unset switching= control_engine= control_confirmed= gc=off dbg_port= || :
            [ "$_had_gc" != auto ] || _res_drop_debug_listen
            _res_log switch-failed "to=$_new"
            if [ "$_cur" = dynamic ] || [ "$_cur" = fixed ]; then
                apm_err "新模式应用失败 旧模式已安全停止并恢复 当前没有运行任何资源管理模式 请重新选择"
            else
                apm_err "新模式没有应用成功 当前没有运行任何资源管理模式 请重新选择"
            fi
            return 1
        fi
    fi
    # 任何新选择或切换后的 dynamic 都是 observe 主动控制必须由用户随后明确确认 其他模式没有控制引擎
    # GC 辅助与它的回环调试监听也只属于这一次动态选择 离开后清除记录并从 Core 配置里移除
    _had_gc=$(resource_gc_mode)
    _res_set "mode=$_new" "decided_by=$_by" init_done=yes first_detect=done protection=unset switching= control_engine="$(if [ "$_new" = dynamic ]; then printf observe; fi)" control_confirmed= gc=off dbg_port= || return 1
    [ "$_had_gc" != auto ] || _res_drop_debug_listen
    _res_log switch-end "from=$_cur to=$_new after: $(_res_tcp_now)"
    case $_new in
        off) printf '资源管理已关闭 不再运行后台守护 不再施加任何资源限制 APM 修改过的设置已恢复 Core 配置与运行状态没有改动 选择已记录 重启 重装 Core 都不会自动重新开启\n' ;;
        dynamic) printf '已选择：动态资源管理 当前是观察模式 (后台观察守护 只观察与记录 不改系统参数 不限制连接 不杀连接 不重启 Core) 主动连接准入控制需要你另行明确确认 proxy-manager resource control active\n' ;;
        fixed) printf '已选择：静态资源管理 (固定比例 实验性参数 不是最佳值或安全上限) 内存封顶在 sing-box 下次启动时生效 不会自动重启 sing-box\n' ;;
    esac
    return 0
}

# 被打断的切换: 按实际状态拆除两种模式的专属项目 回到未选择
resource_recover() {
    local _had_gc
    _snell_need_root || return 4
    printf '清理资源管理的所有专属改动 (只恢复仍等于 APM 写入的内容)\n'
    _res_each_adapter fixed_remove || { apm_err "静态模式的改动没有完全清理"; return 1; }
    _res_each_adapter dynamic_disable || { apm_err "主动控制没有完全清理 请执行 proxy-manager resource release 后重试"; return 1; }
    if lm_enabled; then lowmem_disable || { apm_err "观察守护与保护没有完全恢复"; return 1; }; fi
    _had_gc=$(resource_gc_mode)
    _res_set mode=unset decided_by=none protection=unset switching= control_engine= control_confirmed= gc=off dbg_port= || return 1
    [ "$_had_gc" != auto ] || _res_drop_debug_listen
    _res_log recover "to unset"
    printf '已恢复 当前没有运行任何资源管理模式 请重新选择\n'
}

# ---- 系统级保护 (与模式分离 需要管理员确认) ----

resource_protect_plan() {
    local _tier _mode
    env_probe_memory
    _mode=$(resource_mode)
    _tier=$(resource_tier "${ENV_MEM_LIMIT:-0}")
    case $_mode in dynamic|fixed) ;; *) apm_err "请先选择动态或静态资源管理模式"; return 1 ;; esac
    if ! resource_tier_protects "$_tier"; then
        printf '提示: 该档位 (%s) 默认只监控 没有针对它的验证数据 以下是 lowmem 按实际检测给出的变更 (没有偏大的 TCP 缓冲就不会有变更) 需要管理员确认才会执行\n' "$_tier"
    fi
    if [ "$_mode" = dynamic ]; then lowmem_enable --plan; else lowmem_enable --plan --light; fi
}

resource_protect_enable() {
    local _yes _tier _before _rc _mode
    _yes=no
    while [ $# -gt 0 ]; do
        case $1 in --yes) _yes=yes ;; *) apm_err "未知参数: $1"; return 2 ;; esac
        shift
    done
    _snell_need_root || return 4
    env_probe_memory
    _res_need_core || return 1
    _mode=$(resource_mode)
    case $_mode in dynamic|fixed) ;; *) apm_err "请先选择动态或静态资源管理模式"; return 1 ;; esac
    _tier=$(resource_tier "$ENV_MEM_LIMIT")
    resource_protect_plan || return 1
    if [ "$_yes" != yes ]; then
        apm_err "需要管理员确认: 上面是将要修改的内容 确认后加 --yes 再执行 (没有修改任何设置)"
        return 1
    fi
    _before=$(_res_tcp_now)
    _res_log protect-enable-begin "mode=$_mode confirmed=yes before: $_before"
    if [ "$_mode" = dynamic ]; then lowmem_enable; else lowmem_enable --light; fi
    _rc=$?
    _res_log protect-enable-end "rc=$_rc after: $(_res_tcp_now) orig=$(_lm_orig) conf=$(_lm_conf)"
    [ "$_rc" -eq 0 ] || return "$_rc"
    _res_set protection=on || apm_warn "保护已应用 但无法写入 $(_res_conf)"
    return 0
}

resource_protect_disable() {
    local _before _rc _mode
    _snell_need_root || return 4
    _mode=$(resource_mode)
    if lm_enabled; then
        _before=$(_res_tcp_now)
        _res_log protect-disable-begin "before: $_before"
        printf '恢复保护修改过的设置\n'
        lowmem_disable
        _rc=$?
        _res_log protect-disable-end "rc=$_rc after: $(_res_tcp_now)"
        [ "$_rc" -eq 0 ] || { apm_err "恢复没有完全成功 保护的关闭选择未记录 请先处理上面的问题"; return 1; }
        # 动态模式的观察守护要继续运行 只是不再修改系统参数
        if [ "$_mode" = dynamic ]; then lowmem_enable --observe >/dev/null || apm_warn "观察守护没有恢复运行"; fi
    fi
    _res_set protection=off || { apm_err "无法写入 $(_res_conf)"; return 1; }
    _res_log protect-disable "user"
    printf '系统级保护已关闭 不再推荐 Core 配置与运行状态没有改动\n'
}

# ---- 首次检测 与 APM 更新后的三选一 ----

# 首次安装 (Core 安装成功后) 只执行一次: 小于 64 MiB 不启用 64 到 128 MiB 自动动态 128 MiB 及以上不自动开启
# 之后的被动检测 (TUI 与状态页) 对已有受支持 Core 但没有记录的 (旧版 APM 升级上来) 只记录 进入待选择 不替用户选择
# 没有 root 不写任何记录 APM_RESOURCE_AUTO=0 可跳过 (测试与特殊环境)
resource_auto_detect() { # install | passive
    local _kind _pol
    [ "${APM_RESOURCE_AUTO:-1}" != 0 ] || return 0
    _kind=${1:-passive}
    [ ! -f "$(_res_conf)" ] || return 0
    resource_scan_cores
    [ -n "$RES_PRESENT" ] || return 0
    env_is_root || return 0
    env_probe_memory
    if [ "$_kind" != install ]; then
        _res_set mode=unset decided_by=none first_detect=done init_done= || return 0
        printf '资源管理: 检测到受支持的 Core (%s) 需要选择资源管理模式 (动态 静态 关闭) 请在 APM TUI 的 资源管理 页选择\n' "$RES_PRESENT"
        return 0
    fi
    _pol=$(resource_first_policy "$ENV_MEM_LIMIT")
    case $_pol in
        unsupported)
            _res_set mode=unset decided_by=none first_detect=done init_done= || return 0
            printf '资源管理: 有效内存 %s MiB 低于当前支持档位 (%s MiB) 不自动启用 不作未经验证的保护承诺 仍可在 APM TUI 的 资源管理 页手动开启 (需要确认风险)\n' "$((ENV_MEM_LIMIT / 1048576))" "$RES_AUTO_MIN_MIB" ;;
        dynamic)
            printf '资源管理: 有效内存 %s MiB 属于极低内存档 已自动开启动态资源管理 (后台观察守护 只观察与记录 不修改系统参数) 可在 APM TUI 的 资源管理 页切换为静态或关闭\n' "$((ENV_MEM_LIMIT / 1048576))"
            if ! RES_DECIDED_BY=auto resource_apply_mode dynamic; then
                _res_set mode=unset decided_by=none first_detect=done init_done= || :
                printf '资源管理: 自动开启没有成功 状态为尚未选择 可在 APM TUI 的 资源管理 页选择\n'
            fi ;;
        *)
            _res_set mode=unset decided_by=none first_detect=done init_done= || return 0
            printf '资源管理: 尚未选择 (有效内存 128 MiB 及以上不自动开启任何模式) 可在 APM TUI 的 资源管理 页选择 动态 静态 或关闭\n' ;;
    esac
    _res_log first-detect "kind=install policy=$_pol limit=${ENV_MEM_LIMIT:-0}"
    return 0
}

# 命令行三选一 (APM 更新后) 选项不含 稍后 EOF 与无效输入不是选择 保持原模式并继续待选择
resource_choose() {
    local _a _m _cur
    _snell_need_root || return 4
    _cur=$(resource_mode)
    _res_set init_prompted=yes >/dev/null 2>&1 || :
    printf '资源管理需要做一次初始选择 (选择之后 APM 更新不会再询问 随时可以在 资源管理 页修改)\n当前：%s\n\n' "$(resource_mode_label "$_cur")"
    printf '  1 动态资源管理：后台观察守护 不依赖 TUI 只观察与记录 不杀连接 不重启 Core 没有证据证明能防止 OOM\n'
    printf '  2 静态资源管理：固定比例 sing-box 下次启动时按比例封顶 Go 堆 (实验性 64 MiB 62.5 percent 128 MiB 70 percent 其余档位不设)\n'
    printf '  3 关闭：不运行资源管理 恢复 APM 修改过的设置 记住选择\n\n'
    while :; do
        printf '请输入 1 2 或 3：'
        _a=
        IFS= read -r _a || { printf '\n没有做出选择 保持当前模式 仍待选择\n'; return 1; }
        case $_a in 1) _m=dynamic ;; 2) _m=fixed ;; 3) _m=off ;; *) printf '无效输入\n'; continue ;; esac
        break
    done
    if [ "$_m" = fixed ] && [ "$_cur" != fixed ]; then
        env_probe_memory
        resource_scan_cores
        printf '\n静态模式将要修改的内容：\n'
        _res_fixed_plan
        printf '输入 1 确认修改 其他任何输入取消：'
        _a=
        IFS= read -r _a || _a=
        [ "$_a" = 1 ] || { printf '已取消 没有修改任何设置 仍待选择\n'; return 1; }
    fi
    if [ "$_m" != off ] && [ "$_m" != "$_cur" ]; then
        env_probe_memory
        if [ "$(resource_first_policy "$ENV_MEM_LIMIT")" = unsupported ]; then
            printf '\n'
            _res_low_warning
            printf '输入 1 确认承担风险并继续 其他任何输入取消：'
            _a=
            IFS= read -r _a || _a=
            [ "$_a" = 1 ] || { printf '已取消 没有修改任何设置 仍待选择\n'; return 1; }
        fi
    fi
    resource_apply_mode "$_m" --yes
}

# ---- 主动控制 (V110-001) 与稳定的状态契约 ----

# 当前 /proc/uptime 厘秒 (控制器心跳用同一时钟)
_res_uptime_cs() {
    local _a
    read -r _a _ < "$(env_path /proc/uptime)" 2>/dev/null || return 1
    printf '%s' "${_a%.*}${_a#*.}"
}

# 稳定契约 key=value 每行一个 键只增不改 未知键调用方忽略 (TUI 与后续需求只读这里 不解析日志)
# control 取值 off observe effective degraded:<原因> stale   state 取值 none init limited pressure recovering settling unknown
resource_status_kv() {
    local _mode _eng _ctl _st _kv _line _k _v _hb _now _gc _soft _orig _fds _cap _used _lim _ev _tier _env
    env_probe_memory
    resource_scan_cores
    _mode=$(resource_mode)
    _eng=$(resource_control_engine)
    _tier=$(resource_tier "${ENV_MEM_LIMIT:-0}")
    _ctl=off
    _st=none
    _gc=off
    _soft=; _orig=; _fds=; _cap=; _used=; _lim=; _hb=; _ev=
    _env=$(_res_first_adapter env_state 2>/dev/null) || _env=
    if [ "$_mode" = dynamic ]; then
        _ctl=observe
        if [ "$_eng" = active ]; then
            _ctl='degraded:service-stopped'
            if _res_first_adapter dynamic_running; then
                _ctl='degraded:no-state'
                _kv=$(_res_first_adapter dynamic_kv 2>/dev/null) || _kv=
                if [ -n "$_kv" ]; then
                    for _line in $_kv; do
                        _k=${_line%%=*}
                        _v=${_line#*=}
                        case $_k in
                            control) _ctl=$_v ;; state) _st=$_v ;; gc) _gc=$_v ;; soft) _soft=$_v ;; orig_soft) _orig=$_v ;;
                            fds) _fds=$_v ;; cap_fd) _cap=$_v ;; used_kib) _used=$_v ;; limit_kib) _lim=$_v ;; last_event) _ev=$_v ;;
                            ts_up) _hb=$_v ;;
                        esac
                    done
                    if _now=$(_res_uptime_cs) && [ -n "$_hb" ]; then
                        _hb=$(((_now - _hb) / 100))
                        if [ "$_hb" -gt "${RES_STALE_S:-60}" ] 2>/dev/null; then _ctl=stale; fi
                    fi
                fi
            fi
        fi
    fi
    # 配置说没有主动控制 (被损坏 丢失 恢复) 但控制器服务仍在运行 状态不一致 如实显示 不假装一切正常
    if [ "$_ctl" = off ] || [ "$_ctl" = observe ]; then
        if _res_first_adapter dynamic_running >/dev/null 2>&1; then _ctl='degraded:unexpected-controller'; fi
    fi
    printf 'schema=1\nmode=%s\ncontrol_engine=%s\ncontrol=%s\nstate=%s\ngc=%s\nsoft=%s\norig_soft=%s\nfds=%s\ncap_fd=%s\nused_kib=%s\nlimit_kib=%s\nheartbeat_age_s=%s\nlast_event=%s\ntier=%s\ncore_env=%s\n' \
        "$_mode" "$([ "$_mode" = dynamic ] && printf '%s' "$_eng")" "$_ctl" "$_st" "$_gc" "$_soft" "$_orig" "$_fds" "$_cap" "$_used" "$_lim" "$_hb" "$_ev" "$_tier" "${_env:-none}"
}

_res_control_text() { # 人类可读的主动控制行
    local _ctl _st _soft _cap
    _ctl=$(resource_status_kv | sed -n 's/^control=//p')
    _st=$(resource_status_kv | sed -n 's/^state=//p')
    case $_ctl in
        off) printf '无' ;;
        observe) printf '观察模式 (只观察与记录 不限制连接) 需要主动准入控制请执行 proxy-manager resource control active' ;;
        effective) printf '已生效 (状态 %s) 通过调整 sing-box 的文件描述符软限制限制新连接 已建立的连接不受影响' "$_st"
            [ "$(resource_status_kv | sed -n 's/^core_env=//p')" != pending ] || printf ' ! 内存回收参数要重启 sing-box 后才生效' ;;
        stale) printf '! 控制器没有更新状态 限制可能仍在 请检查服务 或执行 proxy-manager resource release 解除限制' ;;
        degraded:*) printf '! 降级 (%s) 主动控制没有真正生效 不提供保护 查看 proxy-manager resource control status' "${_ctl#degraded:}" ;;
        *) printf '%s' "$_ctl" ;;
    esac
}

_res_drop_debug_listen() {
    if _res_each_adapter config_refresh; then
        printf 'GC 辅助的调试监听已从 sing-box 配置移除 正在运行的 sing-box 要重启后才关闭该监听 APM 不会自动重启\n'
    else
        apm_warn "sing-box 配置没有更新 调试监听可能仍在配置里 请检查"
    fi
}

resource_release() {
    _snell_need_root || return 4
    _res_each_adapter dynamic_release || { apm_err "没有能恢复 sing-box 的原始文件描述符限制"; return 1; }
    _res_log release "manual"
    printf '已把 sing-box 的文件描述符软限制恢复为原始值 (控制器如仍在运行 会按当前压力重新收紧 要彻底关闭请执行 proxy-manager resource control observe)\n'
}

# 启用主动连接准入控制前必须让用户看到的说明 (命令行与 TUI 共用)
resource_control_notice() {
    printf '主动连接准入控制说明：\n'
    printf '  控制器会按内存预算调整 sing-box 的文件描述符软限制 达到预算上限后新连接会排队直至超时 这是为了避免内存耗尽被杀\n'
    printf '  已建立的连接不受影响 不会杀连接 不会重启 sing-box 不会修改 hard 限制 随时可用 proxy-manager resource control observe 关闭并恢复\n'
    printf '  同时为 sing-box 写入两个运行参数 (GODEBUG=disablethp=1 与 GOGC=50) 降低内存占用 下次启动生效 APM 不会重启它 关闭时移除\n'
    printf '  它不能保证永不内存耗尽 请在方便时重启 sing-box 使参数生效 未重启时保护效果明显较弱\n'
    printf '  需要 prlimit (Alpine 包 util-linux-misc) APM 不会静默安装 没有权限或缺少依赖时保持观察模式\n'
}

resource_control() {
    local _sub _yes _a _gc _port
    _sub=${1:-status}
    [ $# -eq 0 ] || shift
    case $_sub in
        status)
            printf '主动控制：%s\n' "$(_res_control_text)"
            resource_status_kv | sed 's/^/  /' ;;
        observe)
            _snell_need_root || return 4
            [ "$(resource_mode)" = dynamic ] || { apm_err "当前不是动态资源管理模式"; return 1; }
            _res_each_adapter dynamic_disable || return 1
            _res_set control_engine=observe control_confirmed= || return 1
            _res_log control "to observe"
            printf '已切换为观察模式 控制器已停止并恢复 sing-box 的原始文件描述符限制\n' ;;
        active)
            _yes=no
            while [ $# -gt 0 ]; do
                case $1 in --yes) _yes=yes ;; *) apm_err "未知参数: $1"; return 2 ;; esac
                shift
            done
            _snell_need_root || return 4
            [ "$(resource_mode)" = dynamic ] || { apm_err "请先选择动态资源管理模式 (proxy-manager resource mode dynamic)"; return 1; }
            _res_need_core || return 1
            if [ "$(resource_control_engine)" = active ] && _res_each_adapter dynamic_running >/dev/null 2>&1; then
                _c=$(_res_first_adapter dynamic_kv 2>/dev/null | sed -n 's/^control=//p')
                case $_c in
                    degraded:*) apm_err "主动控制已授权但当前降级 (${_c#degraded:}) 没有提供保护 查看 proxy-manager resource control status"; return 1 ;;
                esac
                printf '主动控制已启用\n'
                return 0
            fi
            resource_control_notice
            if [ "$_yes" != yes ]; then
                if [ ! -t 0 ] || [ ! -t 1 ]; then
                    apm_err "需要明确确认 非交互环境请加 --yes (没有修改任何设置)"
                    return 1
                fi
                printf '输入 1 确认启用主动控制 其他任何输入取消：'
                _a=
                IFS= read -r _a || _a=
                [ "$_a" = 1 ] || { printf '已取消 保持观察模式\n'; return 1; }
            fi
            _gc=$(resource_gc_mode)
            _port=$(_res_get dbg_port)
            _res_each_adapter dynamic_enable "$_gc" "$_port" || { printf '保持观察模式\n'; return 1; }
            _res_set control_engine=active "control_confirmed=$(date +%F 2>/dev/null)" || { apm_err "无法写入 $(_res_conf)"; _res_each_adapter dynamic_disable; return 1; }
            _res_log control "to active confirmed=yes"
            printf '主动控制已启用 (已持久化 每次启动由控制器重新核对权限与依赖 条件不满足时状态显示降级)\n' ;;
        *) apm_err "用法: resource control [status | observe | active [--yes]]"; return 2 ;;
    esac
}

# 是否监听端口已被占用 (读 /proc/net/tcp 与 tcp6 的本地端口 十六进制)
_res_port_used() { # 端口
    local _h
    _h=$(printf '%04X' "$1")
    awk -v h="$_h" '$2 ~ (":" h "$") && $4 == "0A" { f = 1 } END { exit f ? 0 : 1 }' "$(env_path /proc/net/tcp)" "$(env_path /proc/net/tcp6)" 2>/dev/null
}

# GC 辅助 需要 sing-box 配置里的回环调试监听 默认关闭 启用只写配置 不自动重启 sing-box
resource_gc() {
    local _sub _p _try _c
    _sub=${1:-status}
    [ $# -eq 0 ] || shift
    case $_sub in
        status)
            printf 'GC 辅助：%s\n' "$(resource_gc_mode)"
            _p=$(resource_debug_listen) && printf '  调试监听：%s (只绑定回环 无认证 包含 pprof 与 /debug/gc)\n' "$_p" ;;
        enable)
            _snell_need_root || return 4
            [ "$(resource_mode)" = dynamic ] || { apm_err "GC 辅助属于动态资源管理 请先选择动态模式"; return 1; }
            _res_need_core || return 1
            _p=$(_res_get dbg_port)
            case $_p in ''|*[!0-9]*) _p= ;; esac
            _try=0
            while [ -z "$_p" ] && [ "$_try" -lt 50 ]; do
                _c=$((20000 + $(date +%s 2>/dev/null) % 30000 + _try))
                _res_port_used "$_c" || _p=$_c
                _try=$((_try + 1))
            done
            [ -n "$_p" ] || { apm_err "没有找到可用的回环端口"; return 1; }
            printf 'GC 辅助会在 sing-box 配置里启用调试监听 127.0.0.1:%s (只绑定回环 没有认证 包含 pprof 性能剖析与 GC 触发 本机任何用户都可访问) 需要重新加载或重启 sing-box 后才生效 APM 不会自动重启正在工作的代理服务\n' "$_p"
            _res_set gc=auto "dbg_port=$_p" || return 1
            _res_each_adapter config_refresh || { _res_set gc=off dbg_port= ; apm_err "配置没有写入 GC 辅助没有启用"; return 1; }
            if [ "$(resource_mode)" = dynamic ] && [ "$(resource_control_engine)" = active ]; then _res_each_adapter dynamic_reload auto "$_p" >/dev/null || apm_warn "控制器没有能重新载入设置"; fi
            _res_log gc "enable port=$_p"
            printf '已写入配置 请在合适的时候执行 proxy-manager sing-box restart 使调试监听生效 在此之前 GC 辅助显示不可用\n' ;;
        disable)
            _snell_need_root || return 4
            _res_set gc=off dbg_port= || return 1
            _res_each_adapter config_refresh || apm_warn "配置没有更新 请检查"
            if [ "$(resource_mode)" = dynamic ] && [ "$(resource_control_engine)" = active ]; then _res_each_adapter dynamic_reload off "" >/dev/null || apm_warn "控制器没有能重新载入设置"; fi
            _res_log gc "disable"
            printf 'GC 辅助已关闭 调试监听会在 sing-box 下次重新加载或重启后移除 APM 不会自动重启\n' ;;
        *) apm_err "用法: resource gc [status | enable | disable]"; return 2 ;;
    esac
}

resource_cli() {
    local _sub
    _sub=${1:-status}
    [ $# -eq 0 ] || shift
    case $_sub in
        status)
            if [ "${1:-}" = --kv ]; then resource_status_kv; return $?; fi
            resource_auto_detect passive >/dev/null 2>&1; resource_status ;;
        control) resource_control "$@" ;;
        release) resource_release ;;
        gc) resource_gc "$@" ;;
        mode) resource_apply_mode "$@" ;;
        choose)
            if [ "${1:-}" = --if-pending ]; then
                resource_should_prompt || return 0
                if [ ! -t 0 ] || [ ! -t 1 ]; then
                    printf '资源管理: 尚未完成首次选择 非交互环境不替用户选择 保持当前 (%s) 请在 APM TUI 的 资源管理 页选择\n' "$(resource_mode_label "$(resource_mode)")"
                    return 0
                fi
            fi
            resource_choose ;;
        recover) resource_recover ;;
        protect)
            case ${1:-plan} in
                plan) resource_protect_plan ;;
                enable) shift; resource_protect_enable "$@" ;;
                disable) resource_protect_disable ;;
                *) apm_err "用法: resource protect [plan | enable [--yes] | disable]"; return 2 ;;
            esac
            ;;
        log) [ -f "$(_res_log_file)" ] && cat "$(_res_log_file)" || printf '没有记录\n' ;;
        *) apm_err "用法: resource [status [--kv] | mode dynamic|fixed|off [--yes] | control [status|observe|active [--yes]] | release | gc [status|enable|disable] | choose | recover | protect ... | log]"; return 2 ;;
    esac
}
