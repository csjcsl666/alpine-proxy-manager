# shellcheck shell=sh
# 资源管理的 sing-box 适配层 只提供事实与说明 不调用公共层的启用与关闭
# 数据来源 research/SINGBOX_CORE_VERSION_STRATEGY.md 第 11 到 16 节 (cgroup 整机模拟 不含内核 socket 内存 真实机器未验证)
# 这些数据只用于 sing-box 不得套用到其他 Core

resource_adapter_singbox_present() {
    core_discover singbox
    [ "$CF_INSTALLED" = yes ] && [ "$CF_MANAGED" = yes ]
}

resource_adapter_singbox_note() { # TIER
    case $1 in
        64) printf 'sing-box 64 MiB 档: 基础功能可用 (模拟) 并发与大流量受限 真实容量待验证 不提供连接数建议 持续传输每条连接内存是空闲持有的数倍 低内存保护见 资源管理 (proxy-manager resource)' ;;
        128) printf 'sing-box 128 MiB 档: 最新稳定 Core 在模拟中可运行 余量约 20 MiB 模拟通过点不是建议连接数 尚无真实 VPS 验证' ;;
        256|512|1024) printf 'sing-box 该档位不预设连接数上限 设计方向 没有实测' ;;
    esac
}

# ---- 静态模式 (固定比例) sing-box 的 GOMEMLIMIT ----
# 机制 /etc/conf.d/sing-box 里 APM 自己的带标记块 export GOMEMLIMIT=NMiB OpenRC 启动服务时读取 (沙盒真实 OpenRC 已验证传给 supervise-daemon 的子进程)
# 软限制 只约束 Go 堆 不约束内核 socket 内存 文件映射 页表 不会终止进程 sing-box 下次启动才生效 APM 不重启它
# 比例来自 P8 与 P10 的单次模拟点 (64 MiB 62.5 percent 128 MiB 70 percent) 实验性参数 不是最佳值或安全上限 其他档位没有数据 不设

_rsb_confd() { env_path /etc/conf.d/sing-box; }
_rsb_record() { printf '%s/resource-singbox.fixed' "$(state_var)"; }
RSB_BEGIN='# apm-resource begin (managed by Alpine Proxy Manager, do not edit)'
RSB_END='# apm-resource end'

resource_adapter_singbox_fixed_mib() { # TIER LIMIT_BYTES  (TIER 为 below 表示低于验证过的内存范围 不给参数)
    case $1 in
        64) printf '%s' $(($2 * 625 / 1000 / 1048576)) ;;
        128) printf '%s' $(($2 * 70 / 100 / 1048576)) ;;
    esac
}

resource_adapter_singbox_fixed_plan() { # MIB
    printf '  sing-box 内存封顶 (实验性 软限制 只约束 Go 堆)：在 /etc/conf.d/sing-box 写入带标记块 export GOMEMLIMIT=%sMiB\n' "$1"
    printf '    只在 sing-box 下次启动时生效 APM 不会重启它 不修改 sing-box 的配置与连接 管理员已设置 GOMEMLIMIT 时不覆盖\n'
}

# 文件里块外是否已有 GOMEMLIMIT (管理员自己设置的)
_rsb_admin_set() { # 文件
    awk -v b="$RSB_BEGIN" -v e="$RSB_END" '
        $0 == b { skip = 1; next }
        $0 == e { skip = 0; next }
        !skip && $0 !~ /^[[:space:]]*#/ && /GOMEMLIMIT/ { found = 1 }
        END { exit found ? 0 : 1 }' "$1"
}

