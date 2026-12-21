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
_res_get() { [ -r "$(_res_conf)" ] && kv_get "$(_res_conf)" "$1"; }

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
    # 目录不可进入时看不到文件是否存在 不能当成尚未选择
    if [ ! -e "$_c" ] && _core_denied "$_c"; then printf 'denied'; return 0; fi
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
        fixed) printf '静态资源管理（固定比例）' ;;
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
    [ -f "$(_res_conf)" ] && [ -r "$(_res_conf)" ] || return 1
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

# 内存事件与压力读哪个 cgroup: RES_CG 目录 RES_SCOPE 给用户看的统计范围
# 优先 /sys/fs/cgroup 根 (容器里它覆盖全部进程 事件是层级累计的) 宿主机根没有 memory.events 时用 sing-box 进程所在组 最后才是当前进程所在组
_res_cg() {
    local _root _p
    _root=$(env_path /sys/fs/cgroup)
    RES_CG_FALLBACK=0
    if [ -r "$_root/memory.events" ]; then RES_CG=$_root; RES_SCOPE='系统或容器启动以来'; return 0; fi
    core_discover singbox >/dev/null 2>&1 || :
    if [ -n "${CF_PID:-}" ]; then
        _p=$(sed -n 's/^0:://p' "$(env_path "/proc/$CF_PID/cgroup")" 2>/dev/null | head -n 1)
        if [ -n "$_p" ] && [ -r "$_root$_p/memory.events" ]; then RES_CG=$_root$_p; RES_SCOPE='仅 sing-box 所在资源组'; return 0; fi
    fi
    # sing-box 停止时仍读它的服务组 避免数据源随运行状态切换
    if [ -r "$_root/openrc.sing-box/memory.events" ]; then RES_CG=$_root/openrc.sing-box; RES_SCOPE='仅 sing-box 所在资源组'; return 0; fi
    RES_CG=$(_lm_cg_dir) || return 1
    RES_CG_FALLBACK=1
    RES_SCOPE='仅当前进程所在资源组，可能不含 sing-box'
}

# cgroup 事件计数: RES_OOM RES_MAX (读不到为空)
_res_events() {
    local _d _k _v
    RES_OOM=
    RES_MAX=
    _res_cg || return 1
    _d=$RES_CG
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
    # 计数只在同一个资源组之间可比
    _res_same_cg || return 0
    RES_LAST_OOM=$(kv_get "$(_res_last)" oom_kill)
    RES_LAST_MAX=$(kv_get "$(_res_last)" max)
}

_res_same_cg() {
    local _c
    _c=$(kv_get "$(_res_last)" cg)
    [ -z "$_c" ] || [ "$_c" = "${RES_CG:-}" ]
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
        printf 'warning|触及内存上限次数增加 (max 事件 %s 上次记录 %s 可能只是缓存回收)' "$RES_MAX" "$RES_LAST_MAX"
        return 0
    fi
    if [ -z "$RES_LAST_MAX" ]; then printf 'normal|没有 OOM 记录 还没有可比较的上次记录'; else printf 'normal|没有 OOM 记录 上限触及次数没有增加'; fi
}

# 记录当前计数, 供下次比较 需要 root 能写 失败不影响显示
_res_record() {
    [ -n "${RES_OOM:-}${RES_MAX:-}" ] || return 0
    env_is_root || return 0
    _lm_write_kv "$(_res_last)" 600 <<EOS 2>/dev/null
oom_kill=${RES_OOM:-0}
max=${RES_MAX:-0}
cg=${RES_CG:-}
EOS
    return 0
}

_res_level_label() {
    case $1 in
        normal) printf '未见 OOM' ;; warning) printf '有需要关注的事件' ;; danger) printf '有新增或未读过的 OOM 终止' ;; *) printf '未知' ;;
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

# ---- 默认页 (V110-002) ----
# 三层信息: resource_status 日常状态  resource_detail 详细诊断  resource_help 原理与限制 TUI 与命令行共用

_res_kv() { printf '%s\n' "$RES_KV" | sed -n "s/^$1=//p"; }

_res_ctl_state_text() { # 控制器 state
    case $1 in
        limited) printf '按内存预算设有连接上限' ;;
        pressure) printf '内存压力中，正在收紧新连接' ;;
        recovering) printf '压力缓解，逐步放宽' ;;
        settling) printf '内存回收后观察中' ;;
        init) printf '正在初始化' ;;
        *) printf '控制器状态未知' ;;
    esac
}