resource_adapter_singbox_fixed_apply() { # MIB
    local _f _c _had
    _f=$(_rsb_confd)
    if [ -f "$_f" ] && _rsb_admin_set "$_f"; then
        apm_err "$_f 里已有管理员设置的 GOMEMLIMIT APM 不覆盖 静态模式没有应用"
        return 1
    fi
    mkdir -p -- "$(dirname "$_f")" || return 1
    _c=$(txn_new_candidate "$_f") || return 1
    {
        if [ -f "$_f" ]; then
            awk -v b="$RSB_BEGIN" -v e="$RSB_END" '$0 == b { skip = 1; next } $0 == e { skip = 0; next } !skip { print }' "$_f"
        fi
        printf '%s\nexport GOMEMLIMIT=%sMiB\n%s\n' "$RSB_BEGIN" "$1" "$RSB_END"
    } > "$_c" || { rm -f -- "$_c"; return 1; }
    chmod 644 "$_c"
    mv -f -- "$_c" "$_f" || { rm -f -- "$_c"; return 1; }
    # 记录写入的值 移除时只认仍然等于它的块 (管理员改过的块不动)
    mkdir -p -- "$(state_var)" && printf '%s\n' "$1" > "$(_rsb_record)" && chmod 600 "$(_rsb_record)"
    printf '已写入 %s GOMEMLIMIT=%sMiB (sing-box 下次启动时生效)\n' "${_f#"${APM_SYSROOT:-}"}" "$1"
}

# 只移除 APM 自己写入且仍然未被改动的块 块里被管理员改过就不动并说明
resource_adapter_singbox_fixed_remove() {
    local _f _c _inner _want
    _f=$(_rsb_confd)
    [ -f "$_f" ] || return 0
    grep -qxF "$RSB_BEGIN" "$_f" || return 0
    _inner=$(awk -v b="$RSB_BEGIN" -v e="$RSB_END" '$0 == b { inb = 1; next } $0 == e { inb = 0; next } inb { print }' "$_f")
    _want=
    [ ! -f "$(_rsb_record)" ] || _want=$(head -n 1 "$(_rsb_record)")
    case $_inner in
        "export GOMEMLIMIT=${_want}MiB") ;;
        *)
            apm_warn "${_f#"${APM_SYSROOT:-}"} 里 APM 的块已被修改 没有移除 请管理员自行处理"
            return 1 ;;
    esac
    _c=$(txn_new_candidate "$_f") || return 1
    awk -v b="$RSB_BEGIN" -v e="$RSB_END" '$0 == b { skip = 1; next } $0 == e { skip = 0; next } !skip { print }' "$_f" > "$_c" || { rm -f -- "$_c"; return 1; }
    if grep -q '[^[:space:]]' "$_c"; then
        chmod 644 "$_c"
        mv -f -- "$_c" "$_f" || { rm -f -- "$_c"; return 1; }
    else
        rm -f -- "$_c" "$_f"
    fi
    rm -f -- "$(_rsb_record)"
    printf '已移除 APM 写入的 GOMEMLIMIT\n'
}

resource_adapter_singbox_fixed_state() {
    local _f _v _env
    _f=$(_rsb_confd)
    if ! { [ -f "$_f" ] && grep -qxF "$RSB_BEGIN" "$_f"; }; then printf 'sing-box 内存封顶：没有写入\n'; return 0; fi
    _v=$(sed -n 's/^export GOMEMLIMIT=//p' "$_f" | head -n 1)
    core_discover singbox
    if [ -n "${CF_PID:-}" ] && [ -r "$(env_path "/proc/$CF_PID/environ")" ]; then
        _env=$(tr '\0' '\n' < "$(env_path "/proc/$CF_PID/environ")" 2>/dev/null | sed -n 's/^GOMEMLIMIT=//p' | head -n 1)
        if [ "$_env" = "$_v" ]; then printf 'sing-box 内存封顶：GOMEMLIMIT=%s 已在运行中的 sing-box 生效\n' "$_v"
        else printf 'sing-box 内存封顶：GOMEMLIMIT=%s 已写入 运行中的 sing-box 还没有 (下次启动生效 APM 不自动重启)\n' "$_v"; fi
    else
        printf 'sing-box 内存封顶：GOMEMLIMIT=%s 已写入 (sing-box 下次启动生效)\n' "$_v"
    fi
}