_res_degraded_text() { # 原因代码
    case $1 in
        service-stopped) printf '控制服务没有运行' ;;
        no-state) printf '控制服务没有给出状态' ;;
        no-target) printf 'sing-box 没有运行' ;;
        core-no-backoff*) printf 'sing-box 版本低于 1.14.2' ;;
        no-prlimit*) printf '缺少 prlimit' ;;
        no-permission*|verify-*) printf '没有权限修改限制' ;;
        small-memory) printf '内存上限不超过 96 MiB' ;;
        no-cgroup|no-memory-data) printf '读不到内存数据' ;;
        unexpected-controller) printf '配置为只观察，但控制服务仍在运行' ;;
        *) printf '%s' "$1" ;;
    esac
}

_res_ctl_line() {
    local _ctl _why
    _ctl=$(_res_kv control)
    case $_ctl in
        observe)
            _why=$(_res_first_adapter dynamic_blocker 2>/dev/null) || _why=
            if [ -n "$_why" ]; then printf '连接控制：只观察（本机不可启用：%s）\n' "$_why"
            else printf '连接控制：只观察，不限制连接\n'; fi ;;
        effective)
            printf '连接控制：已生效，%s\n' "$(_res_ctl_state_text "$(_res_kv state)")"
            [ "$(_res_kv core_env)" != pending ] || printf '! 内存回收参数要重启 sing-box 后才生效\n' ;;
        stale) printf '! 连接控制：状态过期，限制可能仍在，请解除限制或关闭\n' ;;
        degraded:unexpected-controller)
            printf '! 连接控制：状态不一致，控制服务仍在运行，连接可能仍受限\n'
            printf '! 停止它：apm resource control observe\n' ;;
        degraded:*)
            printf '! 连接控制：没有真正生效（%s）\n' "$(_res_degraded_text "${_ctl#degraded:}")" ;;
        *) printf '连接控制：未知\n' ;;
    esac
}

# 当前内存压力 (cgroup PSI 的 some avg10) 只陈述数值 不下正常或不足的结论
_res_psi() { # some 行的字段名 avg10 avg60 avg300
    local _d _v
    _res_cg || return 1
    _d=$RES_CG
    _v=$(sed -n "s/^some .*$1=\([0-9.]*\).*/\1/p" "$_d/memory.pressure" 2>/dev/null)
    [ -n "$_v" ] || return 1
    printf '%s' "$_v"
}

# 低内存保护的实际生效情况 复用 lowmem 的检测结果 不只看配置
_res_protect_text() {
    local _v
    case $(lm_enabled_state) in denied) printf '需要 root 才能判断'; return 0 ;; esac
    case $(resource_protection) in
        on)
            _v=$(lowmem_status 2>/dev/null | sed -n 's/^[[:space:]]*保护状态：//p' | head -n 1)
            printf '%s' "${_v:-已开启，生效情况未知}" ;;
        off) printf '已由用户关闭' ;;
        *) printf '未开启' ;;
    esac
}