# 默认页用的一行摘要 完整参数见 fixed_state
resource_adapter_singbox_fixed_brief() {
    local _f _v _env
    _f=$(_rsb_confd)
    if ! { [ -f "$_f" ] && grep -qxF "$RSB_BEGIN" "$_f"; }; then
        printf '! 内存封顶：没有写入，静态模式当前不限制任何资源\n'
        return 0
    fi
    _v=$(sed -n 's/^export GOMEMLIMIT=//p' "$_f" | head -n 1)
    core_discover singbox
    if [ -n "${CF_PID:-}" ] && [ -r "$(env_path "/proc/$CF_PID/environ")" ]; then
        _env=$(tr '\0' '\n' < "$(env_path "/proc/$CF_PID/environ")" 2>/dev/null | sed -n 's/^GOMEMLIMIT=//p' | head -n 1)
        if [ "$_env" = "$_v" ]; then printf '内存封顶：%s MiB，已应用（实验性）\n' "${_v%MiB}"
        else printf '! 内存封顶：%s MiB，重启 sing-box 后才应用（实验性）\n' "${_v%MiB}"; fi
    else
        printf '内存封顶：%s MiB，sing-box 下次启动应用（实验性）\n' "${_v%MiB}"
    fi
}

# ---- 动态主动控制的 Core 运行参数 (V110-001) ----
# 只在用户确认启用主动控制后写入 /etc/conf.d/sing-box 的独立标记块 关闭 切换模式 卸载时移除
#   GODEBUG=disablethp=1  Go 堆不使用透明大页 只影响 sing-box 进程 不改系统 THP 设置
#   GOGC=50               堆增长到存活量的 1.5 倍即回收 按比例工作 空闲时不会空转
# 下次 sing-box 启动才生效 APM 不重启它 管理员在块外已设置的同名变量不覆盖
RSB_ENV_BEGIN='# apm-resource-env begin (managed by Alpine Proxy Manager, do not edit)'
RSB_ENV_END='# apm-resource-env end'
RSB_ENV_GODEBUG='export GODEBUG=disablethp=1'
RSB_ENV_GOGC='export GOGC=50'

_rsb_env_outside() { # 文件  输出标记块以外的内容
    awk -v b="$RSB_ENV_BEGIN" -v e="$RSB_ENV_END" '$0 == b { skip = 1; next } skip && $0 == e { skip = 0; next } !skip { print }' "$1"
}
_rsb_env_inside() { awk -v b="$RSB_ENV_BEGIN" -v e="$RSB_ENV_END" '$0 == b { inb = 1; next } $0 == e { inb = 0; next } inb { print }' "$1"; }

_rsb_env_mark() { printf '%s/resource-singbox.envnew' "$(state_var)"; }

# 用候选内容原子替换文件 保留原有权限与属主 符号链接改写它指向的文件 只有 APM 自己新建的文件在内容清空后删除
_rsb_env_commit() { # 目标 候选
    local _t _n
    _t=$1
    [ ! -L "$_t" ] || _t=$(readlink -f -- "$_t") || { rm -f -- "$2"; return 1; }
    if [ ! -e "$_t" ]; then
        chmod 644 "$2"
        mkdir -p -- "$(state_var)" && : > "$(_rsb_env_mark)"
        mv -f -- "$2" "$_t" || { rm -f -- "$2"; return 1; }
        return 0
    fi
    if [ -f "$(_rsb_env_mark)" ] && ! grep -q '[^[:space:]]' "$2"; then
        rm -f -- "$2" "$_t" "$(_rsb_env_mark)"
        return 0
    fi
    _n=$_t.apm-new.$$
    if cp -p -- "$_t" "$_n" && cat -- "$2" > "$_n" && mv -f -- "$_n" "$_t"; then
        rm -f -- "$2"
        return 0
    fi
    rm -f -- "$_n" "$2"
    return 1
}

# 块完整 (有结束标记) 且块内只有 APM 自己会写的行时才允许改写
_rsb_env_block_ours() { # 文件
    grep -qxF "$RSB_ENV_END" "$1" || return 1
    ! _rsb_env_inside "$1" | grep -vxF -e "$RSB_ENV_GODEBUG" -e "$RSB_ENV_GOGC" | grep -q .
}