resource_status() {
    local _mode _k _v _new _unsup _psi
    env_probe_memory
    resource_scan_cores
    _mode=$(resource_mode)
    RES_KV=$(resource_status_kv)
    env_probe_memory
    resource_scan_cores
    printf '当前模式：%s' "$(resource_mode_label "$_mode")"
    if [ "$_mode" = dynamic ] && [ "$(_res_get decided_by)" = auto ]; then printf '（按内存自动开启）'; fi
    printf '\n'
    if [ -n "$RES_PRESENT" ]; then printf '适用对象：%s\n' "$(for _k in $RES_PRESENT; do core_name "$_k"; done)"
    else printf '适用对象：没有受支持的 Core\n'; fi
    case $_mode in
        dynamic)
            if _lm_daemon_running; then printf '后台守护：运行中（退出本界面后继续运行）\n'
            else printf '! 后台守护：没有运行，重新选择动态模式可恢复\n'; fi
            _res_ctl_line ;;
        fixed) _res_each_adapter fixed_brief ;;
    esac
    # 配置没有主动控制 但控制服务仍在运行
    if [ "$_mode" != dynamic ] && [ "$(_res_kv control)" = degraded:unexpected-controller ]; then _res_ctl_line; fi
    [ "$_mode" != denied ] || printf '连接控制：未知（需要 root 读取设置）\n'
    _v=$(_res_protect_text)
    case $_v in 部分*|*没有生效*) printf '! ' ;; esac
    printf '内存保护：%s\n' "$_v"
    if [ "${ENV_MEM_LIMIT:-0}" -gt 0 ] 2>/dev/null && [ "${ENV_MEM_CUR:-0}" -ge 0 ] 2>/dev/null; then
        printf '内存使用：%s / %s MiB（含缓存）\n' "$((ENV_MEM_CUR / 1048576))" "$((ENV_MEM_LIMIT / 1048576))"
    else
        printf '内存使用：未知\n'
    fi
    RES_SCOPE=
    _res_cg || :
    if _psi=$(_res_psi avg10); then
        printf '当前压力：近 10 秒有 %s%% 的时间在等待内存\n' "$_psi"
        case $RES_SCOPE in 仅*) printf '  （压力与终止记录%s）\n' "$RES_SCOPE" ;; esac
    else printf '当前压力：无法读取\n'; fi
    _new=
    if _res_events && [ -n "$RES_OOM" ]; then
        _res_read_last
        printf '终止记录：OOM 累计 %s 次（%s）\n' "$RES_OOM" "$RES_SCOPE"
        if [ -n "$RES_LAST_OOM" ] && [ "$RES_OOM" -gt "$RES_LAST_OOM" ] 2>/dev/null; then _new=$((RES_OOM - RES_LAST_OOM)); fi
    else
        printf '终止记录：无法读取\n'
    fi
    [ -z "$_new" ] || printf '! 新增 %s 次 OOM 终止，查看详细诊断后清除提示\n' "$_new"
    if [ -n "$(_res_get switching)" ]; then printf '! 上次模式切换被中断，请执行恢复\n'; fi
    if resource_pending_choice; then printf '! 尚未完成首次选择（只需一次）\n'; fi
    env_probe_memory
    if [ "$(resource_first_policy "${ENV_MEM_LIMIT:-0}")" = unsupported ]; then
        printf '! 内存低于 %s MiB 的支持档位，不提供保护承诺\n' "$RES_AUTO_MIN_MIB"
    fi
    for _unsup in $RES_UNSUPPORTED; do
        printf '! 暂不支持：%s（资源管理只适配 sing-box）\n' "$(core_name "$_unsup")"
    done
    # 只建立或重置基线 新增提示保留到用户打开详细诊断
    _res_events || return 0
    _res_read_last
    if [ ! -f "$(_res_last)" ] || { [ -n "$RES_LAST_OOM" ] && [ "$RES_OOM" -lt "$RES_LAST_OOM" ] 2>/dev/null; }; then _res_record; fi
    return 0
}

# ---- 详细诊断 (按需读取一次) ----

# 长记录按空格折行 避免终端从中间截断
_res_wrap() {
    awk '{ line = ""; n = split($0, w, " ")
        for (i = 1; i <= n; i++) {
            if (line != "" && length(line) + length(w[i]) > 72) { print "    " line; line = "  " }
            line = (line == "" ? w[i] : (line == "  " ? line w[i] : line " " w[i]))
        }
        if (line != "") print "    " line }'
}