resource_adapter_singbox_env_apply() {
    local _f _c _lines _skip _v _want _old
    _f=$(_rsb_confd)
    if [ -f "$_f" ] && grep -qxF "$RSB_ENV_BEGIN" "$_f" && ! _rsb_env_block_ours "$_f"; then
        apm_warn "${_f#"${APM_SYSROOT:-}"} 里 APM 的运行参数块已被修改 保持原样"
        return 0
    fi
    _lines=
    _skip=
    for _want in "$RSB_ENV_GODEBUG" "$RSB_ENV_GOGC"; do
        _v=${_want#export }
        _v=${_v%%=*}
        if [ -f "$_f" ] && _rsb_env_outside "$_f" | grep -v '^[[:space:]]*#' | grep -qw "$_v"; then
            _skip="$_skip $_v"
        else
            _lines="$_lines$_want
"
        fi
    done
    [ -z "$_skip" ] || printf '管理员已设置%s APM 不覆盖\n' "$_skip"
    mkdir -p -- "$(dirname "$_f")" || return 1
    _c=$(txn_new_candidate "$_f") || return 1
    {
        [ ! -f "$_f" ] || _rsb_env_outside "$_f"
        [ -z "$_lines" ] || printf '%s\n%s%s\n' "$RSB_ENV_BEGIN" "$_lines" "$RSB_ENV_END"
    } > "$_c" || { rm -f -- "$_c"; return 1; }
    _old=
    [ ! -f "$_f" ] || _old=$(cat "$_f")
    if [ "$_old" = "$(cat "$_c")" ]; then rm -f -- "$_c"; return 0; fi
    _rsb_env_commit "$_f" "$_c" || return 1
    [ -z "$_lines" ] || printf '已写入 sing-box 运行参数 (Go 内存回收) 下次启动 sing-box 时生效 APM 不会自动重启 请在合适的时候执行 proxy-manager sing-box restart\n'
}

resource_adapter_singbox_env_remove() {
    local _f _c
    _f=$(_rsb_confd)
    [ -f "$_f" ] && grep -qxF "$RSB_ENV_BEGIN" "$_f" || return 0
    if ! _rsb_env_block_ours "$_f"; then
        apm_warn "${_f#"${APM_SYSROOT:-}"} 里 APM 的运行参数块已被修改 没有移除 请管理员自行处理"
        return 0
    fi
    _c=$(txn_new_candidate "$_f") || return 1
    _rsb_env_outside "$_f" > "$_c" || { rm -f -- "$_c"; return 1; }
    _rsb_env_commit "$_f" "$_c" || return 1
    printf '已移除 APM 写入的 sing-box 运行参数 (正在运行的 sing-box 下次启动后恢复默认)\n'
}

# none 没有写入  applied 运行中的 sing-box 已带上  pending 已写入但要重启后生效  unknown 读不到进程环境
resource_adapter_singbox_env_state() {
    local _f _env _l
    _f=$(_rsb_confd)
    { [ -f "$_f" ] && grep -qxF "$RSB_ENV_BEGIN" "$_f"; } || { printf 'none'; return 0; }
    core_discover singbox
    if [ -z "${CF_PID:-}" ] || ! _env=$(tr '\0' '\n' < "$(env_path "/proc/$CF_PID/environ")" 2>/dev/null) || [ -z "$_env" ]; then
        printf 'unknown'
        return 0
    fi
    for _l in $(_rsb_env_inside "$_f" | sed -n 's/^export //p'); do
        # 管理员在块外设置了同名变量时以管理员为准 不算待重启
        ! _rsb_env_outside "$_f" | grep -v '^[[:space:]]*#' | grep -qw "${_l%%=*}" || continue
        printf '%s\n' "$_env" | grep -qxF "$_l" || { printf 'pending'; return 0; }
    done
    printf 'applied'
}

# ---- 动态模式的主动控制适配 (V110-001) ----
# 控制器 lib/rlctl-daemon.sh 以 sing-box 用户运行的 OpenRC 服务 apm-rlctl 只改目标进程的 RLIMIT_NOFILE soft 不改 hard 不改 Core 配置 不重启 Core
# 接口 (公共层按函数名发现)
#   resource_adapter_singbox_dynamic_enable    安装并启动控制器 缺 prlimit 或无权限时失败并保持 observe
#   resource_adapter_singbox_dynamic_disable   停止控制器 恢复原始 soft 删除服务与设置 不遗留限制
#   resource_adapter_singbox_dynamic_release   只恢复原始 soft 不停服务
#   resource_adapter_singbox_dynamic_running   控制器服务是否在运行
#   resource_adapter_singbox_dynamic_kv        输出控制器状态文件 (key=value) 没有则返回非零
RSB_RL_SVC=apm-rlctl
RSB_RL_INIT=/etc/init.d/apm-rlctl
RSB_RL_CONFD=/etc/conf.d/apm-rlctl
RSB_RL_RUN=/run/apm-rlctl
RSB_RL_DAEMON=/usr/local/lib/alpine-proxy-manager/current/lib/rlctl-daemon.sh

_rsb_rl_ours() { [ -f "$(env_path "$RSB_RL_INIT")" ] && grep -q '^# apm-managed: apm-rlctl' "$(env_path "$RSB_RL_INIT")" 2>/dev/null; }

# sing-box 1.14.2 之前 accept 在文件描述符用尽时不退避 准入控制会使它空转并刷满日志
_rsb_core_backoff_ok() {
    local _a _b _c
    core_discover singbox >/dev/null 2>&1 || :
    IFS=. read -r _a _b _c <<EOV
${CF_VERSION_REPORTED:-}
EOV
    _c=${_c%%[!0-9]*}
    case "$_a:$_b:$_c" in *[!0-9:]*|:*|*::*|*:) return 1 ;; esac
    [ $((_a * 1000000 + _b * 1000 + _c)) -ge 1014002 ]
}

# 主动控制在本机明显不可用时给出简短原因 可用时没有输出 门槛与 prereq 一致 权限只能在启用时探测
resource_adapter_singbox_dynamic_blocker() {
    env_probe_memory
    if [ "${ENV_MEM_LIMIT:-0}" -gt 0 ] && [ "$ENV_MEM_LIMIT" -le $((96 * 1048576)) ]; then
        printf '内存上限不超过 96 MiB'
    elif ! _rsb_core_backoff_ok; then
        printf '需要 sing-box 1.14.2 或更新'
    elif ! command -v prlimit >/dev/null 2>&1; then
        printf '缺少 prlimit'
    fi
}

resource_adapter_singbox_dynamic_prereq() {
    env_probe_memory
    if [ "${ENV_MEM_LIMIT:-0}" -gt 0 ] && [ "$ENV_MEM_LIMIT" -le $((96 * 1048576)) ]; then
        apm_err "内存上限 $((ENV_MEM_LIMIT / 1048576)) MiB 不超过 96 MiB 这个档位不支持主动控制 保持观察模式"
        return 1
    fi
    _rsb_core_backoff_ok || {
        apm_err "当前 sing-box ${CF_VERSION_REPORTED:-版本未知} 不支持主动控制 需要 1.14.2 或更新 (更早版本在连接被限制时会空转并刷满日志) 保持观察模式 APM 不会自动更换 Core"
        return 1
    }
    command -v prlimit >/dev/null 2>&1 && return 0
    if command -v client_dep_ensure >/dev/null 2>&1; then
        client_dep_ensure prlimit util-linux-misc "动态资源管理依赖 prlimit" "prlimit" "--version" \
            "主动控制未启用，保持观察模式，稍后可重试" && command -v prlimit >/dev/null 2>&1 && return 0
        return 1
    fi
    apm_err "缺少 prlimit (Alpine 包 util-linux-misc) 主动控制没有启用 保持观察模式 APM 不会静默安装依赖 需要时请管理员执行 apk add util-linux-misc"
    return 1
}