resource_detail() {
    local _mode _ev _k _psi _t
    env_probe_memory
    resource_scan_cores
    _mode=$(resource_mode)
    printf '本页数据在打开时读取一次\n'
    printf '\n[用户配置]（%s）\n' "$(_res_conf)"
    if [ "$_mode" = denied ]; then
        printf '  读不到设置文件，需要 root\n'
    else
        printf '  模式：%s（%s）\n' "$(resource_mode_label "$_mode")" "$_mode"
        printf '  决定方式：%s\n' "$(case $(_res_get decided_by) in auto) printf '自动' ;; user) printf '用户' ;; *) printf '尚无' ;; esac)"
        printf '  连接控制：%s\n' "$(case $(resource_control_engine) in active) printf '主动（active）' ;; *) printf '只观察（observe）' ;; esac)"
        printf '  GC 辅助：%s\n' "$(case $(resource_gc_mode) in auto) printf '开启' ;; *) printf '关闭' ;; esac)"
    fi
    printf '\n[内存]\n'
    if [ "${ENV_MEM_LIMIT:-0}" -gt 0 ] 2>/dev/null; then
        printf '  有效上限：%s MiB（%s 字节，来源 %s）\n' "$((ENV_MEM_LIMIT / 1048576))" "$ENV_MEM_LIMIT" "$ENV_MEM_LIMIT_SRC"
        _t=$(resource_tier "$ENV_MEM_LIMIT")
        if [ "$_t" = 1024 ]; then _t='1 GiB 及以上'; else _t="$_t MiB 档"; fi
        printf '  参考归类：%s（只用于静态比例与说明，自动开启按实际字节判断）\n' "$_t"
    else
        printf '  有效上限：未知\n'
    fi
    if [ "${ENV_MEM_CUR:-0}" -ge 0 ] 2>/dev/null; then printf '  当前使用：%s MiB（含页缓存，来源 %s）\n' "$((ENV_MEM_CUR / 1048576))" "${ENV_MEM_CUR_SRC:-unknown}"; else printf '  当前使用：未知\n'; fi
    if [ -n "${ENV_MEM_WORKSET:-}" ]; then
        printf '  估算工作集：%s MiB（%s 字节，current - inactive_file；卸载后残留的干净文件缓存通常可回收，不代表进程泄漏）\n' "$((ENV_MEM_WORKSET / 1048576))" "$ENV_MEM_WORKSET"
    fi
    [ -z "${ENV_MEM_ANON:-}" ] || printf '  匿名内存：%s MiB\n' "$((ENV_MEM_ANON / 1048576))"
    if [ -n "${ENV_MEM_FILE:-}" ] || [ -n "${ENV_MEM_INACTIVE_FILE:-}" ]; then
        printf '  文件页缓存：%s MiB（非活跃 %s MiB，活跃 %s MiB，脏页 %s MiB，回写 %s MiB）\n' \
            "$(( ${ENV_MEM_FILE:-0} / 1048576 ))" "$(( ${ENV_MEM_INACTIVE_FILE:-0} / 1048576 ))" \
            "$(( ${ENV_MEM_ACTIVE_FILE:-0} / 1048576 ))" "$(( ${ENV_MEM_DIRTY:-0} / 1048576 ))" "$(( ${ENV_MEM_WRITEBACK:-0} / 1048576 ))"
    fi
    if [ -n "${ENV_MEM_KERNEL:-}" ] || [ -n "${ENV_MEM_SLAB_RECLAIM:-}" ] || [ -n "${ENV_MEM_SLAB_UNRECLAIM:-}" ]; then
        printf '  内核与 Slab：%s MiB（可回收 slab %s MiB，不可回收 slab %s MiB）\n' \
            "$(( ${ENV_MEM_KERNEL:-0} / 1048576 ))" "$(( ${ENV_MEM_SLAB_RECLAIM:-0} / 1048576 ))" "$(( ${ENV_MEM_SLAB_UNRECLAIM:-0} / 1048576 ))"
    fi
    if [ -n "${ENV_SWAP_CUR:-}" ]; then
        printf '  cgroup Swap：%s / %s\n' "$((ENV_SWAP_CUR / 1048576)) MiB" "$([ -n "${ENV_SWAP_CG_MAX:-}" ] && printf '%s MiB' "$((ENV_SWAP_CG_MAX / 1048576))" || printf '无限额')"
    fi
    if _psi=$(_res_psi avg10); then printf '  内存压力 some：10 秒 %s%%，60 秒 %s%%，300 秒 %s%%\n' "$_psi" "$(_res_psi avg60)" "$(_res_psi avg300)"
    else printf '  内存压力：无法读取（需要 cgroup v2 的 memory.pressure）\n'; fi
    if _res_events; then
        printf '  统计范围：%s\n' "$RES_SCOPE"
        printf '  累计事件：oom_kill %s 次，max %s 次（max 是触及上限的次数，包含正常的缓存回收）\n' "${RES_OOM:-0}" "${RES_MAX:-0}"
        _ev=$(resource_level)
        printf '  事件变化：%s\n' "$(_res_level_label "${_ev%%|*}")"
        printf '    %s\n' "${_ev#*|}"
    else
        printf '  累计事件：无法读取\n'
    fi
    printf '\n[运行组件]\n'
    if _lm_daemon_running; then printf '  观察守护 apm-lowmem：运行中\n'; else printf '  观察守护 apm-lowmem：没有运行\n'; fi
    if [ -n "$RES_PRESENT" ]; then printf '  受支持 Core：%s\n' "$(for _k in $RES_PRESENT; do core_name "$_k"; done)"; else printf '  受支持 Core：没有\n'; fi
    if [ "$_mode" = fixed ]; then _res_each_adapter fixed_state | sed 's/^/  /'; fi
    printf '  内存保护：%s\n' "$(_res_protect_text)"
    printf '\n[控制器状态]（resource status --kv）\n'
    resource_status_kv | sed 's/^/  /'
    printf '\n[最近事件]（观察守护记录，最后 5 条）\n'
    _ev=$(_res_recent_events)
    if [ -n "$_ev" ]; then printf '%s\n' "$_ev" | _res_wrap; else printf '  没有记录或读不到\n'; fi
    printf '\n[操作记录]（%s，最后 8 条）\n' "$(_res_log_file)"
    if [ -r "$(_res_log_file)" ]; then tail -n 8 "$(_res_log_file)" | _res_wrap; else printf '  没有记录或读不到\n'; fi
    printf '\n更多网络与进程保护细节：apm lowmem detail\n'
    # 退回到当前进程组时不覆盖来自其他资源组的基线
    if _res_events && { [ "$RES_CG_FALLBACK" = 0 ] || [ ! -f "$(_res_last)" ] || _res_same_cg; }; then _res_record; fi
    return 0
}