_rsb_rl_write_init() {
    local _t
    _t=$(env_path "$RSB_RL_INIT")
    mkdir -p -- "$(dirname "$_t")" || return 1
    cat > "$_t" <<EOS
#!/sbin/openrc-run
# apm-managed: apm-rlctl
# 由 Alpine Proxy Manager 生成, 请使用 proxy-manager resource 管理, 手工修改可能被覆盖
# 动态资源管理控制器: 只调整 sing-box 进程的 RLIMIT_NOFILE soft (连接准入) 以 sing-box 用户运行 不改 hard 不重启 Core

name="apm-rlctl"
description="Dynamic resource admission controller (managed by Alpine Proxy Manager)"
command="/bin/sh"
command_args="$RSB_RL_DAEMON run"
command_user="sing-box:sing-box"
supervisor="supervise-daemon"
respawn_delay=3
respawn_max=0
pidfile="/run/\${RC_SVCNAME}.pid"

depend() {
    after sing-box apm-lowmem
}

start_pre() {
    checkpath -d -m 0755 -o sing-box:sing-box $RSB_RL_RUN
    checkpath -f -m 0640 -o sing-box:sing-box /var/log/apm-rlctl.log
    return 0
}

# 无论控制器怎样停止 都把 sing-box 的 soft 恢复到原始值 (控制器被 SIGKILL 时由这里兜底)
stop_post() {
    /bin/sh $RSB_RL_DAEMON release >/dev/null 2>&1 || :
    return 0
}
EOS
    chmod 755 -- "$_t"
}

_rsb_rl_write_confd() { # GC DBGPORT
    local _f _c
    _f=$(env_path "$RSB_RL_CONFD")
    mkdir -p -- "$(dirname "$_f")" || return 1
    _c=$(txn_new_candidate "$_f") || return 1
    {
        printf '# apm-managed: apm-rlctl (由 Alpine Proxy Manager 生成)\n'
        printf 'export APM_RL_GC=%s\n' "${1:-off}"
        [ -z "${2:-}" ] || printf 'export APM_RL_DBGPORT=%s\n' "$2"
        # 管理员的高级参数覆盖放在 resource-tuning.conf 里 (只认 APM_RL_ 开头的键)
        if [ -r "$(state_etc)/resource-tuning.conf" ]; then
            grep -E '^APM_RL_[A-Z0-9_]+=[0-9.]+$' "$(state_etc)/resource-tuning.conf" 2>/dev/null | sed 's/^/export /'
        fi
    } > "$_c" || { rm -f -- "$_c"; return 1; }
    chmod 644 "$_c"
    mv -f -- "$_c" "$_f"
}

resource_adapter_singbox_dynamic_running() { _rsb_rl_ours && core_svc_alive "$RSB_RL_SVC"; }

resource_adapter_singbox_dynamic_kv() {
    local _f _c
    _f=$(env_path "$RSB_RL_RUN/state")
    [ -r "$_f" ] || return 1
    _c=$(cat "$_f" 2>/dev/null)
    case $_c in *end=1) printf '%s\n' "$_c"; return 0 ;; esac
    sleep 1
    _c=$(cat "$_f" 2>/dev/null)
    case $_c in *end=1) printf '%s\n' "$_c"; return 0 ;; esac
    return 1
}

resource_adapter_singbox_dynamic_release() {
    [ -f "$(env_path "$RSB_RL_DAEMON")" ] || return 0
    _snell_run /bin/sh "$(env_path "$RSB_RL_DAEMON")" release
}

# 只更新控制器设置并重启它 不经过启用时的版本与权限门槛 控制器自己会重新核对
resource_adapter_singbox_dynamic_reload() { # GC DBGPORT
    _rsb_rl_ours || return 0
    _rsb_rl_write_confd "${1:-off}" "${2:-}" || return 1
    _snell_run rc-service "$RSB_RL_SVC" restart >/dev/null 2>&1
}

# 启用 参数 GC (auto|off) DBGPORT 返回非零时没有留下任何服务与设置
resource_adapter_singbox_dynamic_enable() {
    local _i _ctl
    resource_adapter_singbox_dynamic_prereq || return 1
    if [ -f "$(env_path "$RSB_RL_INIT")" ] && ! _rsb_rl_ours; then
        apm_err "$RSB_RL_INIT 已存在且不是 APM 生成的 拒绝覆盖"
        return 1
    fi
    _rsb_rl_write_init || return 1
    _rsb_rl_write_confd "${1:-off}" "${2:-}" || return 1
    _snell_run rc-update add "$RSB_RL_SVC" default >/dev/null 2>&1 || :
    _snell_run rc-service "$RSB_RL_SVC" restart >/dev/null 2>&1 || {
        apm_err "控制器服务没有能启动 主动控制没有启用"
        resource_adapter_singbox_dynamic_disable >/dev/null 2>&1
        return 1
    }
    # 启动自检 sing-box 在运行时控制器会立刻探测权限 失败就拒绝启用 不留下半启用的状态
    _i=0
    while [ "$_i" -lt 8 ]; do
        _ctl=$(resource_adapter_singbox_dynamic_kv 2>/dev/null | sed -n 's/^control=//p')
        case $_ctl in
            degraded:no-prlimit*|degraded:no-permission*|degraded:verify*)
                apm_err "控制器无法修改 sing-box 的文件描述符限制 ($_ctl) 主动控制没有启用 保持观察模式 APM 不会扩大权限"
                resource_adapter_singbox_dynamic_disable >/dev/null 2>&1
                return 1 ;;
            degraded:small-memory*)
                apm_err "sing-box 所在 cgroup 的内存上限不超过 96 MiB 主动控制不支持 保持观察模式"
                resource_adapter_singbox_dynamic_disable >/dev/null 2>&1
                return 1 ;;
            degraded:core-*)
                apm_err "正在运行的 sing-box 版本不支持主动控制 (需要 1.14.2 或更新 若刚更换过 Core 请先重启 sing-box) 保持观察模式"
                resource_adapter_singbox_dynamic_disable >/dev/null 2>&1
                return 1 ;;
            effective) break ;;
        esac
        sleep 1
        _i=$((_i + 1))
    done
    [ "$_ctl" = effective ] || apm_warn "控制器还没有报告生效 (${_ctl:-无状态}) 请稍后执行 proxy-manager resource control status 核对"
    resource_adapter_singbox_env_apply || {
        apm_err "sing-box 运行参数没有能写入 主动控制没有启用"
        resource_adapter_singbox_dynamic_disable >/dev/null 2>&1
        return 1
    }
    return 0
}

resource_adapter_singbox_dynamic_disable() {
    local _rc _env
    _rc=0
    _env=0
    resource_adapter_singbox_env_remove || { apm_err "sing-box 运行参数没有能移除 请检查 /etc/conf.d/sing-box"; _env=1; }
    # 从未安装过控制器 (观察模式 静态 关闭) 时什么都不做 不改任何进程的限制 也不创建日志
    _rsb_rl_ours || [ -f "$(env_path "$RSB_RL_RUN/orig")" ] || return "$_env"
    if _rsb_rl_ours; then
        _snell_run rc-service "$RSB_RL_SVC" stop >/dev/null 2>&1 || :
        _snell_run rc-update del "$RSB_RL_SVC" default >/dev/null 2>&1 || :
    fi
    # 停止后再显式恢复一次 并核对 (控制器可能已被杀 stop_post 也可能没有权限)
    resource_adapter_singbox_dynamic_release >/dev/null 2>&1 || _rc=1
    if [ "$_rc" -ne 0 ]; then
        # 没有能恢复原始 soft 保留服务与记录 用户可以重试 resource release
        apm_err "没有能恢复 sing-box 的原始文件描述符限制 控制器的设置与记录已保留 请执行 proxy-manager resource release 重试"
        return 1
    fi
    if _rsb_rl_ours; then rm -f -- "$(env_path "$RSB_RL_INIT")"; fi
    rm -f -- "$(env_path "$RSB_RL_CONFD")"
    rm -rf -- "$(env_path "$RSB_RL_RUN")"
    return "$_env"
}

# 配置里的 GC 辅助调试监听变化后重新生成并写入配置 不重启 不重新加载 sing-box
resource_adapter_singbox_config_refresh() { sb_write_config_norestart; }