# ---- 帮助 ----

resource_help() {
    cat <<'EOS'
三种模式
  动态  常驻观察守护，记录内存事件
        默认只观察；可另行确认启用主动连接控制
  静态  给 sing-box 写入固定内存封顶（实验性）
        没有常驻进程，sing-box 下次启动生效
  关闭  停止守护，恢复 APM 改过的设置

内存保护（低内存保护）
  与模式分开的可选项：调整 TCP 缓冲和 sshd 的
  OOM 优先级，修改前先预览并确认
  它与 Snell 菜单里的网络与进程保护是同一套机制

主动连接控制
  按内存预算调整 sing-box 的文件描述符软限制
  超出预算的新连接要等待，可能超时
  已建立的连接不受影响
  需要内存上限大于 96 MiB、sing-box 1.14.2 或更新、
  prlimit 和权限
  回收辅助默认关闭：apm resource gc

术语
  OOM       内存耗尽时内核终止进程
  当前压力  最近 10 秒因等待内存而停顿的时间比例
  累计次数  历史总数，不代表现在；范围写在数值旁

限制
  任何模式都不能保证不发生 OOM
  内存封顶只约束 Go 堆，不约束内核网络缓冲
  内存保护与主动控制尚未在各类真实服务器上充分验证
  不监控 CPU、重传率和连接数趋势
  资源管理只适配 sing-box

命令  apm resource status | detail | help | log
文档  https://github.com/csjcsl666/alpine-proxy-manager#资源管理
EOS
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

_res_fixed_any() {
    local _k
    for _k in $RES_PRESENT; do
        command -v "resource_adapter_${_k}_fixed_mib" >/dev/null 2>&1 || continue
        [ -z "$("resource_adapter_${_k}_fixed_mib" "$(_res_fixed_tier)" "$ENV_MEM_LIMIT")" ] || return 0
    done
    return 1
}

_res_fixed_plan() {
    local _k _m
    for _k in $RES_PRESENT; do
        command -v "resource_adapter_${_k}_fixed_mib" >/dev/null 2>&1 || continue
        _m=$("resource_adapter_${_k}_fixed_mib" "$(_res_fixed_tier)" "$ENV_MEM_LIMIT")
        if [ -n "$_m" ]; then
            "resource_adapter_${_k}_fixed_plan" "$_m"
        else
            printf '  %s 该档位 (%s MiB) 没有已验证的固定比例 不写入任何内存封顶\n' "$(core_name "$_k")" "$((ENV_MEM_LIMIT / 1048576))"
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
    printf '风险警告：有效内存 %s MiB 低于 %s MiB\n' "$((ENV_MEM_LIMIT / 1048576))" "$RES_AUTO_MIN_MIB"
    printf '  这个档位没有验证数据，资源管理不作任何保护承诺\n'
    printf '  动态模式常驻约 1 MB 的观察守护，不能防止 OOM\n'
    printf '  静态模式在这个内存下不写任何内存封顶\n'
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
        off) printf '资源管理已关闭，APM 改过的设置已恢复\nCore 配置与运行状态没有改动，重启和重装不会自动开启\n' ;;
        dynamic) printf '已选择：动态资源管理（只观察，不限制连接）\n主动连接控制需另行确认：proxy-manager resource control active\n' ;;
        fixed)
            if _res_fixed_any; then printf '已选择：静态资源管理（实验性固定比例）\n内存封顶在 sing-box 下次启动时生效，APM 不重启它\n'
            else printf '已选择：静态资源管理\n本机内存档位没有可用比例，没有写入内存封顶，当前不限制任何资源\n'; fi ;;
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
    printf '内存保护已关闭，Core 配置与运行状态没有改动\n'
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
    printf '  1 动态资源管理：后台观察守护，默认只观察，不能保证避免 OOM\n'
    printf '  2 静态资源管理：实验性固定封顶，只在 64 与 128 MiB 档写入\n'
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
# control 取值 off observe effective degraded:<原因> stale unknown (读不到设置)   state 取值 none init limited pressure recovering settling unknown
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
    if [ "$_mode" = denied ]; then
        _ctl=unknown
    elif [ "$_ctl" = off ] || [ "$_ctl" = observe ]; then
        if _res_first_adapter dynamic_running >/dev/null 2>&1; then _ctl='degraded:unexpected-controller'; fi
    fi
    printf 'schema=1\nmode=%s\ncontrol_engine=%s\ncontrol=%s\nstate=%s\ngc=%s\nsoft=%s\norig_soft=%s\nfds=%s\ncap_fd=%s\nused_kib=%s\nlimit_kib=%s\nheartbeat_age_s=%s\nlast_event=%s\ntier=%s\ncore_env=%s\n' \
        "$_mode" "$([ "$_mode" = dynamic ] && printf '%s' "$_eng")" "$_ctl" "$_st" "$_gc" "$_soft" "$_orig" "$_fds" "$_cap" "$_used" "$_lim" "$_hb" "$_ev" "$_tier" "${_env:-none}"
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
    printf '已解除当前连接限制\n控制器如仍在运行，之后可能按压力重新收紧\n彻底关闭：proxy-manager resource control observe\n'
}

# 启用主动连接准入控制前必须让用户看到的说明 (命令行与 TUI 共用)
resource_control_notice() {
    printf '主动连接控制说明：\n'
    printf '  按内存预算限制 sing-box 能打开的文件描述符\n'
    printf '  达到上限后新连接要等待，可能超时\n'
    printf '  已建立的连接不受影响，不杀连接，不重启 sing-box\n'
    printf '  同时写入两个运行参数降低内存占用\n'
    printf '    GODEBUG=disablethp=1 与 GOGC=50\n'
    printf '  参数在 sing-box 下次启动生效，重启前保护效果较弱\n'
    printf '  不能保证不发生内存耗尽\n'
    printf '  需要内存上限大于 96 MiB、sing-box 1.14.2 或更新\n'
    if command -v prlimit >/dev/null 2>&1; then
        printf '  依赖 prlimit（util-linux-misc）：已安装\n'
    else
        printf '  缺少 prlimit（util-linux-misc），确认启用后将自动尝试安装；安装失败则保持只观察\n'
    fi
    printf '  条件不满足时保持只观察\n'
    printf '  关闭并恢复：proxy-manager resource control observe\n'
}

resource_control() {
    local _sub _yes _a _gc _port
    _sub=${1:-status}
    [ $# -eq 0 ] || shift
    case $_sub in
        status)
            RES_KV=$(resource_status_kv)
            resource_scan_cores
            case $(_res_kv control) in off) printf '连接控制：无（当前不是动态模式）\n' ;; *) _res_ctl_line ;; esac
            printf '%s\n' "$RES_KV" | sed 's/^/  /' ;;
        observe)
            _snell_need_root || return 4
            # 非动态模式下残留的控制服务也要能从这里停掉
            if [ "$(resource_mode)" != dynamic ]; then
                _res_first_adapter dynamic_running >/dev/null 2>&1 || { apm_err "当前不是动态资源管理模式"; return 1; }
                _res_each_adapter dynamic_disable || return 1
                _res_log control "stop-leftover"
                printf '残留的控制服务已停止，原始限制已恢复\n'
                return 0
            fi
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
            printf '主动控制已启用并记住\n每次启动会重新核对条件，不满足时状态显示没有生效\n' ;;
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
            printf 'GC 辅助会在 sing-box 配置里启用调试监听 127.0.0.1:%s\n只绑定回环，没有认证，包含 pprof 与 GC 触发，本机任何用户都可访问\n重新加载或重启 sing-box 后生效，APM 不会自动重启\n' "$_p"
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
            resource_auto_detect passive >/dev/null 2>&1
            printf '资源管理\n'
            resource_status
            printf '详细诊断 apm resource detail  帮助 apm resource help\n' ;;
        detail) resource_detail ;;
        help) resource_help ;;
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
        *) apm_err "用法: resource [status [--kv] | detail | help | mode dynamic|fixed|off [--yes] | control [status|observe|active [--yes]] | release | gc [status|enable|disable] | choose | recover | protect ... | log]"; return 2 ;;
    esac
}
